import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:just_audio/just_audio.dart';
import 'package:kikoeru_flutter/src/models/audio_track.dart';
import 'package:kikoeru_flutter/src/models/work.dart';
import 'package:kikoeru_flutter/src/services/audio_player_service.dart';
import 'package:kikoeru_flutter/src/services/audio_stream_strategy.dart';
import 'package:kikoeru_flutter/src/services/cache_service.dart';
import 'package:kikoeru_flutter/src/services/caching_stream_audio_source.dart';
import 'package:kikoeru_flutter/src/services/log_service.dart';
import 'package:kikoeru_flutter/src/services/playback_request.dart';
import 'package:kikoeru_flutter/src/services/playback_session_store.dart';
import 'package:kikoeru_flutter/src/services/storage_service.dart';
import 'package:kikoeru_flutter/src/services/vpn_route.dart';
import 'package:kikoeru_flutter/src/sources/asmr_hentai_net_source_adapter.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_models.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_registry.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

String marker() {
  final random = Random.secure();
  return List.generate(40, (_) => random.nextInt(16).toRadixString(16)).join();
}

class _Headers extends Fake implements HttpHeaders {
  final fields = <String, Object>{};
  @override
  List<String>? operator [](String name) =>
      name == HttpHeaders.locationHeader ? ['http://media.invalid/drop'] : null;
  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {
    fields[name.toLowerCase()] = value;
  }

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    fields[name.toLowerCase()] = value;
  }
}

class _Request extends Fake implements HttpClientRequest {
  bool closed = false;
  HttpClientResponse? response;
  @override
  bool followRedirects = true;
  @override
  final _Headers headers = _Headers();
  @override
  Future<HttpClientResponse> close() async {
    closed = true;
    if (response != null) return response!;
    throw const HttpException('Transport stopped');
  }
}

class _Denied extends Fake implements HttpClientResponse {
  _Denied(this.statusCode);
  @override
  final int statusCode;
  @override
  final headers = _Headers();
}

class _Transport extends Fake implements HttpClient {
  final request = _Request();
  bool failOpen = false;
  Uri? target;
  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    target = url;
    if (failOpen) throw HttpException('Connection failed', uri: url);
    return request;
  }

  @override
  void close({bool force = false}) {}
}

// Route all logical origins to a private test server, including the socket
// opened by a native redirect. No public DNS or credentials are involved.
class _Loopback extends HttpOverrides {
  _Loopback(this.port);
  final int port;
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)
        ..findProxy = ((_) => 'DIRECT')
        ..connectionFactory = (_, _, _) =>
            Socket.startConnect(InternetAddress.loopbackIPv4, port);
}

class _Player extends Fake implements AudioPlayer {
  @override
  AudioSource? get audioSource => null;
  int starts = 0;
  String? received;
  Map<String, String>? receivedHeaders;
  Object? failure;
  @override
  Future<void> play() async {
    starts++;
    if (failure != null) throw failure!;
  }

  final positions = StreamController<Duration>.broadcast();
  @override
  Stream<PlaybackEvent> get playbackEventStream => const Stream.empty();
  @override
  Stream<PlayerState> get playerStateStream => const Stream.empty();
  @override
  Stream<Duration> get positionStream => positions.stream;
  @override
  Duration get position => Duration.zero;
  @override
  Duration get duration => const Duration(minutes: 1);
  @override
  Future<void> seek(Duration? position, {int? index}) async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> dispose() => positions.close();
  @override
  Future<Duration?> setAudioSource(
    AudioSource source, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
  }) async {
    try {
      final response = await (source as CachingStreamAudioSource).request();
      await response.stream.drain<void>();
    } catch (_) {
      // just_audio's proxy reports the same HTTP 500 for any stream failure.
      throw StateError('Proxy failed');
    }
    return duration;
  }

  @override
  Future<Duration?> setUrl(
    String url, {
    Map<String, String>? headers,
    Duration? initialPosition,
    bool preload = true,
    dynamic tag,
  }) async {
    received = url;
    receivedHeaders = headers;
    if (failure != null) throw failure!;
    return duration;
  }
}

class _OpusPlayer extends _Player {
  final preparing = Completer<void>();
  Completer<Duration?>? prepareGate;
  @override
  ProcessingState processingState = ProcessingState.buffering;
  @override
  Duration position = Duration.zero;
  final events = StreamController<PlaybackEvent>.broadcast(sync: true);
  final directPlay = Completer<void>();
  final retried = Completer<void>();
  final loading = Completer<void>();
  Completer<void>? loadGate;
  CachingStreamAudioSource? initial;
  CachingStreamAudioSource? fallback;
  CachingStreamAudioSource? replacement;
  @override
  Stream<PlaybackEvent> get playbackEventStream => events.stream;
  @override
  bool playing = false;
  @override
  Future<void> play() {
    playing = true;
    if (++starts == 1) return directPlay.future;
    retried.complete();
    return Future.value();
  }

  @override
  Future<void> stop() async {
    playing = false;
    if (starts == 1 && !directPlay.isCompleted) {
      directPlay.completeError(PlatformException(code: '0'));
    }
  }

