import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:kikoeru_flutter/l10n/app_localizations.dart';
import 'package:kikoeru_flutter/src/models/audio_tap_playlist_mode.dart';
import 'package:kikoeru_flutter/src/models/audio_track.dart';
import 'package:kikoeru_flutter/src/models/work.dart';
import 'package:kikoeru_flutter/src/providers/audio_provider.dart';
import 'package:kikoeru_flutter/src/providers/auth_provider.dart';
import 'package:kikoeru_flutter/src/providers/subtitle_controller_provider.dart';
import 'package:kikoeru_flutter/src/screens/unified_work_detail_screen.dart';
import 'package:kikoeru_flutter/src/services/audio_player_service.dart';
import 'package:kikoeru_flutter/src/services/log_service.dart';
import 'package:kikoeru_flutter/src/services/storage_service.dart';
import 'package:kikoeru_flutter/src/services/track_playback_progress_store.dart';
import 'package:kikoeru_flutter/src/sources/source_adapter.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_models.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_preferences.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_provider.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_registry.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

const one = UnifiedSourceKind.asmrOne;
const second = UnifiedSourceKind.japaneseAsmr;
const work = Work(id: 123456, title: 'Work A', sourceId: 'RJ123456');
const other = Work(id: 654321, title: 'Work B', sourceId: 'RJ654321');
const host = 'https://api.invalid';
List<dynamic> audio(String title) => [
  {
    'type': 'audio',
    'title': title,
    'mediaStreamUrl': 'https://media.invalid/item.mp3',
  },
];

class Adapter extends Fake implements UnifiedSourceAdapter {
  Adapter(this.kind);
  @override
  final UnifiedSourceKind kind;
  int calls = 0;
  late Future<List<dynamic>> Function() tracks = () async =>
      audio('track ${kind.label}');
  late Future<Work> Function() detail = () async =>
      work.copyWith(title: 'detail ${kind.label}');
  @override
  Future<List<dynamic>> loadTracks(UnifiedSourceRef ref) {
    calls++;
    return tracks();
  }

  @override
  Future<Work> loadDetail(UnifiedSourceRef ref) => detail();
  @override
  Future<UnifiedSourceHealth> checkHealth() async =>
      UnifiedSourceHealth.healthy;
}

class Auth extends StateNotifier<AuthState> implements AuthNotifier {
  Auth() : super(const AuthState(host: host));
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

// Keep the bundle write queue out of the widget tests' separate fake clocks.
class Sources extends UnifiedSourceService {
  Sources({required super.adapters, required super.registry});
  @override
  Future<UnifiedWorkBundle?> hydrateWork(
    Work w, {
    UnifiedSourceKind? origin,
  }) async => registry.ensureFromWork(w, origin: origin);
}

class Backend extends Fake implements AudioPlayerService {
  List<AudioTrack> received = [];
  bool failLoad = false;
  @override
  List<AudioTrack> get queue => received;
  @override
  Future<void> updatePrivacySettings({
    required bool enabled,
    required bool blurCover,
    required bool maskTitle,
    required String customTitle,
  }) async {}
  @override
  Future<void> updateHapticsSettings({
    required bool enabled,
    required double intensity,
  }) async {}
  @override
  Future<void> updateQueue(
    List<AudioTrack> tracks, {
    int startIndex = 0,
  }) async {
    received = tracks;
    if (failLoad) throw StateError('private provider error');
  }

