import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:just_audio/just_audio.dart';
import 'package:kikoeru_flutter/l10n/app_localizations.dart';
import 'package:kikoeru_flutter/src/models/audio_tap_playlist_mode.dart';
import 'package:kikoeru_flutter/src/models/audio_track.dart';
import 'package:kikoeru_flutter/src/models/download_task.dart';
import 'package:kikoeru_flutter/src/models/history_record.dart';
import 'package:kikoeru_flutter/src/models/local_work_mark.dart';
import 'package:kikoeru_flutter/src/models/work.dart';
import 'package:kikoeru_flutter/src/providers/audio_provider.dart';
import 'package:kikoeru_flutter/src/providers/auth_provider.dart';
import 'package:kikoeru_flutter/src/providers/history_provider.dart';
import 'package:kikoeru_flutter/src/providers/subtitle_controller_provider.dart';
import 'package:kikoeru_flutter/src/screens/unified_work_detail_screen.dart';
import 'package:kikoeru_flutter/src/screens/work_detail_screen.dart';
import 'package:kikoeru_flutter/src/services/audio_player_service.dart';
import 'package:kikoeru_flutter/src/services/download_service.dart';
import 'package:kikoeru_flutter/src/services/kikoeru_api_service.dart' show KikoeruApiService;
import 'package:kikoeru_flutter/src/services/local_work_mark_service.dart';
import 'package:kikoeru_flutter/src/services/storage_service.dart';
import 'package:kikoeru_flutter/src/sources/source_adapter.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_models.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_preferences.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_provider.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_registry.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_service.dart';
import 'package:kikoeru_flutter/src/widgets/history_work_card.dart';
import 'package:kikoeru_flutter/src/widgets/unified_resource_files.dart';
import 'package:kikoeru_flutter/src/widgets/unified_work_library_actions.dart';
import 'package:kikoeru_flutter/src/widgets/continue_listening_section.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _work = Work(id: 123456, title: 'Test work', sourceId: 'RJ123456');
const _japanese = UnifiedSourceKind.japaneseAsmr;
const _one = UnifiedSourceKind.asmrOne;
const _urls = {
  _one: 'https://www.asmr.one/work/RJ123456',
  _japanese: 'https://japaneseasmr.com/123/',
  UnifiedSourceKind.asmr18: 'https://asmr18.fans/boys/rj123456/',
  UnifiedSourceKind.asmrHentaiNet: 'https://asmrhentai.net/RJ123456',
  UnifiedSourceKind.hentaiAsmr: 'https://hentaiasmr.moe/rj123456.html',
  UnifiedSourceKind.eroVoice: 'https://erovoice.us/rj123456',
};

UnifiedWorkBundle _bundle(List<UnifiedSourceKind> kinds) => UnifiedWorkBundle(
  work: _work,
  canonicalKey: 'id:RJ123456',
  sources: [
    for (final kind in kinds)
      UnifiedSourceRef(
        source: kind,
        localId: kind == _one ? '123456' : 'RJ123456',
        detailUrl: _urls[kind]!,
      ),
  ],
);

const _legacy = AudioTrack(id: 'shared', hash: 'shared', title: 'Same title', url: 'file:///old');

const _saved = AudioTrack(
  id: 'old-id',
  title: 'Same title',
  url: 'https://old.example/media.m4a',
  hash: 'shared',
  sourceKey: 'japanese_asmr',
  sourceWorkId: 'RJ123456',
  sourceTrackId: 'chapter-2',
  startOffset: Duration(seconds: 258),
  endOffset: Duration(seconds: 683),
);

class _Adapter extends Fake implements UnifiedSourceAdapter {
  _Adapter(this.kind);
  @override
  final UnifiedSourceKind kind;
  int calls = 0;
  int detailCalls = 0;
  List<dynamic> files = [
    for (final (i, start) in [0, 258, 683, 800].indexed)
      {
        'type': 'audio',
        'title': 'Same title',
        'hash': 'shared',
        'sourceTrackId': 'chapter-${i + 1}',
        'mediaStreamUrl': 'https://new.example/media.m4a',
        'startOffset': start,
        if (i < 3) 'endOffset': [258, 683, 800][i],
      },
  ];