  @override
  Future<void> pause() async {
    playing = false;
  }

  @override
  Future<Duration?> setAudioSource(
    AudioSource source, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
  }) async {
    if (initial == null) {
      initial = source as CachingStreamAudioSource;
      preparing.complete();
      if (prepareGate != null) return prepareGate!.future;
      return duration;
    }
    if (loading.isCompleted) {
      replacement = source as CachingStreamAudioSource;
      return duration;
    }
    fallback = source as CachingStreamAudioSource;
    loading.complete();
    await loadGate?.future;
    return duration;
  }

  @override
  Future<void> dispose() async {
    await events.close();
    await super.dispose();
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  const authOrigin = 'https://api.invalid';
  final session = marker();
  final cookie = 'session=${marker()}';
  late Directory dir;
  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('isolated-playback-');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      paths,
      (_) async => dir.path,
    );
    Hive.init(dir.path);
    SharedPreferences.setMockInitialValues({});
    await StorageService.init();
  });
  setUp(() async {
    await StorageService.setString('server_host', authOrigin);
    await StorageService.setString('auth_token', session);
    await StorageService.setString('server_cookie', cookie);
    await StorageService.setMap('current_user', {'name': 'fixture'});
    await StorageService.setInt(
      CacheService.lastCleanCheckTimeKey,
      DateTime.now().millisecondsSinceEpoch,
    );
  });
  tearDownAll(() async {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(paths, null);
    LogService.instance.clear();
    await Hive.close();
    await dir.delete(recursive: true);
  });
  for (final (label, origin) in [
    ('same origin', authOrigin),
    ('different host', 'https://media.invalid'),
    ('subdomain', 'https://cdn.api.invalid'),
    ('downgrade', 'http://api.invalid'),
    ('different port', 'https://api.invalid:8443'),
  ]) {
    final same = authOrigin == origin;
    test('cache request: $label', () async {
      final track = AudioTrack(
        id: 'clip',
        title: 'clip',
        hash: 'fixture',
        url: '$origin/clip.mp3',
        sourceKey: 'asmr_one',
      );
      expect(AudioStreamStrategy.shouldUseCachingStream(track), isTrue);
      final client = _Transport();
      final uri = Uri.parse(track.url);
      final stream = CachingStreamAudioSource(uri: uri, hash: track.hash!);
      await HttpOverrides.runZoned(() async {
        await expectLater(
          stream.request(16, 32),
          throwsA(isA<HttpException>()),
        );
      }, createHttpClient: (_) => client);
      expect(client.request.closed, isTrue);
      expect(client.target == uri, isTrue);
      final fields = client.request.headers.fields;
      expect(fields['range'], 'bytes=16-31');
      expect(
        fields['cookie'] == cookie,
        same,
        reason: 'server cookie in request',
      );
    });
    test('session restore: $label', () async {
      final player = _Player();
      final service = AudioPlayerService.forTesting(player);
      addTearDown(service.dispose);
      final url = '$origin/track.m3u8?token=${marker()}&signature=${marker()}';
      final track = AudioTrack(
        id: 'clip',
        title: 'clip',
        url: url,
        sourceKey: 'asmr_one',
      );
      const store = SharedPreferencesPlaybackSessionStore();
      await store.save(
        PlaybackSessionSnapshot(
          queue: [track],
          currentIndex: 0,
          position: Duration.zero,
          ownerKey: '$authOrigin\nfixture',
        ),
      );
      expect((await store.load())?.queue.single.url == url, isTrue);
      LogService.instance.clear();
      await service.restorePlaybackSession();
      expect(service.currentTrack?.id, 'clip');
      final target = Uri.parse(player.received!);
      expect(target.origin == origin, isTrue);
      expect(
        (target.queryParameters['token'] == session, player.received == url),
        (same, !same),
        reason: '(app session reached player, original URL preserved)',
      );
    });
  }
  for (final fail in [false, true]) {
    test(
      'direct player logging without controller or resolver: failure=$fail',
      () async {
        final player = _Player();
        final service = AudioPlayerService.forTesting(player);
        addTearDown(service.dispose);
        final url = '$authOrigin/track.m3u8?token=$session';
        final logs = LogService.instance..clear();
        if (fail) {
          player.failure = StateError(
            '$url Cookie: $cookie Authorization: Bearer $session',
          );
        }
        final load = service.updateQueue([
          AudioTrack(id: 'clip', title: 'clip', url: url),
        ]);
        if (fail) {
          await expectLater(load, throwsStateError);
        } else {
          await load;
        }
        expect(player.received == url, isTrue);
        final unsafe = RegExp(
          'https?://|token=|cookie|authorization|$session',
          caseSensitive: false,
        );
        expect(logs.logs, isNotEmpty);
        expect(
          (
            logs.logs.any((e) => unsafe.hasMatch(e.message)),
            unsafe.hasMatch(logs.exportAsText()),
          ),
          (false, false),
          reason: '(memory, export)',
        );
      },
    );
  }

  for (final duringLoad in [true, false]) {
    test(
      'playback errors stay private at the app zone: load=$duringLoad',
      () async {
        final player = _Player();
        final service = AudioPlayerService.forTesting(player);
        addTearDown(service.dispose);
        final url = '$authOrigin/clip.m3u8?token=$session';
        final logs = LogService.instance..clear();
        final failure = StateError(
          '$url Cookie: $cookie Authorization: Bearer $session',
        );
        if (duringLoad) player.failure = failure;
        final done = Completer<void>();
        // Match the uncaught error logger in main.dart, without printing secrets.
        runZonedGuarded(() async {
          try {
            await service.updateQueue([
              AudioTrack(id: 'clip', title: 'clip', url: url),
            ]);
            player.failure = failure;
            await service.play();
          } finally {
            done.complete();
          }
        }, (error, stack) => logs.error('$error\n$stack', tag: 'Zone'));
        await done.future;
        await Future<void>.delayed(Duration.zero);
        expect(player.received == url, isTrue);
        expect(logs.logs.any((e) => e.message.contains(session)), isFalse);
        expect(logs.exportAsText().contains(session), isFalse);
      },
    );
  }
  test(
    'an old external queue entry cannot replay the current app token',
    () async {
      final player = _Player();
      final service = AudioPlayerService.forTesting(player);
      addTearDown(service.dispose);
      const store = SharedPreferencesPlaybackSessionStore();
      await store.save(
        PlaybackSessionSnapshot(
          queue: [
            AudioTrack(
              id: 'old',
              title: 'old',
              url: 'https://media.invalid/clip.m3u8?part=2&token=$session',
            ),
          ],
          currentIndex: 0,
          position: Duration.zero,
          ownerKey: '$authOrigin\nfixture',
        ),
      );
      await service.restorePlaybackSession();
      expect(player.received?.contains(session), isFalse);
      expect(Uri.parse(player.received!).queryParameters['part'], '2');
    },
  );

  test('blocked cold start preserves the saved queue without starting HLS', () async {
    final player = _Player();
    final service = AudioPlayerService.forTesting(player);
    addTearDown(service.dispose);
    addTearDown(() => VpnRoute.blocked = false);
    const store = SharedPreferencesPlaybackSessionStore();
    const track = AudioTrack(id: 'vpn', title: 'track', url: 'https://media.invalid/a.m3u8');
    await store.save(const PlaybackSessionSnapshot(
      queue: [track], currentIndex: 0, position: Duration(seconds: 18), ownerKey: '$authOrigin\nfixture',
    ));
    VpnRoute.close();
    await service.restorePlaybackSession();
    expect(player.received, isNull);
    expect(service.currentTrack, isNull);
    expect((await store.load())?.position, const Duration(seconds: 18));
    VpnRoute.blocked = false;
    await service.restorePlaybackSession();
    expect(service.currentTrack?.id, 'vpn');
    expect(player.starts, 0);
  });

  const opus = AudioTrack(
    id: 'a_cpz',
    title: 'Opus',
    url: 'https://newapi.asmrhentai.net/storage/RJ244551/a_cpz.opus',
    hash: 'asmr_hentai_net:RJ244551:a_cpz',
    sourceKey: 'asmr_hentai_net',
    playbackHeaders: {'Referer': 'https://asmrhentai.net', 'Origin': 'https://asmrhentai.net'},
  );

  test('RJ244551 sends an initial Range on all three tracks, including the folder', () async {
    final files = AsmrHentaiApiParser.buildTrackTree('RJ244551', [
      {
        'b': [{'a': 'a_cpz', 'c': 1285}, {'a': 'a_nk0', 'c': 1154}],
        'c': [{'a': 'Extras', 'b': [{'a': 'a_3to', 'c': 768}]}],
      },
    ]);
    final tracks = UnifiedSourceService(
      adapters: const [],
      registry: UnifiedSourceRegistry.instance,
    ).buildAudioTracks(
      work: const Work(id: -244551, title: 'Fixture'),
      resolved: ResolvedSourceTracks(
        source: const UnifiedSourceRef(
          source: UnifiedSourceKind.asmrHentaiNet,
          localId: 'RJ244551',
          detailUrl: 'https://asmrhentai.net/RJ244551',
        ),
        files: files,
        usedFallback: false,
      ),
      host: '',
      token: '',
    );
    expect(tracks.map((t) => t.sourceTrackId), ['a_cpz', 'a_nk0', 'a_3to']);
    expect(tracks.map((t) => t.id).toSet(), hasLength(3));
    Future<void> verifyRequest(CachingStreamAudioSource source, AudioTrack track) async {
      final client = _Transport();
      await HttpOverrides.runZoned(() async {
        await expectLater(source.request(), throwsA(isA<HttpException>()));
      }, createHttpClient: (_) => client);
      expect(client.target.toString(), 'https://newapi.asmrhentai.net/storage/RJ244551/${track.sourceTrackId}.opus');
      expect(client.request.followRedirects, isFalse);
      expect(client.request.headers.fields, {
        'referer': 'https://asmrhentai.net',
        'origin': 'https://asmrhentai.net',
        'user-agent': 'Hiraukan/3.8 UnifiedSources',
        'range': 'bytes=0-',
        'accept-encoding': 'identity',
      });
    }
    for (final (index, track) in tracks.indexed) {
      final player = _OpusPlayer();
      final service = AudioPlayerService.forTesting(player);
      addTearDown(service.dispose);
      await service.updateQueue(tracks, startIndex: index);
      expect(player.received, isNull, reason: 'Native redirects replay provider headers');
      await verifyRequest(player.initial!, track);
      await service.play();
      player.events.addError(PlatformException(code: '0'));
      await player.retried.future;
      await verifyRequest(player.fallback!, track);
      final stale = _Transport();
      await HttpOverrides.runZoned(() async {
        await expectLater(player.initial!.request(136), throwsA(isA<HttpException>()));
      }, createHttpClient: (_) => stale);
      expect(stale.target, isNull);
      expect(track.playbackHeaders.containsKey('Range'), isFalse);
    }
  });

  test('Opus recovery starts with bytes=0- even if the player gives no range', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final prefix = [...'OggS'.codeUnits, ...List.filled(24, 0), ...'OpusHead'.codeUnits];
    server.listen((request) async {
      final response = request.response;
      if (request.headers.value('range') == 'bytes=0-') {
        response.statusCode = 206;
        response.headers.set('content-range', 'bytes 0-35/36');
        response.add(prefix);
      } else {
        response.statusCode = 409;
      }
      await response.close();
    });
    final source = CachingStreamAudioSource(
      uri: Uri.parse('http://media.invalid/clip.opus'),
      hash: marker(),
      contentTypeOverride: 'audio/ogg',
    );
    await HttpOverrides.runWithHttpOverrides(() async {
      for (final start in [null, 0]) {
        final result = await source.request(start);
        expect(result.contentLength, 36);
        expect(result.contentType, 'audio/ogg');
        expect(await result.stream.expand((b) => b).toList(), prefix);
      }
    }, _Loopback(server.port));
  });

  test('retiring Opus leaves an issued range with its consumer until cancellation', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final release = Completer<void>();
    server.listen((request) async {
      final response = request.response
        ..bufferOutput = false
        ..statusCode = 206
        ..contentLength = 4;
      response.headers.set('content-range', 'bytes 0-3/4');
      response.add([79, 103]);
      await response.flush();
      await release.future;
      response.add([103, 83]);
      await response.close();
    });
    final source = CachingStreamAudioSource(
      uri: Uri.parse('http://media.invalid/clip.opus'),
      hash: marker(),
      contentTypeOverride: 'audio/ogg',
    );
    await HttpOverrides.runWithHttpOverrides(() async {
      final result = await source.request();
      expect(result.contentLength, 4);
      source.retire();
      release.complete();
      expect(await result.stream.expand((chunk) => chunk).toList(), 'OggS'.codeUnits);
      await expectLater(source.request(), throwsA(isA<HttpException>()));
    }, _Loopback(server.port));
  });

  test('legacy Opus entries cannot forward public headers to an untrusted host', () async {
    final player = _OpusPlayer();
    final service = AudioPlayerService.forTesting(player);
    addTearDown(service.dispose);
    final wrongHost = opus.copyWith(
      sourceKey: ' ASMR_HENTAI_NET ',
      url: 'https://newapi.asmrhentai.net.invalid/a.opus',
    );
    await service.updateQueue([wrongHost]);
    expect(player.receivedHeaders, isNull);
    expect(AudioStreamStrategy.shouldTryHeaderAwareFallback(wrongHost), isFalse);
    final chain = PlaybackRequest(opus.url, {...opus.playbackHeaders, 'Range': 'bytes=0-'});
    chain.redirect([wrongHost.url]);
    expect(chain.headers, {'Range': 'bytes=0-'});
    chain.redirect([opus.url.replaceFirst('a_cpz', 'a_nk0')]);
    expect(chain.headers, {'Range': 'bytes=0-'});
  });

  for (final status in [403, 302]) {
    test('Opus $status rejection cannot be bypassed by native or app retries', () async {
      final player = _OpusPlayer()..prepareGate = Completer<Duration?>();
      final service = AudioPlayerService.forTesting(player);
      addTearDown(service.dispose);
      final load = expectLater(service.updateQueue([opus]),
          throwsA(status == 403 ? OpusFailure.http : OpusFailure.playback));
      await player.preparing.future;
      final client = _Transport()..request.response = _Denied(status);
      var requests = 0;
      await HttpOverrides.runZoned(() async {
        for (var i = 0; i < 2; i++) {
          await expectLater(player.initial!.request(), throwsA(isA<HttpException>()));
        }
      }, createHttpClient: (_) {
        requests++;
        return client;
      });
      player.prepareGate!.completeError(PlayerException(0, 'source failed'));
      await load;
      expect(requests, 1);
      expect(player.fallback, isNull);
      expect(player.received, isNull);
    });
  }

  testWidgets('RJ244551 can recover when native prepare never returns', (tester) async {
    final player = _OpusPlayer()..prepareGate = Completer<Duration?>();
    final service = AudioPlayerService.forTesting(player);
    final load = service.updateQueue([opus]);
    await player.preparing.future;
    await tester.pump(const Duration(seconds: 24));
    expect(player.fallback?.uri.toString(), opus.url);
    await load;
    expect(player.starts, 0);
    player.prepareGate!.completeError(PlayerInterruptedException('aborted'));
    await tester.pump();
    expect(service.currentTrack, same(opus));
    await service.dispose();
  });

  testWidgets('zero-position buffering without a native error retries only once', (tester) async {
    final player = _OpusPlayer();
    final service = AudioPlayerService.forTesting(player);
    final failures = <OpusFailure>[];
    service.onOpusFailure = failures.add;
    await service.updateQueue([opus]);
    await service.play();
    await tester.pump(const Duration(seconds: 24));
    expect(player.starts, 2);
    expect(player.fallback?.contentTypeOverride, 'audio/ogg');
    await tester.pump(const Duration(seconds: 24));
    expect(player.starts, 2);
    expect(player.playing, isFalse);
    expect(failures, [OpusFailure.timeout]);
    await service.dispose();
  });

  testWidgets('late Opus prepare cannot replace or clear a newer queue', (tester) async {
    final gate = Completer<Duration?>();
    final player = _OpusPlayer()..prepareGate = gate;
    final service = AudioPlayerService.forTesting(player);
    final superseded = expectLater(
      service.updateQueue([opus]),
      throwsA(isA<PlayerInterruptedException>()),
    );
    await player.preparing.future;
    player.prepareGate = null;
    const next = AudioTrack(id: 'new', title: 'New', url: 'https://media.invalid/a.m3u8');
    await service.updateQueue([next]);
    gate.completeError(PlayerException(0, 'source error'));
    await superseded;
    expect(player.received, next.url);
    expect(player.receivedHeaders, isNull);
    expect(service.currentTrack, same(next));
    expect(player.fallback, isNull);
    await service.dispose();
  });

  testWidgets('pause during Opus prepare interrupts without a second load', (tester) async {
    final gate = Completer<Duration?>();
    final player = _OpusPlayer()..prepareGate = gate;
    final service = AudioPlayerService.forTesting(player);
    final interrupted = expectLater(
      service.updateQueue([opus]),
      throwsA(isA<PlayerInterruptedException>()),
    );
    await player.preparing.future;
    await service.pause();
    gate.completeError(PlayerException(0, 'paused'));
    await interrupted;
    expect(player.starts, 0);
    expect(player.fallback, isNull);
    await service.dispose();
  });

  testWidgets('timeout switching to protected audio stops the failed source', (tester) async {
    final player = _OpusPlayer()
      ..prepareGate = Completer<Duration?>()
      ..loadGate = Completer<void>();
    final service = AudioPlayerService.forTesting(player);
    const first = AudioTrack(id: 'first', title: 'First', url: 'https://media.invalid/a.m3u8');
    await service.updateQueue([first, opus]);
    await service.play();
    final next = expectLater(service.skipToNext(), throwsA(OpusFailure.timeout));
    await player.preparing.future;
    player.prepareGate!.completeError(PlayerException(0, 'source error'));
    await player.loading.future;
    await tester.pump(const Duration(seconds: 24));
    await next;
    expect(player.playing, isFalse);
    player.loadGate!.complete();
    await service.dispose();
  });

  for (final event in ['pause', 'progress', 'lost VPN']) {
    testWidgets('Opus startup recovery respects $event', (tester) async {
      final player = _OpusPlayer();
      final service = AudioPlayerService.forTesting(player);
      addTearDown(() => VpnRoute.blocked = false);
      await service.updateQueue([opus]);
      await service.play();
      switch (event) {
        case 'pause':
          await service.pause();
        case 'progress':
          player.position = const Duration(seconds: 1);
          player.positions.add(player.position);
        case 'lost VPN':
          VpnRoute.close();
      }
      await tester.pump(const Duration(seconds: 24));
      expect(player.starts, 1);
      expect(player.fallback, isNull);
      await service.dispose();
    });
  }

  for (final status in ['full', 'partial', 'wrong offset', 'forbidden']) {
    test('Opus tail request: $status', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final body = List.generate(32, (i) => i);
      server.listen((request) async {
        expect(request.headers.value('range'), 'bytes=16-23');
        expect(request.headers.value('cookie'), isNull);
        expect(request.headers.value('authorization'), isNull);
        final response = request.response;
        response.headers.set('content-type', 'audio/ogg; private=$session');
        switch (status) {
          case 'full':
            response.contentLength = body.length;
            response.add(body);
          case 'partial':
          case 'wrong offset':
            response.statusCode = 206;
            final start = status == 'partial' ? 16 : 0;
            response.headers.set('content-range', 'bytes $start-${start + 7}/32');
            response.add(body.sublist(start, start + 8));
          case 'forbidden':
            response.statusCode = 403;
        }
        await response.close();
      });
      final source = CachingStreamAudioSource(
        uri: Uri.parse('http://media.invalid/$status.opus?sig=${marker()}'),
        hash: marker(),
        contentTypeOverride: 'audio/ogg',
      );
      await HttpOverrides.runWithHttpOverrides(() async {
        final request = source.request(16, 24);
        if (status == 'wrong offset' || status == 'forbidden') {
          await expectLater(request, throwsA(isA<HttpException>()));
        } else {
          final result = await request;
          final bytes = await result.stream.expand((b) => b).toList();
          expect(result.offset, status == 'full' ? isNull : 16);
          expect(result.sourceLength, 32);
          expect(result.contentLength, status == 'full' ? 32 : 8);
          expect(bytes, status == 'full' ? body : body.sublist(16, 24));
        }
      }, _Loopback(server.port));
      final logs = LogService.instance.logs.where((e) => e.tag == 'Audio')
          .map((e) => e.message).join('\n');
      if (status == 'forbidden') expect(logs, contains('HTTP 403'));
      expect(logs, isNot(contains(session)));
      expect(logs, isNot(contains('media.invalid')));
    });
  }

  test('RJ244551 retries a native stream error while play is still pending', () async {
    final player = _OpusPlayer();
    final service = AudioPlayerService.forTesting(player);
    final failures = <OpusFailure>[];
    service.onOpusFailure = failures.add;
    addTearDown(service.dispose);
    await service.updateQueue([opus]);
    await service.play();
    expect(player.initial?.uri.toString(), opus.url);
    expect(player.received, isNull);
    expect(player.directPlay.isCompleted, isFalse);
    player.events.addError(PlatformException(code: '0', message: 'private error'));
    expect(player.directPlay.isCompleted, isTrue);
    await player.retried.future;
    expect(player.fallback!.uri.toString(), opus.url);
    expect(player.fallback!.headers, opus.playbackHeaders);
    expect(player.fallback!.contentTypeOverride, 'audio/ogg');
    player.events.addError(PlatformException(code: '0'));
    expect(player.starts, 2);
    expect(player.playing, isFalse);
    expect(failures, [OpusFailure.playback]);
    expect(LogService.instance.logs.any((e) => e.message.contains('private error')), isFalse);
  });

  for (final interruption in ['pause', 'new queue', 'lost VPN']) {
    test('$interruption during Opus recovery cancels the pending restart', () async {
      final player = _OpusPlayer()..loadGate = Completer<void>();
      final service = AudioPlayerService.forTesting(player);
      addTearDown(service.dispose);
      addTearDown(() => VpnRoute.blocked = false);
      await service.updateQueue([opus]);
      await service.play();
      player.events.addError(PlatformException(code: '0'));
      await player.loading.future;
      switch (interruption) {
        case 'pause':
          await service.pause();
        case 'new queue':
          await service.updateQueue([opus.copyWith(id: 'other')]);
          expect(service.currentTrack?.id, 'other');
          expect(player.replacement, isNotNull);
        case 'lost VPN':
          VpnRoute.close();
      }
      player.loadGate!.complete();
      await player.loadGate!.future;
      await service.persistPlaybackPosition();
      expect(player.starts, 1);
      expect(player.playing, isFalse);
    });
  }

  for (final source in [null, 'asmr_one', 'hentai_asmr']) {
    test('offline append selects the verified file over an existing $source URL', () async {
      const local = AudioTrack(
        id: 'same', hash: 'same', title: 'Track01.wav', workId: 1683351,
        sourceKey: 'asmr_one', sourceTrackId: 'same',
        url: 'file:///downloads/1683351/Track01.wav',
      );
      final remote = AudioTrack(
        id: local.id, hash: local.hash, title: local.title, workId: local.workId,
        sourceKey: source, url: 'https://media.invalid/old.wav',
      );
      final service = AudioPlayerService.forTesting(_Player(), queue: [remote]);
      addTearDown(service.dispose);
      VpnRoute.blocked = true;
      addTearDown(() => VpnRoute.blocked = false);
      final target = (await service.appendTracks([local]))[local.id]!;
      expect(service.queue[target].url, local.url);
      expect(service.queue[target].playbackHeaders, isEmpty);
      expect(service.queue[target].sourceTrackId, 'same');
      expect((await service.appendTracks([local]))[local.id], target);
      if (source == 'hentai_asmr') {
        expect(service.queue.first, remote);
        expect(service.queue, hasLength(2));
      } else {
        expect(service.queue, hasLength(1));
      }
    });
  }

  test('a lost VPN blocks HLS start and replay', () async {
    final player = _Player();
    final service = AudioPlayerService.forTesting(player);
    addTearDown(service.dispose);
    addTearDown(() => VpnRoute.blocked = false);
    const track = AudioTrack(id: 'vpn', title: 'track', url: 'https://media.invalid/a.m3u8');
    await service.updateQueue([track]);
    player.received = null;
    VpnRoute.close();
    await service.play();
    expect(player.starts, 0);
    await expectLater(service.updateQueue([track]), throwsStateError);
    expect(player.received, isNull);
    expect(service.currentTrack, isNull);
  });

  test('direct history fallback removes only the copied app token', () async {
    final player = _Player();
    final service = AudioPlayerService.forTesting(player);
    addTearDown(service.dispose);
    final signed =
        'https://media.invalid/clip.m3u8?token=${marker()}&sig=A%2Fb';
    await service.updateQueue([
      AudioTrack(id: 'old', title: 'old', url: '$signed&token=$session'),
    ]);
    expect(player.received == signed, isTrue);
  });

  test(
    'a legacy URL without a hash cannot pass a session in its path',
    () async {
      final player = _Player();
      final service = AudioPlayerService.forTesting(player);
      addTearDown(service.dispose);
      final load = service.updateQueue([
        AudioTrack(
          id: 'old',
          title: 'old',
          url: 'https://media.invalid/$session/clip',
        ),
      ]);
      await expectLater(load, throwsStateError);
      expect(player.received == null, isTrue);
    },
  );

  test(
    'a provider cannot replay one cookie from a multi-cookie session',
    () async {
      await StorageService.setString('server_cookie', 'locale=id; $cookie');
      final player = _Player();
      final service = AudioPlayerService.forTesting(player);
      addTearDown(service.dispose);
      final load = service.updateQueue([
        AudioTrack(
          id: 'old',
          title: 'old',
          url: 'https://media.invalid/clip.m3u8',
          playbackHeaders: {'Cookie': cookie},
        ),
      ]);
      await expectLater(load, throwsStateError);
      expect(player.received == null, isTrue);
    },
  );

  test(
    'stream transport failures are safe for the just_audio proxy log',
    () async {
      final transport = _Transport()..failOpen = true;
      final logs = LogService.instance..clear();
      final source = CachingStreamAudioSource(
        uri: Uri.parse('$authOrigin/clip?token=$session'),
        hash: marker(),
      );
      await HttpOverrides.runZoned(() async {
        try {
          await source.request();
        } catch (error, stack) {
          logs.captureOutput('Proxy request failed: $error\n$stack');
        }
      }, createHttpClient: (_) => transport);
      expect(transport.target != null, isTrue);
      expect(logs.logs, isNotEmpty);
      expect(
        logs.logs.any((entry) => entry.message.contains(session)),
        isFalse,
      );
      expect(logs.exportAsText().contains(session), isFalse);
    },
  );

  test(
    'a regular cache failure can still retry the signed media URL',
    () async {
      final player = _Player();
      final service = AudioPlayerService.forTesting(player);
      addTearDown(service.dispose);
      final transport = _Transport()..failOpen = true;
      const signed = 'https://media.invalid/clip.mp3?sig=A%2Fb&part=1&part=2';
      await HttpOverrides.runZoned(() async {
        await service.updateQueue([
          AudioTrack(id: 'clip', title: 'clip', url: signed, hash: marker()),
        ]);
      }, createHttpClient: (_) => transport);
      expect(transport.target != null, isTrue);
      expect(player.received == signed, isTrue);
    },
  );

  test(
    'an unsafe cache redirect cannot be retried by the native player',
    () async {
      const origin = 'http://api.invalid';
      await StorageService.setString('server_host', origin);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final player = _Player();
      final service = AudioPlayerService.forTesting(player);
      addTearDown(service.dispose);
      var requests = 0;
      server.listen((request) async {
        requests++;
        final response = request.response;
        if (request.uri.path == '/start') {
          response.statusCode = 302;
          response.headers.set(
            'location',
            'http://cdn.invalid/audio?copy=$session',
          );
        }
        await response.close();
      });
      await HttpOverrides.runWithHttpOverrides(() async {
        final load = service.updateQueue([
          AudioTrack(
            id: 'clip',
            title: 'clip',
            url: '$origin/start?token=$session',
            hash: marker(),
          ),
        ]);
        await expectLater(load, throwsStateError);
      }, _Loopback(server.port));
      expect(requests, 1);
      expect(player.received == null, isTrue);
    },
  );

  test(
    'a provider referer cannot relay app credentials to the player',
    () async {
      final player = _Player();
      final service = AudioPlayerService.forTesting(player);
      addTearDown(service.dispose);
      final load = service.updateQueue([
        AudioTrack(
          id: 'clip',
          title: 'clip',
          url: 'https://media.invalid/live.m3u8',
          playbackHeaders: {'Referer': '$authOrigin/page?token=$session'},
        ),
      ]);
      await expectLater(load, throwsStateError);
      expect(player.received == null, isTrue);
    },
  );

  test('HentaiASMR public MP3 referer is confined to the exact HTTPS CDN', () {
    const url = 'https://cdn.hentaiasmr.moe/mf/fixture/01.mp3';
    final chain = PlaybackRequest(url, {});
    expect(chain.headers, {'Referer': 'https://hentaiasmr.moe/'});
    chain.redirect(['https://media.invalid/a.mp3']);
    expect(chain.headers, isEmpty);
    chain.redirect(['$url?another']);
    expect(chain.headers, isEmpty);
    for (final other in [
      url.replaceFirst('https:', 'http:'),
      url.replaceFirst('.moe/', '.moe.invalid/'),
      url.replaceFirst('.moe/', '.moe:8443/'),
      url.replaceFirst('/mf/', '/other/'),
    ]) {
      expect(PlaybackRequest(other, {}).headers, isEmpty);
    }
  });

  test('External redirects keep range but drop provider headers outside the player origins', () {
    const headers = {
      'Referer': 'https://asmr18.fans/boys/rj123456/',
      'Origin': 'https://asmr18.fans',
      'User-Agent': 'Hiraukan/3.8 UnifiedSources',
      'Range': 'bytes=5-',
    };
    final chain = PlaybackRequest('https://asmr18.fans/file.mp3', headers);
    chain.redirect(['https://cdn3.cloudintech.net/file.mp3']);
    expect(chain.headers, headers);
    chain.redirect(['https://cdn3.cloudintech.net.invalid/file.mp3']);
    expect(chain.headers, {'Range': 'bytes=5-'});
    chain.redirect(['https://asmr18.fans/file2.mp3']);
    expect(chain.headers, {'Range': 'bytes=5-'});
  });

  for (final preload in [false, true]) {
    for (final route in [
      'same',
      'port',
      'subdomain',
      'external',
      'downgrade',
      'redirect',
      'echo',
      'nested echo',
      'cookie echo',
      'query key echo',
      'loop',
      'invalid',
    ]) {
      test('${preload ? "preload" : "stream"}: $route', () async {
        const origin = 'http://api.invalid';
        const cdn = 'http://cdn.api.invalid';
        await StorageService.setString(
          'server_host',
          route == 'downgrade' ? authOrigin : origin,
        );
        final hash = marker();
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        final seen = <(bool, bool, bool, bool)>[];
        final first = Completer<void>();
        final signed = 'token=${marker()}&sig=A%2FB&part=1&part=2';
        final start = switch (route) {
          'external' => 'http://other.invalid',
          'port' => '$origin:8081',
          'subdomain' => cdn,
          _ => origin,
        };
        final authenticated = start == origin && route != 'downgrade';
        final url = '$start/start?${authenticated ? "token=$session" : signed}';
        final invalid = [
          'echo',
          'nested echo',
          'cookie echo',
          'query key echo',
          'loop',
          'invalid',
        ].contains(route);
        server.listen((request) async {
          final headers = request.headers;
          seen.add((
            headers.value('cookie') == cookie,
            request.uri.queryParameters['token'] == session,
            headers.value('range') == 'bytes=0-3',
            headers.value('referer') == 'https://provider.invalid/',
          ));
          if (!first.isCompleted) first.complete();
          final response = request.response;
          if (request.uri.path == '/start' &&
              (route == 'redirect' || invalid)) {
            response.statusCode = 302;
            response.headers.set('location', switch (route) {
              'echo' => '$cdn/end?forward=$session',
              'nested echo' => '$cdn/end?from=${Uri.encodeQueryComponent(url)}',
              'cookie echo' => '$cdn/end?$cookie',
              'query key echo' => '$cdn/end?$session',
              'loop' => request.uri.toString(),
              'invalid' => 'file:///invalid',
              _ => '/same',
            });
          } else if (request.uri.path == '/same') {
            response.statusCode = 307;
            response.headers.set('location', '$cdn/end?$signed');
          } else if ((!authenticated || request.uri.path == '/end') &&
              request.uri.query != signed) {
            response.statusCode = 403;
          } else {
            response.contentLength = 4;
            response.add([1, 2, 3, 4]);
          }
          await response.close();
        });
        await HttpOverrides.runWithHttpOverrides(() async {
          const headers = {'Referer': 'https://provider.invalid/'};
          if (preload) {
            final player = _Player();
            final service = AudioPlayerService.forTesting(
              player,
              queue: [
                const AudioTrack(
                  id: 'now',
                  title: 'now',
                  url: 'file:///local.mp3',
                ),
                AudioTrack(
                  id: 'next',
                  title: 'next',
                  url: url,
                  hash: hash,
                  playbackHeaders: headers,
                ),
              ],
            );
            addTearDown(service.dispose);
            player.positions.add(const Duration(seconds: 57));
            await first.future.timeout(const Duration(seconds: 5));
            final path = await CacheService.settleAudioCacheDownload(
              hash,
              timeout: const Duration(seconds: 5),
            );
            if (invalid) {
              expect(path, isNull);
            } else {
              expect(await File(path!).readAsBytes(), [1, 2, 3, 4]);
            }
          } else {
            final stream = CachingStreamAudioSource(
              uri: Uri.parse(url),
              hash: hash,
              headers: headers,
            );
            final response = stream.request(0, 4);
            if (invalid) {
              await expectLater(response, throwsA(isA<HttpException>()));
            } else {
              expect(await (await response).stream.expand((b) => b).toList(), [
                1,
                2,
                3,
                4,
              ]);
            }
          }
        }, _Loopback(server.port));
        expect(seen, [
          (authenticated, authenticated, !preload, true),
          if (route == 'redirect') ...[
            (true, false, !preload, true),
            (false, false, !preload, true),
          ],
        ]);
      });
    }
  }
}
