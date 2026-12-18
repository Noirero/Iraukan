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
      r'authorization|bearer\s|cookie:|password|token=|https?://',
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