  @override
  Future<void> play() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final registry = UnifiedSourceRegistry.instance;
  late Directory dir;
  late Adapter a, b;
  late UnifiedSourceService service;
  void register(Work w, List<UnifiedSourceKind> kinds) {
    registry.register(
      UnifiedWorkBundle(
        work: w,
        canonicalKey: 'id:${w.sourceId}',
        sources: [
          for (final k in kinds)
            UnifiedSourceRef(
              source: k,
              localId: '${w.id}',
              detailUrl: 'https://example.invalid/${w.id}',
            ),
        ],
      ),
    );
  }

  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('selection-review-');
    Hive.init(dir.path);
    SharedPreferences.setMockInitialValues({});
    await StorageService.init();
  });
  tearDownAll(() async {
    registry.clear();
    await Hive.close();
    await dir.delete(recursive: true);
  });
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    registry.clear();
    register(work, [one, second]);
    register(other, [one]);
    a = Adapter(one);
    b = Adapter(second);
    service = UnifiedSourceService(adapters: [a, b], registry: registry);
  });

  Future<void> show(WidgetTester t, Work w, {Backend? backend}) async {
    t.view.physicalSize = const Size(850, 3300);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(
      ProviderScope(
        key: UniqueKey(),
        overrides: [
          authProvider.overrideWith((ref) => Auth()),
          if (backend != null)
            audioPlayerServiceProvider.overrideWithValue(backend),
          currentTrackProvider.overrideWith((ref) => const Stream.empty()),
          positionProvider.overrideWith((ref) => const Stream.empty()),
          durationProvider.overrideWith((ref) => const Stream.empty()),
          currentTimedSubtitleProvider.overrideWithValue(null),
          unifiedSourceServiceProvider.overrideWithValue(
            Sources(adapters: [a, b], registry: registry),
          ),
        ],
        child: MaterialApp(
          localizationsDelegates: S.localizationsDelegates,
          supportedLocales: S.supportedLocales,
          home: UnifiedWorkDetailScreen(work: w),
        ),
      ),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
  }

  Future<void> choose(WidgetTester t, String name) async {
    await t.tap(find.widgetWithText(ChoiceChip, name));
    await t.pump();
    await t.pump(const Duration(milliseconds: 250));
  }

  for (final (label, files) in [
    (
      'image',
      [
        {
          'type': 'image',
          'title': 'cover.jpg',
          'url': 'https://media.invalid/cover.jpg',
        },
      ],
    ),
    (
      'empty folder',
      [
        {'type': 'folder', 'children': []},
      ],
    ),
    (
      'metadata',
      [
        {'type': 'text', 'title': 'notes.txt'},
      ],
    ),
    (
      'invalid URL',
      [
        {
          'type': 'audio',
          'title': 'audio.mp3',
          'mediaStreamUrl': 'unsupported:clip',
        },
      ],
    ),
    (
      'missing host',
      [
        {'type': 'audio', 'mediaStreamUrl': 'https:///track.mp3'},
      ],
    ),
    (
      'missing URL',
      [
        {'type': 'audio', 'title': 'missing.mp3'},
      ],
    ),
    (
      'blank URL',
      [
        {'type': 'audio', 'mediaStreamUrl': '  '},
      ],
    ),
    (
      'non-audio list',
      [
        {'type': 'subtitle', 'title': 'notes.srt'},
        {'type': 'text', 'title': 'info'},
      ],
    ),
  ]) {
    test('IR-007 auto skips $label', () async {
      a.tracks = () async => files;
      final resolved = await service.resolveTracks(work);
      final tracks = service.buildAudioTracks(
        work: work,
        resolved: resolved,
        host: host,
        token: '',
      );
      expect((resolved.source.source, b.calls, tracks.length), (second, 1, 1));
    });
  }
  testWidgets('IR-007 manual stays on empty source', (t) async {
    b.tracks = () async => [];
    await show(t, work);
    expect(find.text('track ASMR.one'), findsOneWidget);
    final before = a.calls;
    await choose(t, second.label);
    expect(await UnifiedSourcePreferences.loadPreferredSource(), second);
    expect(
      (a.calls - before, find.text('track ASMR.one').evaluate().length),
      (0, 0),
    );
    expect(
      find.textContaining(
        'Tidak ada audio yang dapat diputar dari JapaneseASMR',
      ),
      findsOneWidget,
    );
  });
  testWidgets('IR-007 manual failure waits for explicit Otomatis', (t) async {
    await UnifiedSourcePreferences.savePreferredSource(second);
    b.tracks = () async => throw StateError('provider unavailable');
    await show(t, work);
    final manualCalls = a.calls;
    await choose(t, 'Otomatis');
    expect(await UnifiedSourcePreferences.loadPreferredSource(), isNull);
    expect(find.text('track ASMR.one'), findsOneWidget);
    expect((manualCalls, a.calls), (0, 1));
  });
  testWidgets(
    'IR-007 playback failure shows safe feedback without switching mirrors',
    (t) async {
      final backend = Backend()..failLoad = true;
      await show(t, work, backend: backend);
      await t.tap(find.text('Putar semua (1)'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(backend.received.single.sourceKey, one.id);
      expect(find.text('Audio gagal diputar. Coba lagi.'), findsOneWidget);
      expect(find.textContaining('private provider error'), findsNothing);
      expect(b.calls, 0);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets('IR-007 every source failed or returned no audio', (t) async {
    a.tracks = () async => [
      {'type': 'image'},
    ];
    b.tracks = () async => throw StateError('unavailable');
    await show(t, work);
    expect((a.calls, b.calls), (1, 1));
    expect(
      find.text('Tidak ada audio yang dapat diputar dari sumber yang dicoba.'),
      findsOneWidget,
    );
    expect(find.text('Coba lagi'), findsOneWidget);
  });
  testWidgets('IR-007 automatic fallback shows the effective playable mirror', (
    t,
  ) async {
    a.tracks = () async => [
      {'type': 'folder', 'children': []},
    ];
    await show(t, work);
    expect(find.text('track JapaneseASMR'), findsOneWidget);
    expect(find.text('Sumber audio: JapaneseASMR'), findsOneWidget);
    expect(await UnifiedSourcePreferences.loadPreferredSource(), isNull);
  });
  testWidgets('IR-010 actual selection persists through B and return to A', (
    t,
  ) async {
    await show(t, work);
    await choose(t, second.label);
    expect(find.text('track JapaneseASMR'), findsOneWidget);
    expect(await UnifiedSourcePreferences.loadPreferredSource(), second);
    await show(t, other);
    expect(find.text('track ASMR.one'), findsOneWidget);
    final saved = await UnifiedSourcePreferences.loadPreferredSource();
    await show(t, work);
    expect(
      (saved, find.text('track JapaneseASMR').evaluate().length),
      (second, 1),
    );
  });
  testWidgets(
    'IR-010 cold start after temporary fallback retains the explicit choice',
    (t) async {
      await UnifiedSourcePreferences.savePreferredSource(second);
      await show(t, other);
      expect(find.text('track ASMR.one'), findsOneWidget);
      final prefs = await SharedPreferences.getInstance();
      final persisted = prefs.getString('unified_source_preferred_v1');
      await t.pumpWidget(const SizedBox());
      registry.clear();
      SharedPreferences.setMockInitialValues({
        if (persisted != null) 'unified_source_preferred_v1': persisted,
      });
      register(work, [one, second]);
      await show(t, work);
      expect(find.text('track JapaneseASMR'), findsOneWidget);
      expect(await UnifiedSourcePreferences.loadPreferredSource(), second);
    },
  );
  testWidgets(
    'IR-010 unavailable preference stays visible until explicit Otomatis',
    (t) async {
      await UnifiedSourcePreferences.savePreferredSource(second);
      await show(t, other);
      expect(find.textContaining('Pilihan Anda: JapaneseASMR'), findsOneWidget);
      expect(find.text('Sumber audio: ASMR.one'), findsOneWidget);
      expect(await UnifiedSourcePreferences.loadPreferredSource(), second);
      await choose(t, 'Otomatis');
      expect(await UnifiedSourcePreferences.loadPreferredSource(), isNull);
      await show(t, work);
      expect(find.text('track ASMR.one'), findsOneWidget);
    },
  );
  testWidgets(
    'IR-010 legacy download-only preference is never used for playback or erased',
    (t) async {
      const legacy = UnifiedSourceKind.eroVoice;
      await UnifiedSourcePreferences.savePreferredSource(legacy);
      await show(t, work);
      expect(find.text('track ASMR.one'), findsOneWidget);
      expect(await UnifiedSourcePreferences.loadPreferredSource(), legacy);
      expect(find.textContaining('Pilihan Anda: EroVoice'), findsOneWidget);
    },
  );
  test(
    'IR-007 skips download-only mirrors when seeking usable audio',
    () async {
      final downloads = Adapter(UnifiedSourceKind.eroVoice);
      register(work, [downloads.kind]);
      a.tracks = () async => [
        {'type': 'image'},
      ];
      final resolver = UnifiedSourceService(
        adapters: [downloads, a, b],
        registry: registry,
      );
      final resolved = await resolver.resolveTracks(
        work,
        preferredSource: downloads.kind,
      );
      expect((downloads.calls, resolved.source.source), (0, second));
    },
  );
  for (final fail in [false, true]) {
    testWidgets(
      'IR-011 late A ${fail ? "failure" : "success"} must not affect B',
      (t) async {
        final d = Completer<Work>();
        final f = Completer<List<dynamic>>();
        a.detail = () => d.future;
        a.tracks = () => f.future;
        await UnifiedSourcePreferences.savePreferredSource(one);
        await show(t, work);
        expect(a.calls, 1);
        await choose(t, second.label);
        expect(find.text('detail JapaneseASMR'), findsOneWidget);
        expect(find.text('track JapaneseASMR'), findsOneWidget);
        d.complete(work.copyWith(title: 'old detail'));
        if (fail) {
          f.completeError(StateError('old failure'));
        } else {
          f.complete(audio('old track'));
        }
        await t.pump();
        await t.pump();
        expect(
          (
            find.text('detail JapaneseASMR').evaluate().length,
            find.text('track JapaneseASMR').evaluate().length,
            b.calls,
          ),
          (1, 1, 1),
        );
      },
    );
  }
  testWidgets(
    'IR-011 three choices discard the first result even for the same source',
    (t) async {
      await show(t, work);
      final old = Completer<List<dynamic>>();
      b.tracks = () => old.future;
      await choose(t, second.label);
      await choose(t, one.label);
      b.tracks = () async => audio('latest');
      await choose(t, second.label);
      expect(find.text('latest'), findsOneWidget);
      old.complete(audio('obsolete'));
      await t.pump();
      await t.pump();
      expect(find.text('latest'), findsOneWidget);
      expect(find.text('obsolete'), findsNothing);
      expect(await UnifiedSourcePreferences.loadPreferredSource(), second);
    },
  );
  testWidgets('IR-011 retry replaces pending detail and earlier tracks', (
    t,
  ) async {
    final old = Completer<Work>();
    a.detail = () => old.future;
    a.tracks = () async => [];
    b.tracks = () async => [];
    await show(t, work);
    a.detail = () async => work.copyWith(title: 'retry detail');
    a.tracks = () async => audio('retried');
    await t.tap(find.text('Coba lagi'));
    await t.pump();
    await t.pump();
    old.complete(work.copyWith(title: 'obsolete detail'));
    await t.pump();
    await t.pump();
    expect(find.text('retried'), findsOneWidget);
    expect(find.text('retry detail'), findsOneWidget);
    expect(find.text('Coba lagi'), findsNothing);
  });
  testWidgets(
    'IR-011 refresh while loading owns progress, loading and errors',
    (t) async {
      final first = Completer<List<dynamic>>();
      final last = Completer<List<dynamic>>();
      a.tracks = () => first.future;
      await show(t, work);
      a.tracks = () => last.future;
      await t.tap(find.byTooltip('Refresh semua sumber'));
      await t.pump();
      first.complete(audio('stale track'));
      await t.pump();
      await t.pump();
      final loading = find
          .byType(CircularProgressIndicator)
          .evaluate()
          .isNotEmpty;
      const track = AudioTrack(
        id: 'saved',
        title: 'saved',
        url: 'https://media.invalid/item.mp3',
        sourceKey: 'asmr_one',
        sourceWorkId: '123456',
        sourceTrackId: 'saved',
      );
      await TrackPlaybackProgressStore.instance.save(
        track,
        const Duration(seconds: 25),
        duration: const Duration(seconds: 100),
      );
      last.complete([
        {
          'type': 'audio',
          'title': 'saved',
          'id': 'saved',
          'mediaStreamUrl': track.url,
        },
      ]);
      await t.pump();
      await t.pump();
      expect(find.text('Terakhir 25%'), findsOneWidget);
      expect(find.text('stale track'), findsNothing);
      expect(find.text('Coba lagi'), findsNothing);
      expect(loading, isTrue);
    },
  );
  testWidgets(
    'IR-011 leaving during manual load discards failure without new requests',
    (t) async {
      final pending = Completer<List<dynamic>>();
      final detail = Completer<Work>();
      await UnifiedSourcePreferences.savePreferredSource(one);
      a.tracks = () => pending.future;
      a.detail = () => detail.future;
      await show(t, work);
      expect(a.calls, 1);
      await t.pumpWidget(const SizedBox());
      pending.completeError(StateError('late failure'));
      detail.complete(work);
      await t.pump();
      expect(t.takeException(), isNull);
      expect(b.calls, 0);
    },
  );
  test(
    'security: resolver preserves public and signed external URLs, and authenticates only the server',
    () async {
      final token = Random.secure().nextInt(1 << 30).toString();
      for (final (url, same) in [
        ('$host:443/clip.mp3', true),
        ('/api/media/stream/test?part=2#clip', true),
        ('https://cdn.api.invalid/clip.mp3', false),
        ('$host:8443/clip.mp3', false),
        ('http://api.invalid/clip.mp3', false),
        ('https://media.invalid/clip.mp3?sig=a%2Fb&part=1&part=2', false),
        ('https://media.invalid/clip.mp3?token=provider&sig=a%2Fb', false),
      ]) {
        final resolved = ResolvedSourceTracks(
          source: registry.bundleFor(work.id)!.sources.first,
          files: [
            {'type': 'audio', 'mediaStreamUrl': url},
          ],
          usedFallback: false,
        );
        final target = service
            .buildAudioTracks(
              work: work,
              resolved: resolved,
              host: host,
              token: token,
            )
            .single
            .url;
        expect(Uri.parse(target).queryParameters['token'] == token, same);
        if (!same) expect(target == url, isTrue);
      }
    },
  );
  test('security: session must stay off an unrelated media origin', () async {
    final random = Random.secure();
    final token = List.generate(
      32,
      (_) => random.nextInt(16).toRadixString(16),
    ).join();
    final resolved = await service.resolveTracks(work);
    final tracks = service.buildAudioTracks(
      work: work,
      resolved: resolved,
      host: host,
      token: token,
    );
    final destination = Uri.parse(tracks.single.url);
    expect(destination.origin == Uri.parse(host).origin, isFalse);
    expect(
      destination.queryParameters['token'] == token,
      isFalse,
      reason: 'session copied into external track URL',
    );
  });
  test('security: same-origin playback must not export the session', () async {
    final random = Random.secure();
    final token = List.generate(
      32,
      (_) => random.nextInt(16).toRadixString(16),
    ).join();
    final tracks = service.buildAudioTracks(
      work: work,
      host: host,
      token: token,
      resolved: ResolvedSourceTracks(
        source: registry.bundleFor(work.id)!.sources.first,
        usedFallback: false,
        files: const [
          {
            'type': 'audio',
            'title': 'clip.mp3',
            'mediaStreamUrl': '/api/media/stream/test',
          },
        ],
      ),
    );
    expect(
      Uri.parse(tracks.single.url).queryParameters['token'] == token,
      isTrue,
    );
    final backend = Backend();
    final container = ProviderContainer(
      overrides: [audioPlayerServiceProvider.overrideWithValue(backend)],
    );
    addTearDown(container.dispose);
    final logs = LogService.instance..clear();
    addTearDown(logs.clear);
    await container
        .read(audioPlayerControllerProvider.notifier)
        .playTracks(tracks, playlistMode: AudioTapPlaylistMode.replaceQueue);
    expect(backend.received.length, 1);
    expect(logs.logs.any((e) => e.message.contains('startIndex=0')), isTrue);
    expect(
      (
        logs.logs.any((e) => e.message.contains(token)),
        logs.exportAsText().contains(token),
      ),
      (false, false),
      reason: 'unexpected session in (memory, export)',
    );
  });
}