  @override
  Future<Work> loadDetail(UnifiedSourceRef ref) async {
    detailCalls++;
    return _work.copyWith(title: kind.label);
  }

  @override
  Future<List<dynamic>> loadTracks(UnifiedSourceRef ref) async {
    calls++;
    return files;
  }
}

class _Api extends Fake implements KikoeruApiService {
  final requests = <int>[];
  @override
  Future<List<dynamic>> getWorkTracks(int workId, {bool forceRefresh = false}) {
    requests.add(workId);
    // Stop at the API boundary, before the native Kikoeru player is invoked.
    return Completer<List<dynamic>>().future;
  }
}

// Avoid chaining preference writes across separate widget tests' fake clocks.
class _Sources extends UnifiedSourceService {
  _Sources({required super.adapters, required super.registry});

  @override
  Future<UnifiedWorkBundle?> hydrateWork(Work work, {UnifiedSourceKind? origin}) async =>
      registry.ensureFromWork(work, origin: origin);
}

class _Auth extends StateNotifier<AuthState> implements AuthNotifier {
  _Auth() : super(const AuthState());
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Player extends StateNotifier<AudioPlayerState> implements AudioPlayerController {
  _Player() : super(const AudioPlayerState());
  AudioTrack? selected;
  @override
  AudioTrack? get currentTrack => selected;
  Duration? relative;

  @override
  Future<void> playTracks(
    List<AudioTrack> tracks, {
    int startIndex = 0,
    Work? work,
    AudioTapPlaylistMode? playlistMode,
  }) async {
    selected = tracks[startIndex];
  }

  @override
  Future<void> seek(Duration position) async => relative = position;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Disk extends Fake implements DownloadService {
  final updates = StreamController<List<DownloadTask>>.broadcast();
  @override
  Stream<List<DownloadTask>> get tasksStream => updates.stream;
  @override
  List<DownloadTask> tasks = [
    DownloadTask(
      id: 'one',
      workId: _work.id,
      workTitle: _work.title,
      fileName: 'rain.mp3',
      hash: 'ero_voice:local',
      downloadUrl: '',
      createdAt: DateTime(2026),
      status: DownloadStatus.completed,
    ),
  ];
  @override
  Future<String?> getDownloadedFilePath(int workId, String? hash) async =>
      tasks.any((task) => task.workId == workId && task.hash == hash)
      ? '/device/rain.mp3'
      : null;
}

class _History extends StateNotifier<HistoryState> implements HistoryNotifier {
  _History(HistoryRecord record) : super(HistoryState(records: [record]));
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Routes extends NavigatorObserver {
  late MaterialPageRoute<dynamic> last;
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    last = route as MaterialPageRoute<dynamic>;
  }
}

class _Fallback extends Fake implements AudioPlayerService {
  _Fallback(this.player);
  final _Player player;
  @override
  Future<void> updateQueue(List<AudioTrack> tracks, {int startIndex = 0}) =>
      player.playTracks(tracks, startIndex: startIndex);
  @override
  Future<void> seek(Duration position) => player.seek(position);
  @override
  Future<void> play() async {}
}

class _Backend extends Fake implements AudioPlayer {
  @override
  Stream<PlaybackEvent> get playbackEventStream => const Stream.empty();
  @override
  Stream<PlayerState> get playerStateStream => const Stream.empty();
  @override
  Stream<Duration> get positionStream => const Stream.empty();
  @override
  Duration position = Duration.zero;
  @override
  Future<void> seek(Duration? value, {int? index}) async => position = value!;
  @override
  Future<void> dispose() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final registry = UnifiedSourceRegistry.instance;
  late Directory temp;
  late _Api api;
  late _Player player;
  late _Routes routes;
  late Map<UnifiedSourceKind, _Adapter> adapters;

  setUpAll(() async {
    temp = await Directory.systemTemp.createTemp('history-resume-');
    Hive.init(temp.path);
    SharedPreferences.setMockInitialValues({});
    await StorageService.init();
  });
  tearDownAll(() async {
    registry.clear();
    await Hive.close();
    await temp.delete(recursive: true);
  });
  setUp(() {
    registry.clear();
    SharedPreferences.setMockInitialValues({});
    api = _Api();
    player = _Player();
    routes = _Routes();
    adapters = {for (final kind in _urls.keys) kind: _Adapter(kind)};
  });

  Future<void> showCard(
    WidgetTester tester,
    Work work,
    AudioTrack track, {
    bool shelf = false,
    _Disk? disk,
  }) async {
    final record = HistoryRecord(
      work: work,
      lastPlayedTime: DateTime(2026),
      lastTrack: track,
      lastPositionMs: 42000,
    );
    final restored = await tester.runAsync(
      () => HistoryNotifier.hydrateUnifiedHistoryRecord(HistoryRecord.fromMap(record.toMap())),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authProvider.overrideWith((ref) => _Auth()),
          if (disk != null) unifiedDownloadsProvider.overrideWithValue(disk),
          currentTrackProvider.overrideWith((ref) => const Stream.empty()),
          positionProvider.overrideWith((ref) => const Stream.empty()),
          durationProvider.overrideWith((ref) => const Stream.empty()),
          currentTimedSubtitleProvider.overrideWithValue(null),
          historyProvider.overrideWith((ref) => _History(restored!)),
          kikoeruApiServiceProvider.overrideWithValue(api),
          audioPlayerControllerProvider.overrideWith((ref) => player),
          audioPlayerServiceProvider.overrideWithValue(_Fallback(player)),
          unifiedSourceServiceProvider.overrideWithValue(
            _Sources(adapters: adapters.values.toList(), registry: registry),
          ),
        ],
        child: MaterialApp(
          localizationsDelegates: S.localizationsDelegates,
          supportedLocales: S.supportedLocales,
          navigatorObservers: [routes],
          home: Scaffold(
            body: shelf ? const ContinueListeningSection() : HistoryWorkCard(record: restored!),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<Widget> openDetail(WidgetTester tester) async {
    await tester.tap(find.text(_work.title));
    return routes.last.builder(tester.element(find.byType(HistoryWorkCard)));
  }

  Future<void> resume(WidgetTester tester) async {
    await tester.tap(find.byIcon(Icons.play_arrow));
    await tester.pump();
  }

  for (final shelf in [false, true]) {
    testWidgets('${shelf ? "Shelf" : "History"} only resumes metadata after matching audio arrives', (tester) async {
      final disk = _Disk();
      addTearDown(disk.updates.close);
      final track = _saved.copyWith(url: '', workId: _work.id, hash: 'japanese_asmr:123456:rain');
      await showCard(tester, _work, track, shelf: shelf, disk: disk);
      await tester.pumpAndSettle();
      expect(find.text('Not downloaded'), findsOneWidget);
      expect(find.byIcon(Icons.play_arrow), findsNothing);
      final task = disk.tasks.first.copyWith(hash: track.hash);
      disk.tasks = [task];
      disk.updates.add(disk.tasks);
      await tester.pumpAndSettle();
      expect(find.text('Not downloaded'), findsNothing);
      await resume(tester);
      expect(player.selected?.url, 'file:///device/rain.mp3');
      expect(player.relative, const Duration(seconds: 42));
      expect(api.requests, isEmpty);
      expect(adapters[_japanese]!.calls, 0);
    });

    testWidgets(
      '${shelf ? "Continue Listening" : "History"} rechecks EroVoice files without a streaming fallback',
      (tester) async {
        final disk = _Disk();
        const kind = UnifiedSourceKind.eroVoice;
        await showCard(
          tester,
          _work.copyWith(sourceUrl: _urls[kind]),
          _legacy.copyWith(
            hash: 'ero_voice:local',
            workId: _work.id,
            sourceKey: kind.id,
            sourceWorkId: 'RJ123456',
            sourceTrackId: 'ero_voice:local',
            url: 'https://old.invalid/stale.mp3',
          ),
          shelf: shelf,
          disk: disk,
        );
        await tester.pumpAndSettle();
        await resume(tester);
        expect(player.selected?.url, 'file:///device/rain.mp3');
        expect(player.relative, const Duration(seconds: 42));
        expect(api.requests, isEmpty);
        expect(adapters[kind]!.calls, 0);
        disk.tasks.clear();
        disk.updates.add([]);
        await tester.pumpAndSettle();
        expect(find.byIcon(Icons.play_arrow), findsNothing);
      },
    );

    testWidgets(
      '${shelf ? "Continue Listening" : "History"} opens the saved local Mark on its recorded mirror',
      (tester) async {
        final marks = LocalWorkMarkService.instance;
        await marks.setStatus(
          [],
          _work.copyWith(sourceUrl: _urls[UnifiedSourceKind.hentaiAsmr]),
          LocalMarkStatus.replay,
        );
        registry.clear();
        await showCard(tester, _work.copyWith(sourceUrl: _urls[_japanese]), _saved, shelf: shelf);
        await tester.tap(find.text(_work.title));
        await tester.pumpAndSettle();
        expect(find.byType(UnifiedWorkDetailScreen), findsOneWidget);
        expect(
          find.descendant(of: find.byType(UnifiedWorkLibraryActions), matching: find.byIcon(Icons.replay)),
          findsOneWidget,
        );
        expect(api.requests, isEmpty);
        expect(adapters[_one]!.calls, 0);
        await marks.save([]);
      },
    );
  }

  for (final kind in _urls.keys.where((kind) => kind != _one)) {
    testWidgets('positive RJ detail uses ${kind.label} URL without a Kikoeru mirror', (
      tester,
    ) async {
      await showCard(tester, _work.copyWith(sourceUrl: _urls[kind]), _legacy);
      final detail = await openDetail(tester);
      expect(detail, isA<UnifiedWorkDetailScreen>());
      expect((detail as UnifiedWorkDetailScreen).historySource, kind);
    });
  }

  for (final kind in [_japanese, UnifiedSourceKind.asmr18, UnifiedSourceKind.asmrHentaiNet]) {
    testWidgets('positive RJ resumes ${kind.label} from restored mirrors despite preference', (
      tester,
    ) async {
      await tester.runAsync(() async {
        await UnifiedSourcePreferences.savePreferredSource(_one);
        await UnifiedSourcePreferences.saveBundle(_bundle([_one, kind]));
      });
      await showCard(
        tester,
        _work.copyWith(sourceUrl: _urls[_one]),
        _saved.copyWith(sourceKey: kind.id),
      );
      await resume(tester);
      expect(api.requests, isEmpty);
      expect(adapters[_one]!.calls, 0);
      expect(adapters[kind]!.calls, 1);
      expect(player.selected?.sourceKey, kind.id);
      expect(player.selected?.sourceTrackId, 'chapter-2');
      expect(player.selected?.url, 'https://new.example/media.m4a');
    });
  }

  for (final key in [null, 'asmr_one']) {
    testWidgets('positive Kikoeru or ambiguous legacy record ($key) keeps its route', (
      tester,
    ) async {
      registry.register(_bundle([_one, _japanese]));
      await showCard(tester, _work, _legacy.copyWith(sourceKey: key));
      await resume(tester);
      expect(api.requests, [_work.id]);
      expect(await openDetail(tester), isA<WorkDetailScreen>());
    });
  }

  testWidgets('sole persisted external mirror recovers a legacy record without a URL', (
    tester,
  ) async {
    await tester.runAsync(() => UnifiedSourcePreferences.saveBundle(_bundle([_japanese])));
    await showCard(tester, _work, _legacy.copyWith(startOffset: const Duration(seconds: 258)));
    await resume(tester);
    expect(api.requests, isEmpty);
    expect(player.selected?.sourceTrackId, 'chapter-2');
  });

  testWidgets('saved source path restores the local identity after cache eviction', (tester) async {
    await showCard(
      tester,
      _work.copyWith(sourceUrl: _urls[_one]),
      _saved.copyWith(sourcePath: _urls[_japanese], sourceWorkId: 'RJ0123456'),
    );
    await resume(tester);
    expect(api.requests, isEmpty);
    expect(player.selected?.sourceWorkId, 'RJ0123456');
    expect(player.selected?.url, 'https://new.example/media.m4a');
    expect(player.selected?.sourceTrackId, 'chapter-2');
  });

  testWidgets('a source key alone cannot manufacture a Kikoeru mirror', (tester) async {
    await showCard(tester, _work, _saved);
    await resume(tester);
    expect(api.requests, isEmpty);
    expect(registry.bundleFor(_work.id), isNull);
    expect(player.selected, _saved);
  });

  final negative = _work.copyWith(id: -77, sourceUrl: _urls[_japanese]);
  testWidgets('History restores the offline chapter and relative seek without a network resolution', (tester) async {
    final disk = _Disk();
    addTearDown(disk.updates.close);
    disk.tasks = [
      DownloadTask(
        id: 'cue', workId: negative.id, workTitle: 'Work', fileName: 'rain.mp3',
        downloadUrl: '', hash: 'japanese_asmr:-77:key', createdAt: DateTime(2026),
        status: DownloadStatus.completed,
        chapters: const {
          'source': 'japanese_asmr', 'work': 'RJ123456', 'media': 'shared',
          'rows': [
            {'id': 'chapter-1', 'title': 'Rain', 'start': 0, 'end': 258000},
            {'id': 'chapter-2', 'title': 'Wind', 'start': 258000, 'end': 683000},
          ],
        },
      ),
    ];
    await showCard(tester, negative, _saved, disk: disk);
    await resume(tester);
    expect(player.selected?.url, 'file:///device/rain.mp3');
    expect(player.selected?.title, 'Wind');
    expect(player.relative, const Duration(seconds: 42));
    expect(adapters[_japanese]!.calls, 0);
  });
  for (final chapter in [2, 3, 4]) {
    testWidgets('negative ID resumes chapter $chapter despite shared hash and titles', (
      tester,
    ) async {
      final track = _legacy.copyWith(
        sourceKey: _japanese.id,
        sourceWorkId: 'RJ123456',
        sourceTrackId: 'chapter-$chapter',
      );
      await showCard(tester, negative, track);
      await resume(tester);
      expect(player.selected?.sourceTrackId, 'chapter-$chapter');
      expect(player.selected?.url, 'https://new.example/media.m4a');
      expect(player.relative, const Duration(seconds: 42));
      if (chapter == 2) {
        final backend = _Backend();
        final service = AudioPlayerService.forTesting(backend, queue: [player.selected!]);
        await service.seek(player.relative!);
        expect(backend.position, const Duration(minutes: 5));
        expect(service.position, const Duration(seconds: 42));
        await service.dispose();
      }
    });
  }

  testWidgets('a matching chapter ID from another source work cannot take over', (tester) async {
    final other = _saved.copyWith(sourceWorkId: 'different-work');
    await showCard(tester, negative, other);
    await resume(tester);
    expect(player.selected, other);
  });

  testWidgets('a missing original mirror cannot inherit another mirror chapter', (tester) async {
    registry.register(_bundle([UnifiedSourceKind.asmr18, _one]));
    await showCard(tester, _work, _saved);
    await resume(tester);
    expect(api.requests, isEmpty);
    expect(adapters[_one]!.calls, 0);
    expect(adapters[UnifiedSourceKind.asmr18]!.calls, 0);
    expect(player.selected, _saved);
  });

  test('missing origin does not load Kikoeru until a deliberate mirror change', () async {
    await UnifiedSourcePreferences.saveBundle(_bundle([_one]));
    final service = UnifiedSourceService(adapters: adapters.values.toList(), registry: registry);
    final detail = await service.resolveDetail(
      _work,
      preferredSource: _japanese,
      allowFallback: false,
    );
    expect(detail, _work);
    expect(adapters[_one]!.detailCalls, 0);
    await expectLater(
      service.resolveTracks(_work, preferredSource: _japanese, allowFallback: false),
      throwsA(isA<SourcePlaybackUnavailableException>()),
    );
    expect(adapters[_one]!.calls, 0);
    final switched = await service.resolveTracks(_work, preferredSource: _one);
    expect(switched.source.source, _one);
  });

  testWidgets('History fallback drops stale credentials and private page queries', (tester) async {
    registry.register(_bundle([_japanese]));
    adapters[_japanese]!.files = [];
    final saved = _saved.copyWith(
      url: 'https://v.weeab0o.xyz/RJ123456.m3u8',
      playbackHeaders: const {
        'Cookie': 'old-cookie',
        'Authorization': 'old-account',
        'X-Account': 'old-id',
        'Referer': 'https://japaneseasmr.com/123/?session=private#old',
        'Origin': 'https://japaneseasmr.com',
      },
    );
    await showCard(tester, _work, saved);
    await resume(tester);
    expect(player.selected?.playbackHeaders, {
      'Referer': 'https://japaneseasmr.com/123/',
      'Origin': 'https://japaneseasmr.com',
    });
    expect(player.relative, const Duration(seconds: 42));
  });

  testWidgets('History fallback keeps provider headers off unrelated origins', (tester) async {
    registry.register(_bundle([_japanese]));
    adapters[_japanese]!.files = [];
    final saved = _saved.copyWith(
      url: 'https://v.weeab0o.xyz.invalid/RJ123456.m3u8',
      playbackHeaders: const {'Referer': 'https://japaneseasmr.com/123/'},
    );
    await showCard(tester, _work, saved);
    await resume(tester);
    expect(player.selected?.playbackHeaders, isEmpty);
  });

  testWidgets('unavailable original mirror keeps the saved local chapter', (tester) async {
    registry.register(_bundle([_one, _japanese]));
    adapters[_japanese]!.files = [];
    final local = _saved.copyWith(url: 'file:///download/track.m4a');
    await showCard(tester, _work, local);
    await resume(tester);
    expect(api.requests, isEmpty);
    expect(adapters[_one]!.calls, 0);
    expect(player.selected, local);
    expect(player.relative, const Duration(seconds: 42));
  });

  testWidgets('legacy shared hash with saved offset selects exactly one chapter', (tester) async {
    await showCard(
      tester,
      negative,
      _legacy.copyWith(sourceTrackId: _legacy.hash, startOffset: const Duration(seconds: 683)),
    );
    await resume(tester);
    expect(player.selected?.sourceTrackId, 'chapter-3');
  });

  testWidgets('ambiguous legacy hash and title preserve the saved track', (tester) async {
    await showCard(tester, negative, _legacy);
    await resume(tester);
    expect(player.selected, _legacy);
  });

  testWidgets('unique legacy hash takes precedence over duplicate titles', (tester) async {
    adapters[_japanese]!.files[2]['hash'] = 'unique';
    await showCard(tester, negative, _legacy.copyWith(id: 'old', hash: 'unique'));
    await resume(tester);
    expect(player.selected?.sourceTrackId, 'chapter-3');
  });
}
