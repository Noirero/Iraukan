import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:kikoeru_flutter/src/providers/auth_provider.dart' show AuthNotifier;
import 'package:kikoeru_flutter/src/services/cache_service.dart';
import 'package:kikoeru_flutter/src/services/download_service.dart';
import 'package:kikoeru_flutter/src/services/kikoeru_api_service.dart'
    show KikoeruApiException, KikoeruApiService;
import 'package:kikoeru_flutter/src/services/log_service.dart';
import 'package:kikoeru_flutter/src/services/storage_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Exercise HTTPS policy without a test certificate. Only the final socket
// transport is HTTP; the API client still sees the original schemes.
class _LoopbackTransport extends Fake implements HttpClient {
  _LoopbackTransport(this.client);

  final HttpClient client;
  final schemes = <String>[];

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    schemes.add(url.scheme);
    return client.openUrl(method, url.replace(scheme: 'http'));
  }

  @override
  set idleTimeout(Duration value) => client.idleTimeout = value;

  @override
  set connectionTimeout(Duration? value) => client.connectionTimeout = value;

  @override
  void close({bool force = false}) => client.close(force: force);
}

void main() {
  final random = Random.secure();
  String marker() => List.generate(24, (_) => random.nextInt(16).toRadixString(16)).join();
  final session = marker();
  final cookie = marker();
  final username = marker();
  final password = marker();
  final responseToken = marker();
  final media = marker();
  final query = marker();
  final error = marker();
  final logs = LogService.instance;
  late HttpServer server;
  late String host;
  late KikoeruApiService api;
  late HttpClient client;
  late Directory root;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('api-logging-');
    Hive.init(root.path);
    SharedPreferences.setMockInitialValues({});
    await StorageService.init();
  });

  setUp(() async {
    await StorageService.clear();
    await StorageService.setString('server_cookie', 'sid=$cookie');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    host = 'http://127.0.0.1:${server.port}';
    client = HttpClient()..findProxy = (_) => 'DIRECT';
    logs.clear();
    api = KikoeruApiService()..init(session, host);
  });

  tearDown(() async {
    client.close(force: true);
    await server.close(force: true);
    logs.clear();
  });

  tearDownAll(() async {
    await Hive.close();
    await root.delete(recursive: true);
  });

  // Report categories only, even if a regression exposes the entire request.
  void checkLogs() {
    final markers = {
      'session': session,
      'cookie': cookie,
      'username': username,
      'password': password,
      'response': responseToken,
      'media': media,
      'query': query,
      'error': error,
    };
    final outputs = {
      'memory': logs.logs.map((entry) => entry.format()).join('\n'),
      'export': logs.exportAsText(),
    };
    final raw = RegExp(
      r'authorization|bearer\s|cookie:|password|token=|https?://|source\.invalid|other\.invalid',
      caseSensitive: false,
    );
    expect([
      for (final output in outputs.entries) ...[
        for (final marker in markers.entries)
          if (output.value.contains(marker.value)) '${output.key}:${marker.key}',
        if (raw.hasMatch(output.value)) '${output.key}:raw',
      ],
    ], isEmpty);
  }

  bool authenticated(HttpRequest request) =>
      request.headers.value(HttpHeaders.authorizationHeader) == 'Bearer $session' &&
      request.headers.value(HttpHeaders.cookieHeader) == 'sid=$cookie';

  Future<void> respond(HttpRequest request, Object body, {int status = 200}) async {
    request.response
      ..statusCode = status
      ..headers.contentType = ContentType.json
      ..headers.set(HttpHeaders.setCookieHeader, 'sid=$responseToken')
      ..write(jsonEncode(body));
    await request.response.close();
  }

  void apiTest(String name, Future<void> Function() run) {
    test(name, () async {
      // Mirror the application's print capture without echoing test secrets.
      await runZoned(
        () => HttpOverrides.runZoned(run, createHttpClient: (_) => client),
        zoneSpecification: ZoneSpecification(
          print: (_, _, _, line) => logs.captureOutput(line),
        ),
      );
      checkLogs();
    });
  }

  apiTest('tracks receive authentication without logging headers or private media URLs', () async {
    var received = false;
    final url = 'https://example.invalid/audio?token=$media';
    server.listen((request) async {
      received = request.uri.path == '/api/tracks/42' && authenticated(request);
      await respond(request, [
        {'type': 'audio', 'hash': 'a', 'title': 'a.mp3', 'mediaStreamUrl': url},
      ]);
    });
    final tracks = await api.getWorkTracks(42);
    expect(received, isTrue);
    expect(tracks.single['mediaStreamUrl'] == url, isTrue);
  });

  for (final login in [true, false]) {
    apiTest('${login ? "login" : "signup"} keeps request and response bodies private', () async {
      var received = false;
      server.listen((request) async {
        final body = jsonDecode(await utf8.decoder.bind(request).join());
        received =
            request.method == 'POST' &&
            request.uri.path == (login ? '/api/auth/me' : '/api/auth/reg') &&
            request.headers.value(HttpHeaders.authorizationHeader) == null &&
            request.headers.value(HttpHeaders.cookieHeader) == 'sid=$cookie' &&
            body['name'] == username &&
            body['password'] == password;
        await respond(request, {'token': responseToken});
      });
      final result = await (login ? api.login : api.register)(username, password, host);
      expect(received, isTrue);
      expect(result['token'] == responseToken, isTrue);
    });
  }

  apiTest('HTTP failures keep query tokens, response headers and errors private', () async {
    var received = false;
    api.init(session, '$host?token=$query&path=');
    server.listen((request) async {
      received = request.uri.queryParameters['token'] == query && authenticated(request);
      await respond(request, {'error': error}, status: 403);
    });
    await expectLater(api.getWorkTracks(42), throwsA(isA<KikoeruApiException>()));
    expect(received, isTrue);
    expect(logs.logs.any((entry) => entry.message.contains('403')), isTrue);
  });

  apiTest('a timeout retries once with authentication without logging transport details', () async {
    var attempts = 0;
    var received = false;
    client.connectionFactory = (uri, proxyHost, proxyPort) async {
      if (++attempts == 1) throw SocketException('timed out: $error');
      return Socket.startConnect(InternetAddress.loopbackIPv4, server.port);
    };
    server.listen((request) async {
      received = authenticated(request);
      await respond(request, []);
    });
    expect(await api.getWorkTracks(42), isEmpty);
    expect(attempts, 2);
    expect(received, isTrue);
  });

  apiTest('a terminal connection error does not log the adapter message', () async {
    client.connectionFactory = (uri, proxyHost, proxyPort) async {
      throw SocketException('connection failed: $error');
    };
    await expectLater(api.getWorkTracks(42), throwsA(isA<KikoeruApiException>()));
  });

  group('API redirect', () {
    const origin = 'http://source.invalid:8081';
    const subdomain = 'http://files.source.invalid:8081';
    const other = 'http://other.invalid:8081';
    late List<(String, int?, bool, bool)> arrivals;
    late bool validRequests;

    setUp(() {
      arrivals = [];
      validRequests = true;
      api.init(session, origin);
      client.connectionFactory = (uri, _, _) async {
        if (uri.scheme != 'http') throw const SocketException('unexpected TLS');
        return Socket.startConnect(InternetAddress.loopbackIPv4, server.port);
      };
    });

    tearDown(() => expect(validRequests, isTrue, reason: 'Unexpected method, body or credentials'));

    void serve(List<String?> locations, {int status = 302, bool login = false}) {
      server.listen((request) async {
        final headers = request.headers;
        final index = arrivals.length;
        arrivals.add((
          headers.host!,
          headers.port,
          headers['authorization'] != null,
          headers['cookie'] != null,
        ));
        // Check values separately so failures only print presence flags.
        validRequests &= headers['authorization'] == null ||
            headers.value('authorization') == 'Bearer $session';
        validRequests &= headers['cookie'] == null || headers.value('cookie') == 'sid=$cookie';
        if (index == 0 && login) {
          final body = jsonDecode(await utf8.decoder.bind(request).join());
          validRequests &= request.method == 'POST' && body['password'] == password;
        } else {
          validRequests &= request.method == 'GET' &&
              await request.isEmpty &&
              headers['proxy-authorization'] == null &&
              !request.uri.toString().contains(session) &&
              !request.uri.toString().contains(cookie);
        }
        if (index < locations.length) {
          final location = locations[index];
          request.response.statusCode = status;
          if (location != null) request.response.headers.set('location', location);
          await request.response.close();
        } else if (login) {
          await respond(request, {'token': responseToken});
        } else {
          await respond(request, [
            {'title': 'clip'},
          ]);
        }
      });
    }

    Future<void> tracks() async {
      final result = await api.getWorkTracks(42, forceRefresh: true);
      expect(result.single['title'] == 'clip', isTrue);
    }

    const initial = ('source.invalid', 8081, true, true);
    const anonymous = ('files.source.invalid', 8081, false, false);
    for (final (name, location, expected) in [
      ('same origin', '../list', initial),
      ('subdomain', '//files.source.invalid:8081/list', anonymous),
      ('different domain', '$other/list', ('other.invalid', 8081, false, false)),
      ('different port', 'http://source.invalid:8082/list', ('source.invalid', 8082, false, false)),
    ]) {
      apiTest('to $name checks both credentials at the destination', () async {
        serve(['$location?token=$query']);
        await tracks();
        expect(arrivals, [initial, expected]);
      });
    }

    apiTest('drops credentials permanently after leaving the origin', () async {
      serve(['/next', '$subdomain/list', '/more', '$origin/back'], status: 307);
      await tracks();
      expect(arrivals, [initial, initial, anonymous, anonymous, ('source.invalid', 8081, false, false)]);
    });

    apiTest('HTTP to HTTPS changes origin even with the same port', () async {
      final transport = _LoopbackTransport(client);
      client = transport;
      serve(['https://source.invalid:8081/list'], status: 308);
      await tracks();
      expect(transport.schemes, ['http', 'https']);
      expect(arrivals, [initial, ('source.invalid', 8081, false, false)]);
    });

    apiTest('rejects HTTPS downgrade before sending a second request', () async {
      final transport = _LoopbackTransport(client);
      client = transport;
      api.init(session, 'https://source.invalid:8081');
      serve(['$origin/list?token=$query']);
      await expectLater(tracks(), throwsA(isA<KikoeruApiException>()));
      expect(transport.schemes, ['https']);
      expect(arrivals, [initial]);
    });

    for (final (name, location) in [
      ('missing Location', null),
      ('loop', '/api/tracks/42'),
      ('non-HTTP target', 'file:///list'),
      ('URL credentials', 'http://user@files.source.invalid:8081/list'),
      ('invalid port', 'http://source.invalid:99999999999999999999999/list'),
    ]) {
      apiTest('rejects $name', () async {
        serve([location]);
        await expectLater(tracks(), throwsA(isA<KikoeruApiException>()));
        expect(arrivals, [initial]);
      });
    }

    apiTest('follows five hops but rejects a sixth', () async {
      serve(List.generate(6, (i) => '/hop/$i'), status: 301);
      await expectLater(tracks(), throwsA(isA<KikoeruApiException>()));
      expect(arrivals, List.filled(6, initial));
    });

    apiTest('retry at a subdomain stays anonymous', () async {
      var attempts = 0;
      client.connectionFactory = (uri, _, _) async {
        if (uri.host == 'files.source.invalid' && ++attempts == 1) {
          throw SocketException('timed out: $error');
        }
        return Socket.startConnect(InternetAddress.loopbackIPv4, server.port);
      };
      serve(['$subdomain/list?token=$query']);
      await tracks();
      expect(attempts, 2);
      expect(arrivals, [initial, anonymous]);
    });

    apiTest('terminal transport failure after a hop keeps diagnostics private', () async {
      client.connectionFactory = (uri, _, _) async {
        if (uri.host == 'files.source.invalid') throw SocketException('connection failed: $error');
        return Socket.startConnect(InternetAddress.loopbackIPv4, server.port);
      };
      serve(['$subdomain/list?token=$query']);
      await expectLater(tracks(), throwsA(isA<KikoeruApiException>()));
      expect(arrivals, [initial]);
      expect(logs.logs.any((entry) => entry.message == 'GET connectionError'), isTrue);
    });

    const loginRequest = ('source.invalid', 8081, false, true);
    for (final (name, location, expected) in [
      ('same endpoint', '/api/auth/me', loginRequest),
      ('subdomain', '$subdomain/list', anonymous),
    ]) {
      apiTest('login 303 to $name uses GET without replaying the body', () async {
        serve([location], status: 303, login: true);
        final result = await api.login(username, password, origin);
        expect(result['token'] == responseToken, isTrue);
        expect(arrivals, [loginRequest, expected]);
      });
    }

    apiTest('does not replay a POST on 307', () async {
      serve(['$subdomain/login'], status: 307, login: true);
      await expectLater(api.login(username, password, origin), throwsA(isA<KikoeruApiException>()));
      expect(arrivals, [loginRequest]);
    });
  });

  apiTest('session restoration keeps account and host information private', () async {
    await StorageService.setString('auth_token', session);
    await StorageService.setString('server_host', '$host?token=$query&path=');
    await StorageService.setMap('current_user', {'name': username});
    server.listen((request) => respond(request, {'name': username}));
    final auth = AuthNotifier(api);
    addTearDown(auth.dispose);
    final restored = await auth.stream.firstWhere((state) => !state.isRestoring);
    expect(restored.isLoggedIn, isTrue);
  });

  apiTest('invalid cached account and work data do not expose JSON excerpts', () async {
    await StorageService.setString('current_user', '{"token":"$session"');
    await StorageService.setString('work_detail_42', '{"url":"?token=$media"');
    await StorageService.setInt('work_detail_time_42', DateTime.now().millisecondsSinceEpoch);
    expect(StorageService.getMap('current_user') == null, isTrue);
    expect(await CacheService.getCachedWorkDetail(42) == null, isTrue);
  });

  apiTest('unreadable download metadata does not log a partial media URL', () async {
    final downloads = await root.createTemp('downloads-');
    await StorageService.setString('custom_download_path', downloads.path);
    final work = await Directory('${downloads.path}/42').create();
    await File(
      '${work.path}/work_metadata.json',
    ).writeAsString('{"mediaStreamUrl":"?token=$media"');
    expect(await DownloadService.instance.getWorkMetadata(42) == null, isTrue);
  });
}
