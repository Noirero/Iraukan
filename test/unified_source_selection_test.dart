import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show SemanticsAction;
import 'dart:math';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:kikoeru_flutter/l10n/app_localizations.dart';
import 'package:kikoeru_flutter/src/models/audio_tap_playlist_mode.dart';
import 'package:kikoeru_flutter/src/models/audio_track.dart';
import 'package:kikoeru_flutter/src/models/download_task.dart';
import 'package:kikoeru_flutter/src/models/local_work_mark.dart';
import 'package:kikoeru_flutter/src/models/work.dart';
import 'package:kikoeru_flutter/src/providers/audio_provider.dart';
import 'package:kikoeru_flutter/src/providers/auth_provider.dart';
import 'package:kikoeru_flutter/src/providers/recommendation_provider.dart';
import 'package:kikoeru_flutter/src/sources/catalog_filter.dart';
import 'package:kikoeru_flutter/src/providers/subtitle_controller_provider.dart';
import 'package:kikoeru_flutter/src/providers/work_detail_display_provider.dart';
import 'package:kikoeru_flutter/src/providers/library_display_provider.dart';
import 'package:kikoeru_flutter/src/screens/settings_hub_screen.dart';
import 'package:kikoeru_flutter/src/screens/unified_work_detail_screen.dart';
import 'package:kikoeru_flutter/src/screens/user_scripts_screen.dart';
import 'package:kikoeru_flutter/src/services/audio_file_url_resolver.dart';
import 'package:kikoeru_flutter/src/services/audio_player_service.dart';
import 'package:kikoeru_flutter/src/services/download_service.dart';
import 'package:kikoeru_flutter/src/services/file_name_translation_service.dart';
import 'package:kikoeru_flutter/src/services/local_work_mark_service.dart';
import 'package:kikoeru_flutter/src/services/log_service.dart';
import 'package:kikoeru_flutter/src/services/source_subtitle_service.dart';
import 'package:kikoeru_flutter/src/services/storage_service.dart';
import 'package:kikoeru_flutter/src/services/subtitle_language_settings.dart';
import 'package:kikoeru_flutter/src/services/track_playback_progress_store.dart';
import 'package:kikoeru_flutter/src/services/user_scripts.dart';
import 'package:kikoeru_flutter/src/services/vpn_route.dart';
import 'package:kikoeru_flutter/src/services/vpn_controller.dart';
import 'package:kikoeru_flutter/src/sources/asmr18_source_adapter.dart';
import 'package:kikoeru_flutter/src/sources/asmr_hentai_net_source_adapter.dart';
import 'package:kikoeru_flutter/src/sources/ero_voice_source_adapter.dart';
import 'package:kikoeru_flutter/src/sources/hentai_asmr_source_adapter.dart';
import 'package:kikoeru_flutter/src/sources/japanese_asmr_source_adapter.dart';
import 'package:kikoeru_flutter/src/sources/source_adapter.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_models.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_preferences.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_provider.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_registry.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_service.dart';
import 'package:kikoeru_flutter/src/widgets/unified_resource_files.dart';
import 'package:kikoeru_flutter/src/widgets/unified_work_card.dart';
import 'package:kikoeru_flutter/src/widgets/extension_detail_header.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fixtures/detail_pages.dart';

const one = UnifiedSourceKind.asmrOne;
const second = UnifiedSourceKind.japaneseAsmr;
const work = Work(id: 123456, title: 'Work A', sourceId: 'RJ123456');
const other = Work(id: 654321, title: 'Work B', sourceId: 'RJ654321');
const host = 'https://api.invalid';

class _DetailHttp implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  Future<ResponseBody> Function()? reader;

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? body, Future<void>? cancelFuture) async {
    requests.add(options);
    if (options.uri.host != 'r.jina.ai') return ResponseBody.fromString('Denied', 403);
    if (reader != null) return reader!();
    return ResponseBody.fromString(readerDetail, 200, headers: {
      'content-type': ['text/plain; charset=utf-8'],
    });
  }

  @override
  void close({bool force = false}) {}
}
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
  Duration restoreDelay = Duration.zero;
  @override
  Future<UnifiedWorkBundle?> hydrateWork(
    Work w, {
    UnifiedSourceKind? origin,
  }) async {
    if (restoreDelay != Duration.zero) await Future<void>.delayed(restoreDelay);
    return registry.ensureFromWork(w, origin: origin);
  }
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

class _Playback extends StateNotifier<AudioPlayerState>
    implements AudioPlayerController {
  _Playback() : super(const AudioPlayerState());
  OpusFailure? failure;
  @override
  AudioTrack? currentTrack;
  Duration? position;
  AudioTapPlaylistMode? mode;
  @override
  Future<void> playTracks(
    List<AudioTrack> tracks, {
    int startIndex = 0,
    Work? work,
    AudioTapPlaylistMode? playlistMode,
  }) async {
    currentTrack = tracks[startIndex];
    mode = playlistMode;
    if (failure case final error?) throw error;
  }

  @override
  Future<void> seek(Duration position) async => this.position = position;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _CancelPicker extends FilePicker {
  int calls = 0;
  @override
  Future<FilePickerResult?> pickFiles({
    FileType type = FileType.any, List<String>? allowedExtensions, String? dialogTitle,
    String? initialDirectory, Function(FilePickerStatus)? onFileLoading,
    bool? allowCompression, bool? allowMultiple, bool? withData,
    int? compressionQuality, bool? withReadStream, bool? lockParentWindow,
    bool? readSequential,
  }) async {
    calls++;
    return null;
  }
}

class _Queue extends Fake implements DownloadService {
  @override
  ValueNotifier<ArchiveProgress>? archiveProgress(DownloadTask task) => null;
  final changes = StreamController<List<DownloadTask>>.broadcast();
  @override
  List<DownloadTask> tasks = [];
  final paths = <String, String>{};
  final queued = <String>[];
  Map<String, dynamic>? chapters;
  final urls = <String>[];
  final confirmed = <(int, String, String, int?)>[];
  MethodChannel? approved;
  @override
  Future<EnqueueResult> addBrowserDownload({
    required int workId, required String workTitle, required String name, required String url, int? size, String? page,
    MethodChannel? approvedTab,
  }) async {
    approved = approvedTab;
    confirmed.add((workId, name, url, size));
    return EnqueueResult.added;
  }
  final files = <String, (String, String)>{};
  final keys = <String, String>{};
  @override
  Stream<List<DownloadTask>> get tasksStream => changes.stream;
  @override
  bool acceptsPublicUrl(String url, {String? host}) =>
      DownloadService.instance.acceptsPublicUrl(url, host: host);
  @override
  Future<String?> getDownloadedFilePath(int workId, String? hash) async =>
      paths[hash];
  @override
  Future<EnqueueResult> addTask({
    Map<String, dynamic>? chapters,
    required int workId,
    required String workTitle,
    required String fileName,
    required String downloadUrl,
    required String? hash,
    String? sourceHost,
    int? totalBytes,
    Map<String, dynamic>? workMetadata,
    String? coverUrl,
    String? relativePath,
  }) async {
    queued.add('$workId:$fileName');
    this.chapters = chapters;
    urls.add(downloadUrl);
    keys[fileName] = hash!;
    files[hash] = (fileName, downloadUrl);
    return EnqueueResult.added;
  }

  void emit(DownloadStatus status) {
    tasks = [
      for (final hash in paths.keys)
        DownloadTask(
          id: hash,
          chapters: chapters,
          workId: work.id,
          workTitle: 'Work',
          fileName: files[hash]?.$1 ?? hash,
          downloadUrl: files[hash]?.$2 ?? 'https://media.invalid/$hash',
          hash: hash,
          createdAt: DateTime(2026),
          totalBytes: 200,
          downloadedBytes: 50,
          status: status,
        ),
    ];
    changes.add(tasks);
  }
}

class _Related extends RecommendationNotifier {
  _Related(super.ref, super.workId) {
    state = const RecommendationState(recommendations: [other]);
  }
}

class _PreviewRoutes extends NavigatorObserver {
  Completer<void>? nextDialog;
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is DialogRoute) nextDialog?.complete();
  }
}

Map<String, dynamic> direct(String name, {String type = 'audio'}) => {
  'type': type,
  'title': name,
  'hash': name,
  'mediaStreamUrl': 'https://media.invalid/$name',
};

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
              detailUrl: switch (k) {
                UnifiedSourceKind.hentaiAsmr => 'https://hentaiasmr.moe/rj${w.id}.html',
                UnifiedSourceKind.asmr18 => 'https://asmr18.fans/boys/rj${w.id}/',
                _ => 'https://example.invalid/${w.id}',
              },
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
  setUp(() async {
    await LocalWorkMarkService.instance.save([]);
    SharedPreferences.setMockInitialValues({});
    await StorageService.init();
    registry.clear();
    register(work, [one, second]);
    register(other, [one]);
    a = Adapter(one);
    b = Adapter(second);
    service = UnifiedSourceService(adapters: [a, b], registry: registry);
  });

  Future<void> show(
    WidgetTester t,
    Work w, {
    Backend? backend,
    UnifiedSourceAdapter? adapter,
    UnifiedSourceAdapter? mirror,
    SourceSubtitleService? subtitles,
    _Playback? playback,
    _Queue? queue,
    FileNameTranslator? translator,
    bool related = false,
    bool narrow = false,
    bool english = false,
    AudioTrack? active,
    Duration? elapsed,
    UnifiedSourceKind? history,
    void Function()? onApi,
    NavigatorObserver? routes,
    Widget? home,
    Duration restoreDelay = Duration.zero,
  }) async {
    t.view.physicalSize = narrow
        ? const Size(320, 4500)
        : const Size(850, 3300);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(
      ProviderScope(
        key: UniqueKey(),
        overrides: [
          authProvider.overrideWith((ref) => Auth()),
          if (onApi != null)
            kikoeruApiServiceProvider.overrideWith((ref) {
              onApi();
              throw StateError('Unexpected provider call');
            }),
          if (queue != null) unifiedDownloadsProvider.overrideWithValue(queue),
          if (related)
            recommendationProvider(
              w.id,
            ).overrideWith((ref) => _Related(ref, w.id)),
          if (translator != null)
            unifiedNameTranslatorProvider.overrideWithValue(translator),
          if (playback != null)
            audioPlayerControllerProvider.overrideWith((ref) => playback),
          if (backend != null)
            audioPlayerServiceProvider.overrideWithValue(backend),
          currentTrackProvider.overrideWith((ref) => active == null ? const Stream.empty() : Stream.value(active)),
          positionProvider.overrideWith((ref) => elapsed == null ? const Stream.empty() : Stream.value(elapsed)),
          durationProvider.overrideWith((ref) => const Stream.empty()),
          currentTimedSubtitleProvider.overrideWithValue(null),
          sourceSubtitleServiceProvider.overrideWithValue(
            subtitles ?? SourceSubtitleService(dio: netClient()),
          ),
          unifiedSourceServiceProvider.overrideWithValue(
            Sources(adapters: [adapter ?? a, mirror ?? b], registry: registry)..restoreDelay = restoreDelay,
          ),
        ],
        child: MaterialApp(
          locale: Locale(english ? 'en' : 'id'),
          navigatorObservers: [if (routes != null) routes],
          theme: narrow ? ThemeData.dark() : ThemeData.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(narrow ? 2 : 1)),
            child: child!,
          ),
          localizationsDelegates: S.localizationsDelegates,
          supportedLocales: S.supportedLocales,
          home: home ?? UnifiedWorkDetailScreen(work: w, historySource: history),
        ),
      ),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
  }

  Future<void> choose(WidgetTester t, String name) async {
    final picker = find.byKey(const ValueKey('detail-source-picker'));
    if (picker.evaluate().isNotEmpty) {
      await t.tap(picker);
      await t.pump();
      await t.pump(const Duration(milliseconds: 350));
      await t.tap(find.widgetWithText(ListTile, name));
    } else {
      await t.tap(find.widgetWithText(ChoiceChip, name));
    }
    await t.pump();
    await t.pump(const Duration(milliseconds: 350));
    await t.pump();
  }

  void only(UnifiedSourceKind kind) {
    registry.clear();
    register(work, [kind]);
    a = Adapter(kind);
  }

  void detailSources(List<UnifiedSourceRef> sources) {
    registry.clear();
    registry.register(UnifiedWorkBundle(work: work, canonicalKey: 'id:RJ123456', sources: sources));
  }

  Future<_DetailHttp> deniedDetail(WidgetTester t, {bool english = false, _Playback? player}) async {
    const target = Work(id: 1790699, title: 'Fixture', sourceId: 'RJ01790699');
    registry.clear();
    registry.register(const UnifiedWorkBundle(
      work: target,
      canonicalKey: 'id:RJ1790699',
      sources: [
        readerRef,
        UnifiedSourceRef(source: second, localId: 'fixture', canonicalId: 'RJ01790699',
          detailUrl: 'https://example.invalid/fixture'),
      ],
    ));
    final http = _DetailHttp();
    await show(t, target, adapter: HentaiAsmrSourceAdapter(dio: Dio()..httpClientAdapter = http),
        english: english, playback: player);
    expect(find.text('track JapaneseASMR'), findsOneWidget);
    expect(http.requests.any((r) => r.uri.host == 'r.jina.ai'), isFalse);
    http.requests.clear();
    await choose(t, readerRef.source.label);
    await t.pumpAndSettle();
    expect(find.textContaining(english ? 'denied direct access (HTTP 403)' :
        'HentaiASMR menolak akses langsung (HTTP 403)'), findsOneWidget);
    expect(find.text('track JapaneseASMR'), findsNothing);
    expect(http.requests.single.uri.origin, HentaiAsmrSourceAdapter.baseUrl);
    expect(http.requests.single.followRedirects, isFalse);
    expect(find.text(english ? 'Retry' : 'Coba lagi'), findsOneWidget);
    return http;
  }

  const tryReader = 'Coba pembaca publik (Jina)';
  testWidgets('catalog tap paints the extension header before hydration and files', (t) async {
    const thumb = 'https://media.invalid/thumb.jpg';
    const full = 'https://media.invalid/full.jpg';
    const page = 'https://japaneseasmr.com/123456/';
    const item = Work(id: 123456, title: 'Rain', sourceId: 'RJ123456', sourceUrl: page,
      images: [thumb], name: 'Studio', vas: [Va(id: 'v', name: 'Voice')],
      tags: [Tag(id: 7, name: 'Summer')], rateAverage: 4.5);
    registry.clear();
    registry.registerAll([const UnifiedWorkBundle(work: item, canonicalKey: 'id:RJ123456', sources: [
      UnifiedSourceRef(source: second, localId: '123456', detailUrl: page,
          coverUrl: thumb, title: 'Rain', circle: 'Studio'),
    ])]);
    for (final url in [thumb, full]) {
      final image = await t.runAsync(() => createTestImage(width: url == thumb ? 16 : 64));
      imageCache.putIfAbsent(CachedNetworkImageProvider(url),
          () => OneFrameImageStreamCompleter(Future.value(ImageInfo(image: image!))));
    }
    b.detail = () => Future.delayed(const Duration(milliseconds: 608),
        () => item.copyWith(images: [full], description: 'Full description'));
    b.tracks = () => Future.delayed(const Duration(milliseconds: 1200), () => audio('Rain track'));
    await show(t, item, restoreDelay: const Duration(milliseconds: 96),
        home: const Scaffold(body: UnifiedWorkCard(work: item, crossAxisCount: 1, isListLayout: true)));
    await t.pumpAndSettle();
    await t.tap(find.text('Rain'));
    final start = t.binding.clock.now();
    final screen = find.byType(UnifiedWorkDetailScreen);
    final header = find.byType(ExtensionDetailHeader);
    final times = <String, int>{};
    final sizes = <Size>{};
    for (var i = 0; i < 100; i++) {
      await t.pump(const Duration(milliseconds: 16));
      final ms = t.binding.clock.now().difference(start).inMilliseconds;
      void record(String key, Finder finder) {
        if (find.descendant(of: screen, matching: finder).evaluate().isNotEmpty) {
          times.putIfAbsent(key, () => ms);
        }
      }
      record('title', find.text('Rain'));
      record('header', header);
      record('credits', find.textContaining('Voice'));
      for (final node in find.descendant(of: header, matching: find.byType(RawImage)).evaluate()) {
        final width = (node.widget as RawImage).image?.width;
        if (width == null) continue;
        times.putIfAbsent('image$width', () => ms);
        sizes.add(node.size!);
      }
      record('files', find.text('Rain track'));
      if (times.containsKey('files')) break;
    }
    debugPrint('Catalog tap (simulated ms): $times');
    expect(times.keys, containsAll(['title', 'header', 'credits', 'image16', 'image64', 'files']));
    expect(times['title'], lessThan(96));
    for (final key in ['header', 'credits', 'image16']) {
      expect(times[key], times['title']);
    }
    expect(times['image64'], lessThan(times['files']!));
    expect(sizes, hasLength(1));
  });

  testWidgets('catalog metadata stays visible in every style while sections load independently', (t) async {
    const item = Work(id: 123456, title: 'Garden', sourceId: 'RJ123456',
      sourceUrl: 'https://erovoice.us/garden', name: 'Studio', rateAverage: 4.5,
      vas: [Va(id: 'v', name: 'Voice')], tags: [Tag(id: 1, name: 'Summer')]);
    registry.clear();
    registry.registerAll([const UnifiedWorkBundle(work: item, canonicalKey: 'id:RJ123456', sources: [
      UnifiedSourceRef(source: UnifiedSourceKind.eroVoice, localId: 'garden',
          detailUrl: 'https://erovoice.us/garden'),
    ])]);
    final adapter = Adapter(UnifiedSourceKind.eroVoice);
    final detail = Completer<Work>();
    final files = Completer<List<dynamic>>();
    adapter.detail = () => detail.future;
    adapter.tracks = () => files.future;
    await show(t, item, adapter: adapter, narrow: true, english: true);
    final header = find.byType(ExtensionDetailHeader);
    final container = ProviderScope.containerOf(t.element(header), listen: false);
    for (final style in DetailStyle.values) {
      container.read(detailStyleProvider.notifier).select(style);
      await t.pump();
      expect(t.widget<ExtensionDetailHeader>(header).style, style);
      expect(find.text('Garden'), findsOneWidget);
      expect(find.text('Circle: Studio  |  Voice Actors: Voice'), findsOneWidget);
      expect(find.bySemanticsLabel('Rating 4.5'), findsOneWidget);
      expect(find.text('Summer'), findsOneWidget);
      expect(find.bySemanticsLabel('Loading description and details…'), findsOneWidget);
      expect(find.bySemanticsLabel('Loading files…'), findsOneWidget);
      expect(find.text('Listen'), findsNothing);
      expect(t.takeException(), isNull);
    }
    detail.complete(item.copyWith(description: 'Full notes'));
    await t.pump();
    await t.pump();
    expect(find.text('Full notes'), findsOneWidget);
    expect(find.bySemanticsLabel('Loading description and details…'), findsNothing);
    expect(find.text('Loading files…'), findsOneWidget);
    files.completeError(StateError('private'));
    await t.pumpAndSettle();
    final box = find.ancestor(of: find.text('Resource Files · Download only'), matching: find.byType(DetailBox));
    final retry = find.descendant(of: box, matching: find.text('Retry'));
    expect(retry, findsOneWidget);
    expect(find.text('Full notes'), findsOneWidget);
    adapter.detail = () async => throw StateError('Unexpected second detail request');
    adapter.tracks = () async => [direct('garden.mp3')];
    await t.tap(retry);
    await t.pumpAndSettle();
    expect(find.text('garden.mp3'), findsOneWidget);
    expect(find.text('Full notes'), findsOneWidget);
    expect(find.text('Listen'), findsNothing);
    expect(find.text('Retry'), findsNothing);
  });

  testWidgets('reopen shows cached metadata only; detail retry leaves fresh audio intact', (t) async {
    only(second);
    a.detail = () async => work.copyWith(description: 'Session notes');
    a.tracks = () async => audio('Old track');
    await show(t, work);
    expect(find.text('Session notes'), findsOneWidget);
    final detail = Completer<Work>();
    final tracks = Completer<List<dynamic>>();
    a.detail = () => detail.future;
    a.tracks = () => tracks.future;
    await show(t, work);
    expect(find.text('Session notes'), findsOneWidget);
    expect(find.text('Memuat deskripsi dan detail…'), findsNothing);
    expect(find.text('Old track'), findsNothing);
    expect(find.text('Memuat file…'), findsOneWidget);
    tracks.complete(audio('Fresh track'));
    detail.completeError(StateError('private'));
    await t.pumpAndSettle();
    expect(find.text('Fresh track'), findsOneWidget);
    expect(find.text('Session notes'), findsOneWidget);
    final box = find.ancestor(of: find.text('Session notes'), matching: find.byType(DetailBox));
    a.detail = () async => work.copyWith(description: 'Updated notes');
    await t.tap(find.descendant(of: box, matching: find.text('Coba lagi')));
    await t.pumpAndSettle();
    expect(find.text('Updated notes'), findsOneWidget);
    expect(find.text('Session notes'), findsNothing);
    expect(find.text('Fresh track'), findsOneWidget);
    expect(a.calls, 2);
    final original = registry.bundleFor(work.id)!.sources.single;
    expect(registry.cachedDetail(work.id, original.copyWith(detailUrl: '$host/new')), isNull);
    expect(registry.cachedDetail(work.id, original)?.description, 'Updated notes');
    registry.clear();
    expect(registry.cachedDetail(work.id, original), isNull);
  });

  testWidgets('extension deadline: stalled files stop, retry and ignore late audio', (t) async {
    const item = Work(id: 1768247, title: 'Fixture', sourceId: 'RJ01768247');
    registry.register(const UnifiedWorkBundle(work: item, canonicalKey: 'id:RJ1768247', sources: [
      UnifiedSourceRef(source: second, localId: '1768247', detailUrl: 'https://example.invalid/1768247'),
    ]));
    final stalled = Completer<List<dynamic>>();
    var details = 0;
    b.detail = () async {
      details++;
      return item.copyWith(description: 'Readable notes');
    };
    b.tracks = () => stalled.future;
    await show(t, item, narrow: true);
    await t.pump(const Duration(seconds: 29));
    expect(find.text('Readable notes'), findsOneWidget);
    expect(find.text('Memuat deskripsi dan detail…'), findsNothing);
    expect(find.text('Memuat file…'), findsOneWidget);
    await t.pump(const Duration(seconds: 1));
    await t.pump();
    expect(find.bySemanticsLabel('Memuat file…'), findsNothing);
    final box = find.ancestor(of: find.text('Waktu memuat file habis.'), matching: find.byType(DetailBox));
    final retry = find.descendant(of: box, matching: find.text('Coba lagi'));
    expect(retry, findsOneWidget);
    expect(find.text('Dengarkan'), findsNothing);
    b.tracks = () async => audio('Recovered');
    await t.ensureVisible(retry);
    await t.tap(retry);
    await t.pumpAndSettle();
    stalled.complete(audio('Obsolete'));
    await t.pump(const Duration(minutes: 3));
    expect(find.text('Obsolete'), findsNothing);
    expect(find.text('Recovered'), findsOneWidget);
    expect(find.text('Readable notes'), findsOneWidget);
    expect(find.text('Coba lagi'), findsNothing);
    expect((details, b.calls), (1, 2));
  });

  testWidgets('extension deadline: shared Info retry starts a fresh request', (t) async {
    detailSources([netRef]);
    final dio = netClient();
    final stalled = Completer<void>();
    var requests = 0;
    dio.interceptors.insert(0, InterceptorsWrapper(onRequest: (r, h) async {
      if (++requests == 1) await stalled.future;
      h.next(r);
    }));
    await show(t, work, adapter: AsmrHentaiNetSourceAdapter(dio: dio), english: true);
    await t.pump(const Duration(minutes: 3));
    await t.pump();
    expect(requests, 1);
    expect(find.text('Loading files…'), findsNothing);
    expect(find.text('Loading description and details…'), findsNothing);
    expect(find.text('Could not refresh details.'), findsOneWidget);
    final box = find.ancestor(of: find.text('Loading files timed out.'), matching: find.byType(DetailBox));
    await t.tap(find.descendant(of: box, matching: find.text('Retry')));
    await t.pumpAndSettle();
    expect(requests, 2);
    expect(find.text('Listen'), findsOneWidget);
    expect(find.text('Retry'), findsNothing);
    stalled.complete();
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });

  testWidgets('extension deadline: restore failure can retry without reviving the first load', (t) async {
    only(second);
    await show(t, work, restoreDelay: const Duration(seconds: 9));
    await t.pump(const Duration(seconds: 5));
    await t.pump();
    expect(find.text('Sumber belum dapat dimuat.'), findsOneWidget);
    expect(find.text('Memuat file…'), findsNothing);
    expect(find.text('Memuat deskripsi dan detail…'), findsNothing);
    final container = ProviderScope.containerOf(t.element(find.byType(ExtensionDetailHeader)), listen: false);
    (container.read(unifiedSourceServiceProvider) as Sources).restoreDelay = const Duration(seconds: 1);
    await t.tap(find.text('Coba lagi'));
    await t.pump();
    expect(find.text('Memuat file…'), findsOneWidget);
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    expect(a.calls, 1);
    expect(find.text('track JapaneseASMR'), findsOneWidget);
  });

  testWidgets('extension deadline: an expired automatic attempt cannot start another mirror', (t) async {
    registry.clear();
    register(work, [second, UnifiedSourceKind.asmr18]);
    final mirror = Adapter(UnifiedSourceKind.asmr18);
    final stalled = Completer<List<dynamic>>();
    b.tracks = () => stalled.future;
    await show(t, work, adapter: b, mirror: mirror);
    await t.pump(const Duration(seconds: 31));
    stalled.completeError(const SocketException('late'));
    await t.pumpAndSettle();
    expect(mirror.calls, 0);
    expect(find.text('Waktu memuat file habis.'), findsOneWidget);
    b.tracks = () async => throw const SocketException('offline');
    await t.tap(find.text('Coba lagi'));
    await t.pumpAndSettle();
    expect(mirror.calls, 1);
    expect(find.text('track ASMR+18'), findsOneWidget);
    expect(find.text('Waktu memuat file habis.'), findsNothing);
  });

  testWidgets('extension deadline: a combined page timeout is not an empty playlist or a denial', (t) async {
    only(UnifiedSourceKind.hentaiAsmr);
    final dio = Dio()..interceptors.add(InterceptorsWrapper(onRequest: (request, handler) {
      handler.reject(DioException.receiveTimeout(
        timeout: const Duration(seconds: 22), requestOptions: request, error: 'private',
      ));
    }));
    await show(t, work, adapter: HentaiAsmrSourceAdapter(dio: dio));
    await t.pumpAndSettle();
    expect(find.text('Waktu memuat file habis.'), findsOneWidget);
    expect(find.text('Coba lagi'), findsOneWidget);
    expect(find.text('Memuat deskripsi dan detail…'), findsNothing);
    expect(find.textContaining('private'), findsNothing);
    expect(find.text(tryReader), findsNothing);
  });

  testWidgets('extension deadline does not interrupt ASMR.one', (t) async {
    only(one);
    final files = Completer<List<dynamic>>();
    a.tracks = () => files.future;
    await show(t, work);
    await t.pump(const Duration(seconds: 31));
    files.complete(audio('Native audio'));
    await t.pumpAndSettle();
    expect(find.text('Native audio'), findsOneWidget);
    expect(find.text('Coba lagi'), findsNothing);
  });

  testWidgets('extension deadline: download-only timeout leaves a retry, never playback', (t) async {
    only(UnifiedSourceKind.eroVoice);
    final stalled = Completer<List<dynamic>>();
    a.tracks = () => stalled.future;
    await show(t, work);
    await t.pump(const Duration(seconds: 31));
    await t.pump();
    expect(find.text('Waktu memuat file habis.'), findsOneWidget);
    expect(find.text('Memuat file…'), findsNothing);
    a.tracks = () async => [direct('recovered.mp3')];
    await t.tap(find.text('Coba lagi'));
    await t.pumpAndSettle();
    stalled.complete([direct('obsolete.mp3')]);
    await t.pumpAndSettle();
    expect(find.text('recovered.mp3'), findsOneWidget);
    expect(find.text('obsolete.mp3'), findsNothing);
    expect(find.text('Dengarkan'), findsNothing);
  });

  testWidgets('replacing a pending work discards old metadata, file rows and cache writes', (t) async {
    only(second);
    register(other, [second]);
    final detail = Completer<Work>();
    final tracks = Completer<List<dynamic>>();
    a.detail = () => detail.future;
    a.tracks = () => tracks.future;
    final selected = ValueNotifier(work);
    addTearDown(selected.dispose);
    await show(t, work, home: ValueListenableBuilder(
      valueListenable: selected,
      builder: (_, item, _) => UnifiedWorkDetailScreen(work: item),
    ));
    a.detail = () async => other;
    a.tracks = () async => audio('Other audio');
    selected.value = other;
    await t.pump();
    expect(find.text('Work B'), findsOneWidget);
    detail.complete(work.copyWith(description: 'Late metadata'));
    tracks.complete(audio('Late file'));
    await t.pumpAndSettle();
    expect(find.text('Other audio'), findsOneWidget);
    expect(find.text('Late metadata'), findsNothing);
    expect(find.text('Late file'), findsNothing);
    expect(registry.cachedDetail(work.id, registry.bundleFor(work.id)!.sources.first), isNull);
  });

  testWidgets('a combined page without playable audio still supplies the detail', (t) async {
    only(UnifiedSourceKind.hentaiAsmr);
    final dio = Dio()..interceptors.add(InterceptorsWrapper(onRequest: (r, h) {
      h.resolve(Response<String>(requestOptions: r, statusCode: 200,
          data: '<title>RJ123456 Spring rain</title><h1>RJ123456 Spring rain</h1>'));
    }));
    await show(t, work, adapter: HentaiAsmrSourceAdapter(dio: dio));
    await t.pumpAndSettle();
    expect(find.text('Spring rain'), findsOneWidget);
    expect(find.text('Dengarkan'), findsNothing);
    expect(find.text('Coba lagi'), findsOneWidget);
    expect(registry.cachedDetail(work.id, registry.bundleFor(work.id)!.sources.first)?.children, isNull);
  });

  testWidgets('early source choice survives hydration and discards a late mirror', (t) async {
    registry.clear();
    register(work, [second, UnifiedSourceKind.eroVoice]);
    final detail = Completer<Work>();
    final tracks = Completer<List<dynamic>>();
    b.detail = () => detail.future;
    b.tracks = () => tracks.future;
    final downloads = Adapter(UnifiedSourceKind.eroVoice);
    downloads.tracks = () async => [direct('garden.mp3')];
    await show(t, work, adapter: downloads, restoreDelay: const Duration(milliseconds: 160));
    await choose(t, downloads.kind.label);
    expect(b.calls, 1);
    detail.complete(work.copyWith(description: 'Late mirror notes'));
    tracks.complete(audio('Late mirror file'));
    await t.pumpAndSettle();
    expect(find.text('garden.mp3'), findsOneWidget);
    expect(find.text('Late mirror notes'), findsNothing);
    expect(find.text('Late mirror file'), findsNothing);
    expect(registry.cachedDetail(work.id, registry.bundleFor(work.id)!.sources.first), isNull);
    expect(await UnifiedSourcePreferences.loadPreferredSource(), isNull);
  });

  testWidgets('detail styles preview without committing; Apply persists after restart', (t) async {
    t.view.physicalSize = const Size(360, 760);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(const ProviderScope(child: MaterialApp(
      locale: Locale('id'), supportedLocales: S.supportedLocales,
      localizationsDelegates: S.localizationsDelegates, home: SettingsHubScreen(),
    )));
    await t.pumpAndSettle();
    final setting = find.text('Gaya halaman detail');
    await t.scrollUntilVisible(setting, 220, scrollable: find.byType(Scrollable).first);
    await t.pumpAndSettle();
    final container = ProviderScope.containerOf(t.element(setting), listen: false);
    expect(container.read(detailStyleProvider), DetailStyle.classic);
    await t.tap(setting);
    await t.pumpAndSettle();
    for (final style in DetailStyle.values) {
      await t.tap(find.widgetWithText(ChoiceChip, style.id));
      await t.pumpAndSettle();
      expect(t.widget<ExtensionDetailHeader>(find.byType(ExtensionDetailHeader)).style, style);
      expect(container.read(detailStyleProvider), DetailStyle.classic);
      expect(t.takeException(), isNull);
    }
    await t.tap(find.text('Batal'));
    await t.pumpAndSettle();
    expect(container.read(detailStyleProvider), DetailStyle.classic);
    await t.tap(setting);
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(ChoiceChip, 'Gelombang'));
    await t.pumpAndSettle();
    await t.tap(find.text('Terapkan'));
    await t.pumpAndSettle();
    await t.pumpWidget(const SizedBox());
    final restored = ProviderContainer();
    addTearDown(restored.dispose);
    expect(restored.read(detailStyleProvider), DetailStyle.wave);
  });

  testWidgets('all five external styles keep real actions, accessible source choices and full art', (t) async {
    only(second);
    final player = _Playback();
    a.detail = () async => work.copyWith(
      title: 'Long title ' * 8, name: 'Circle', images: ['https://media.invalid/wide.jpg'],
    );
    await show(t, work, narrow: true, english: true, playback: player);
    await t.pumpAndSettle();
    final header = find.byType(ExtensionDetailHeader);
    final container = ProviderScope.containerOf(t.element(header), listen: false);
    for (final style in DetailStyle.values) {
      container.read(detailStyleProvider.notifier).select(style);
      await t.pumpAndSettle();
      expect(t.widget<ExtensionDetailHeader>(header).style, style);
      expect(find.byType(DetailBox), findsNWidgets(2));
      expect(find.textContaining('RJ123456'), findsOneWidget);
      expect(find.text('Save in Hiraukan'), findsNothing);
      final covers = t.widgetList<CachedNetworkImage>(find.byType(CachedNetworkImage));
      expect(covers.where((image) => image.fit == BoxFit.contain), hasLength(1));
      expect(covers.where((image) => image.fit == BoxFit.cover), hasLength(style == DetailStyle.wave ? 1 : 0));
      expect(find.bySemanticsLabel(RegExp('Choose source')), findsWidgets);
      for (final label in ['Listen', 'Favorite', 'Rate', 'Collections', 'track JapaneseASMR']) {
        expect(find.text(label), findsOneWidget);
      }
      expect(find.textContaining('Continue listening'), findsNothing);
      expect(find.byTooltip('Download files'), findsNothing);
      expect(find.text('Description'), findsNothing);
      expect(find.textContaining('Tags ('), findsNothing);
      expect(t.takeException(), isNull);
    }
    await t.tap(find.text('Listen'));
    await t.pumpAndSettle();
    expect(player.currentTrack?.title, 'track JapaneseASMR');
    await t.tap(find.byIcon(Icons.more_vert));
    await t.pumpAndSettle();
    expect(find.text('Detail page style'), findsOneWidget);
    expect(find.text('Library selector style'), findsOneWidget);
    expect(find.text('Local work layout'), findsOneWidget);
    await t.tap(find.text('Detail page style'));
    await t.pumpAndSettle();
    expect(find.text('Preview for all sources except ASMR.one.'), findsOneWidget);
    await t.ensureVisible(find.text('Cancel'));
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(container.read(detailStyleProvider), DetailStyle.card);
    await t.tap(find.byKey(const ValueKey('detail-source-picker')));
    await t.pumpAndSettle();
    expect(find.widgetWithText(ListTile, 'Automatic'), findsOneWidget);
    expect(find.widgetWithText(ListTile, 'JapaneseASMR'), findsOneWidget);
    expect(find.widgetWithText(ListTile, 'ASMR.one'), findsNothing);
    expect(find.widgetWithText(ListTile, 'EroVoice'), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('extension menu shares all three settings and boxed content survives style changes', (t) async {
    only(second);
    a.detail = () async => work.copyWith(
      title: '[RJ123456] RJ123456 Rain',
      name: 'Studio',
      description: 'Rain on a summer night. ' * 26,
      tags: [for (var n = 1; n <= 8; n++) Tag(id: n, name: 'Genre $n')],
    );
    await show(t, work);
    t.view.physicalSize = const Size(360, 2200);
    await t.pumpAndSettle();
    Future<void> menu(String title) async {
      await t.tap(find.byIcon(Icons.more_vert));
      await t.pumpAndSettle();
      expect(find.text('Tag karya lokal'), findsNothing);
      await t.tap(find.text(title));
      await t.pumpAndSettle();
    }
    for (final (title, option) in [
      ('Gaya pemilih Koleksi', 'Dua rak'),
      ('Mode tampilan karya lokal', 'Daftar'),
    ]) {
      await menu(title);
      await t.tap(find.text(option).last);
      await t.pumpAndSettle();
    }
    for (final style in DetailStyle.values) {
      await menu('Gaya halaman detail');
      await t.tap(find.widgetWithText(ChoiceChip, style.id));
      await t.pumpAndSettle();
      await t.tap(find.text('Terapkan'));
      await t.pumpAndSettle();
      expect(t.widget<ExtensionDetailHeader>(find.byType(ExtensionDetailHeader)).style, style);
      expect(find.text('Rain'), findsOneWidget);
      expect(find.textContaining('RJ123456'), findsOneWidget);
      expect(find.text('Simpan di Hiraukan'), findsNothing);
      expect(find.byType(DetailBox), findsNWidgets(4));
      expect(find.byKey(const ValueKey('detail-source-picker')), findsOneWidget);
      expect(t.getCenter(find.text('Favorit')).dy, closeTo(t.getCenter(find.text('Dengarkan')).dy, 1));
      final image = find.descendant(of: find.byType(ExtensionDetailHeader),
          matching: find.byIcon(Icons.graphic_eq));
      final source = find.byKey(const ValueKey('detail-source-picker'));
      final title = find.text('Rain');
      switch (style) {
        case DetailStyle.classic:
          expect(t.getCenter(image).dx, lessThan(t.getTopLeft(title).dx));
          expect(t.getTopLeft(source).dy, greaterThan(t.getCenter(image).dy));
        case DetailStyle.shelf:
          expect(t.getCenter(image).dx, lessThan(t.getTopLeft(source).dx));
        case DetailStyle.hero:
          expect(t.getCenter(source).dy, lessThan(t.getCenter(image).dy));
          expect(t.getCenter(image).dy, lessThan(t.getTopLeft(title).dy));
        case DetailStyle.wave:
          expect(image, findsNWidgets(2));
          final frame = t.getRect(find.byType(DetailBox).first);
          for (final art in [image.first, image.last]) {
            expect(frame.contains(t.getTopLeft(art)), isTrue);
            expect(frame.contains(t.getBottomRight(art)), isTrue);
          }
        case DetailStyle.card:
          expect(t.getTopLeft(find.text('1 trek')).dy, greaterThan(t.getBottomLeft(image).dy));
      }
      expect(find.text('Baca selengkapnya'), findsOneWidget);
      expect(find.text('Genre 8'), findsNothing);
      expect(t.takeException(), isNull);
    }
    await t.tap(find.text('Baca selengkapnya'));
    await t.pumpAndSettle();
    expect(find.text('Tampilkan lebih sedikit'), findsOneWidget);
    await t.tap(find.text('Tampilkan lebih sedikit'));
    await t.pumpAndSettle();
    await t.tap(find.text('Lihat semua'));
    await t.pumpAndSettle();
    expect(find.text('Genre 8'), findsOneWidget);
    Navigator.pop(t.element(find.text('Genre 8')));
    await t.pumpAndSettle();
    await t.tap(find.text('Perluas'));
    await t.pumpAndSettle();
    expect(find.text('Genre 8'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    final restored = ProviderContainer();
    addTearDown(restored.dispose);
    expect(restored.read(detailStyleProvider), DetailStyle.card);
    expect(restored.read(librarySelectorProvider), LibrarySelector.shelves);
    expect(restored.read(libraryLayoutProvider), LibraryLayout.list);
  });

  testWidgets('ASMR.one keeps its existing layout even with a saved external style', (t) async {
    await StorageService.setString('extension_detail_style', 'wave');
    await show(t, work);
    await t.pumpAndSettle();
    expect(find.byType(ExtensionDetailHeader), findsNothing);
    expect(find.byType(DetailBox), findsNothing);
    expect(find.byIcon(Icons.more_vert), findsNothing);
    expect(find.byKey(const ValueKey('detail-source-picker')), findsNothing);
    expect(find.widgetWithText(ChoiceChip, 'ASMR.one'), findsOneWidget);
    expect(find.text('track ASMR.one'), findsOneWidget);
    await choose(t, second.label);
    expect(t.widget<ExtensionDetailHeader>(find.byType(ExtensionDetailHeader)).style, DetailStyle.wave);
    await choose(t, one.label);
    expect(find.byType(ExtensionDetailHeader), findsNothing);
    expect(find.text('track ASMR.one'), findsOneWidget);
  });

  testWidgets('RJ01712946 Automatic offers Jina for a saved public link with catalog punctuation', (t) async {
    const target = Work(
      id: 1712946, title: 'Fixture', sourceId: 'RJ01712946', duration: 5086,
      sourceUrl: 'https://hentaiasmr.moe/rj01712946-%E3%80%90%E9%9B%A8%E3%80%91.html',
    );
    registry.ensureFromWork(target);
    final http = _DetailHttp();
    await show(t, target, adapter: HentaiAsmrSourceAdapter(dio: Dio()..httpClientAdapter = http));
    await t.pumpAndSettle();
    expect(find.text('Sumber: Otomatis · HentaiASMR'), findsOneWidget);
    expect(find.textContaining('HentaiASMR menolak akses langsung (HTTP 403).'), findsOneWidget);
    expect(find.text('Coba lagi'), findsOneWidget);
    expect(http.requests.single.uri.toString(), target.sourceUrl);
    expect(find.textContaining('pihak ketiga'), findsOneWidget);
    expect(find.text(tryReader), findsOneWidget);
    await t.tap(find.text('Coba lagi'));
    await t.pumpAndSettle();
    expect(http.requests.map((r) => r.uri.toString()), [target.sourceUrl, target.sourceUrl]);
    final page = readerWithoutPostId(count: 6)
        .replaceAll(readerRef.detailUrl, target.sourceUrl!).replaceAll('01790699', '01712946');
    http.reader = () async => ResponseBody.fromString(page, 200, headers: {
      'content-type': ['text/plain'],
    });
    await t.tap(find.text(tryReader));
    await t.pumpAndSettle();
    expect(http.requests, hasLength(3));
    expect(http.requests.last.uri.toString(), 'https://r.jina.ai/${target.sourceUrl}');
    expect(find.text('Putar semua (6)'), findsOneWidget);
    final files = t.widget<UnifiedResourceFiles>(find.byType(UnifiedResourceFiles)).files;
    expect(files.resolved.source.source, readerRef.source);
    expect(files.downloads, hasLength(6));
    expect(b.calls, 0);
  });

  testWidgets('Automatic retains the HentaiASMR offer if the next mirror fails', (t) async {
    const target = Work(id: 1790699, title: 'Fixture', sourceId: 'RJ01790699');
    registry.register(const UnifiedWorkBundle(
      work: target,
      canonicalKey: 'id:RJ1790699',
      sources: [
        readerRef,
        UnifiedSourceRef(source: second, localId: 'fixture', canonicalId: 'RJ01790699',
            detailUrl: 'https://example.invalid/fixture'),
      ],
    ));
    b.tracks = () async => throw StateError('private mirror error');
    final http = _DetailHttp();
    await show(t, target, adapter: HentaiAsmrSourceAdapter(dio: Dio()..httpClientAdapter = http));
    await t.pumpAndSettle();
    expect(find.text('Sumber: Otomatis · HentaiASMR'), findsOneWidget);
    expect(b.calls, 1);
    expect(http.requests.single.uri.toString(), readerRef.detailUrl);
    expect(find.textContaining('HTTP 403'), findsOneWidget);
    expect(find.textContaining('pihak ketiga'), findsOneWidget);
    await t.tap(find.text(tryReader));
    await t.pumpAndSettle();
    expect(find.text('Putar semua (8)'), findsOneWidget);
    expect(b.calls, 1);
    expect(await UnifiedSourcePreferences.loadPreferredSource(), isNull);
    expect(http.requests.map((r) => r.uri.host), ['hentaiasmr.moe', 'r.jina.ai']);
  });

  testWidgets('Unavailable reader explains recovery and retry uses the current catalog link', (t) async {
    const target = Work(id: 1790699, title: 'Fixture', sourceId: 'RJ01790699');
    void update(UnifiedSourceRef source) => registry.register(UnifiedWorkBundle(
      work: target, canonicalKey: 'id:RJ1790699', sources: [source],
    ));
    update(readerRef.copyWith(detailUrl: '${readerRef.detailUrl}?token=private-marker'));
    final http = _DetailHttp();
    await show(t, target, adapter: HentaiAsmrSourceAdapter(dio: Dio()..httpClientAdapter = http),
        english: true, narrow: true);
    await t.pumpAndSettle();
    expect(http.requests.single.uri.toString(), readerRef.detailUrl);
    expect(find.textContaining('HTTP 403'), findsOneWidget);
    expect(find.textContaining('private-marker'), findsNothing);
    expect(find.text('Try public reader (Jina)'), findsNothing);
    expect(find.textContaining('HentaiASMR catalog'), findsOneWidget);
    update(readerRef);
    await t.tap(find.text('Retry'));
    await t.pumpAndSettle();
    expect(http.requests.map((r) => r.uri.host), ['hentaiasmr.moe', 'hentaiasmr.moe']);
    expect(find.textContaining('third-party'), findsOneWidget);
    await t.tap(find.text('Try public reader (Jina)'));
    await t.pumpAndSettle();
    expect(find.text('Play All (8)'), findsOneWidget);
    expect(http.requests, hasLength(3));
    expect(t.takeException(), isNull);
  });

  testWidgets('Automatic does not attach a later mirror 403 to HentaiASMR', (t) async {
    register(work, [readerRef.source, second]);
    final options = RequestOptions(path: 'https://example.invalid/');
    b.tracks = () async => throw DioException.badResponse(
      statusCode: 403, requestOptions: options, response: Response(requestOptions: options, statusCode: 403),
    );
    final dio = Dio()..interceptors.add(InterceptorsWrapper(onRequest: (r, h) {
      h.resolve(Response<String>(requestOptions: r, statusCode: 200, data: '<title>RJ123456</title>'));
    }));
    await show(t, work, adapter: HentaiAsmrSourceAdapter(dio: dio));
    await t.pumpAndSettle();
    expect(b.calls, 1);
    expect(find.textContaining('HTTP 403'), findsNothing);
    expect(find.text(tryReader), findsNothing);
    expect(find.text('Coba lagi'), findsOneWidget);
  });

  testWidgets('An unverified HentaiASMR link never produces a stale offer', (t) async {
    const target = Work(id: 1790699, title: 'Fixture', sourceId: 'RJ01790699');
    void update(UnifiedSourceRef source) => registry.register(UnifiedWorkBundle(
      work: target, canonicalKey: 'id:RJ1790699', sources: [source],
    ));
    update(readerRef);
    final pending = Completer<void>();
    final http = _DetailHttp();
    final dio = Dio()..httpClientAdapter = http;
    dio.interceptors.add(InterceptorsWrapper(onRequest: (r, h) async {
      await pending.future;
      h.next(r);
    }));
    await show(t, target, adapter: HentaiAsmrSourceAdapter(dio: dio));
    update(readerRef.copyWith(detailUrl: 'https://hentaiasmr.moe/rj01790699-new.html'));
    pending.complete();
    await t.pumpAndSettle();
    expect(http.requests.single.uri.toString(), readerRef.detailUrl);
    expect(find.text(tryReader), findsNothing);
    expect(find.textContaining('katalog HentaiASMR'), findsOneWidget);
    update(readerRef.copyWith(detailUrl: ''));
    await t.tap(find.text('Coba lagi'));
    await t.pumpAndSettle();
    expect(find.textContaining('katalog HentaiASMR'), findsOneWidget);
    expect(find.text(tryReader), findsNothing);
    expect(http.requests, hasLength(1));
  });

  testWidgets('RJ01784743 Automatic keeps the ten-entry HentaiASMR reader pinned without postid', (t) async {
    const target = Work(id: 1784743, title: 'Fixture', sourceId: 'RJ01784743');
    final source = UnifiedSourceRef(
      source: readerRef.source,
      localId: 'RJ01784743',
      canonicalId: 'RJ01784743',
      detailUrl: readerRef.detailUrl.replaceFirst('01790699', '01784743'),
    );
    registry.clear();
    registry.register(UnifiedWorkBundle(work: target, canonicalKey: 'id:RJ1784743', sources: [source]));
    final http = _DetailHttp();
    await show(t, target, adapter: HentaiAsmrSourceAdapter(dio: Dio()..httpClientAdapter = http));
    await t.pumpAndSettle();
    expect(find.text('Sumber: Otomatis · HentaiASMR'), findsOneWidget);
    expect(find.textContaining('HTTP 403'), findsOneWidget);
    expect(find.textContaining('pihak ketiga'), findsOneWidget);
    expect(http.requests.single.uri.toString(), source.detailUrl);
    final data = readerWithoutPostId(count: 10).replaceAll('01790699', '01784743')
        .replaceFirst('</article>', '<input type="password"><button id="show-downloads-button"></button>'
            '${'<article data-post-id="654321"></article>' * 8}</article>')
        .padRight(70000);
    http.reader = () async => ResponseBody.fromString(data, 200, headers: {
      'content-type': ['text/plain'],
    });
    await t.tap(find.text(tryReader));
    await t.pumpAndSettle();
    expect(find.textContaining('Tahap:'), findsNothing);
    expect(find.text('Putar semua (10)'), findsOneWidget);
    expect(find.text('Sumber: Otomatis · HentaiASMR'), findsOneWidget);
    final files = t.widget<UnifiedResourceFiles>(find.byType(UnifiedResourceFiles)).files;
    expect(files.resolved.source, source);
    expect(files.resolved.usedFallback, isFalse);
    expect(files.downloads, hasLength(10));
    for (final (i, track) in files.resolved.tracks.indexed) {
      expect(track.sourceKey, source.source.id);
      expect(track.url == readerMedia(i + 1) && files.downloads[track.hash]?.url == track.url, isTrue);
    }
    expect(http.requests.map((r) => r.uri.host), ['hentaiasmr.moe', 'r.jina.ai']);
    expect(b.calls, 0);
  });

  testWidgets('Jina download-only uses only explicit matching CDN files without offering Play', (t) async {
    final http = await deniedDetail(t);
    final data = readerWithoutPostId().replaceFirst(RegExp('<script>.*?</script>', dotAll: true),
        '<a download href="${readerMedia(1)}">Download</a><a href="#">Download</a>');
    http.reader = () async => ResponseBody.fromString(data, 200, headers: {
      'content-type': ['text/plain'],
    });
    await t.tap(find.text(tryReader));
    await t.pumpAndSettle();
    expect(find.textContaining('Khusus unduhan'), findsOneWidget);
    final files = t.widget<UnifiedResourceFiles>(find.byType(UnifiedResourceFiles)).files;
    expect(files.resolved.source, readerRef);
    expect(files.resolved.tracks, isEmpty);
    expect(files.downloads.values.single.url == readerMedia(1), isTrue);
    expect(find.byTooltip('Unduh file'), findsOneWidget);
    expect(find.textContaining('Putar semua'), findsNothing);
    expect(find.byIcon(Icons.play_arrow), findsNothing);
    expect(http.requests.map((r) => r.uri.host), ['hentaiasmr.moe', 'r.jina.ai']);
  });

  testWidgets('RJ01790699 direct 403 offers a manual public detail reader', (t) async {
    final player = _Playback();
    final http = await deniedDetail(t, player: player);
    expect(find.text(tryReader), findsOneWidget);
    expect(find.textContaining('pihak ketiga'), findsOneWidget);
    await t.tap(find.text(tryReader));
    await t.tap(find.text(tryReader));
    await t.pumpAndSettle();
    expect(find.text('Putar semua (8)'), findsOneWidget);
    expect(find.textContaining('RJ01790699'), findsOneWidget);
    expect(find.text('8 trek'), findsOneWidget);
    expect(find.text('Dengarkan'), findsOneWidget);
    expect(find.text(tryReader), findsNothing);
    final files = t.widget<UnifiedResourceFiles>(find.byType(UnifiedResourceFiles)).files;
    expect(files.resolved.source, readerRef);
    expect(files.resolved.usedFallback, isFalse);
    expect(files.downloads, hasLength(8));
    for (var n = 1; n <= 8; n++) {
      final track = files.resolved.tracks[n - 1];
      expect(track.title, 'Track $n');
      expect(track.url, readerMedia(n));
      expect(track.hash, '${readerRef.source.id}:${readerRef.localId}:${n - 1}');
      expect(files.downloads[track.hash]?.url, track.url);
      expect(files.downloads[track.hash]?.path, '$n.mp3');
    }
    await t.tap(find.byTooltip('Putar Track 2'));
    await t.pumpAndSettle();
    expect(player.currentTrack?.sourceKey, readerRef.source.id);
    expect(player.currentTrack?.url, readerMedia(2));
    expect(await UnifiedSourcePreferences.loadPreferredSource(), readerRef.source);
    await t.tap(find.byTooltip('Refresh semua sumber'));
    await t.pumpAndSettle();
    expect(find.text(tryReader), findsOneWidget);
    expect(find.textContaining('Putar semua'), findsNothing);
    expect(http.requests.map((r) => r.uri.host), ['hentaiasmr.moe', 'r.jina.ai', 'hentaiasmr.moe']);
    expect(b.calls, 1);
  });

  testWidgets('Jina refusal stays manual and retry returns to direct', (t) async {
    final http = await deniedDetail(t, english: true);
    http.reader = () async => ResponseBody.fromString('private response', 401);
    expect(find.textContaining('third-party'), findsOneWidget);
    await t.tap(find.text('Try public reader (Jina)'));
    await t.pumpAndSettle();
    expect(find.textContaining('Jina'), findsOneWidget);
    expect(find.textContaining('HTTP 401'), findsOneWidget);
    expect(find.textContaining('denied access'), findsOneWidget);
    expect(find.textContaining('Stage: request'), findsOneWidget);
    expect(find.textContaining('private response'), findsNothing);
    expect(find.text('track JapaneseASMR'), findsNothing);
    await t.tap(find.text('Retry'));
    await t.pumpAndSettle();
    expect(http.requests.map((r) => r.uri.host), ['hentaiasmr.moe', 'r.jina.ai', 'hentaiasmr.moe']);
    expect(await UnifiedSourcePreferences.loadPreferredSource(), readerRef.source);
  });

  testWidgets('Jina reports the first invalid CDN link without exposing the response', (t) async {
    final http = await deniedDetail(t);
    const secret = 'private-marker';
    final logs = LogService.instance..clear();
    http.reader = () async => ResponseBody.fromString(
      readerDetail.replaceFirst(readerMedia(3), '${readerMedia(3)}?token=$secret'),
      200, headers: {'content-type': ['text/plain']},
    );
    await t.tap(find.text(tryReader));
    await t.pumpAndSettle();
    final message = t.widget<Text>(find.textContaining('Jina')).data!;
    expect(message, contains('HTTP 200'));
    expect(message, contains('Tahap: cdn'));
    expect(message, contains('Track valid: 3'));
    expect(message, contains('URL valid: 2'));
    final visible = '$message ${logs.logs.map((e) => e.message).join()}';
    for (final fragment in [secret, 'https://', 'cdn.hentaiasmr', '<script>', 'playlist.push']) {
      expect(visible.contains(fragment), isFalse);
    }
    expect(find.textContaining('Putar semua'), findsNothing);
    expect(find.text('track JapaneseASMR'), findsNothing);
    expect(http.requests.map((r) => r.uri.host), ['hentaiasmr.moe', 'r.jina.ai']);
  });

  for (final english in [false, true]) {
    testWidgets('Jina article failure distinguishes unchecked entries from valid tracks ($english)', (t) async {
      final http = await deniedDetail(t, english: english);
      final logs = LogService.instance..clear();
      const marker = 'private-marker';
      final response = readerDetail.replaceFirst('postid-123456', 'postid-654321 $marker')
          .replaceFirst('Rain', marker).replaceFirst(readerMedia(2), '${readerMedia(2)}?token=$marker');
      http.reader = () async => ResponseBody.fromString(response, 200, headers: {
        'content-type': ['text/plain'],
      });
      await t.tap(find.text(english ? 'Try public reader (Jina)' : tryReader));
      await t.pumpAndSettle();
      final message = t.widget<Text>(find.textContaining('Jina')).data!;
      expect(message, contains(english ? 'Stage: article' : 'Tahap: article'));
      expect(message, contains(english ? 'Valid tracks: 0' : 'Track valid: 0'));
      expect(message, contains(english ? 'Valid URLs: 0' : 'URL valid: 0'));
      expect(message, contains(english ? 'Structure:' : 'Struktur:'));
      expect(message, contains(english ? 'postid: mismatch' : 'postid: berbeda'));
      expect(message, contains(english ? 'Playlist markers: 8' : 'Penanda playlist: 8'));
      final visible = '$message ${logs.logs.map((e) => e.message).join()}';
      for (final fragment in [marker, '123456', '654321', 'https://', 'cdn.hentaiasmr', 'playlist.push']) {
        expect(visible.contains(fragment), isFalse);
      }
      expect(find.byType(UnifiedResourceFiles), findsNothing);
      expect(find.text('track JapaneseASMR'), findsNothing);
      expect(http.requests.map((r) => r.uri.host), ['hentaiasmr.moe', 'r.jina.ai']);
    });
  }

  testWidgets('Jina reports download hints without offering an unverified file', (t) async {
    final http = await deniedDetail(t);
    final response = readerDetail.replaceFirst(RegExp('<script>.*?</script>', dotAll: true),
        '<a download href="/private-marker">Download</a>');
    http.reader = () async => ResponseBody.fromString(response, 200, headers: {
      'content-type': ['text/plain'],
    });
    await t.tap(find.text(tryReader));
    await t.pumpAndSettle();
    final message = t.widget<Text>(find.textContaining('Jina')).data!;
    expect(message, contains('Tahap: playlist'));
    expect(message, contains('Penanda playlist: 0'));
    expect(message, contains('Tautan unduhan: 1'));
    expect(message, isNot(contains('private-marker')));
    expect(find.byType(UnifiedResourceFiles), findsNothing);
    expect(find.textContaining('Putar semua'), findsNothing);
    expect(http.requests, hasLength(2));
  });

  testWidgets('Jina distinguishes a changed target before sending the request', (t) async {
    final http = await deniedDetail(t);
    registry.register(UnifiedWorkBundle(
      work: const Work(id: 1790699, title: 'Fixture', sourceId: 'RJ01790699'),
      canonicalKey: 'id:RJ1790699',
      sources: [readerRef.copyWith(detailUrl: 'https://hentaiasmr.moe/rj01790699-new.html')],
    ));
    await t.tap(find.text(tryReader));
    await t.pumpAndSettle();
    expect(find.textContaining('Tahap: target'), findsOneWidget);
    expect(find.textContaining('HTTP'), findsNothing);
    expect(http.requests.single.uri.origin, HentaiAsmrSourceAdapter.baseUrl);
    expect(await UnifiedSourcePreferences.loadPreferredSource(), readerRef.source);
  });

  testWidgets('a late Jina detail cannot replace a newer manual source', (t) async {
    final http = await deniedDetail(t);
    final pending = Completer<ResponseBody>();
    http.reader = () => pending.future;
    await t.tap(find.text(tryReader));
    await t.pump(Duration.zero); // Run Dio's queued request interceptor.
    expect(http.requests.last.uri.host, 'r.jina.ai');
    await choose(t, second.label);
    expect(http.requests.last.cancelToken?.isCancelled, isTrue);
    pending.complete(ResponseBody.fromString(readerDetail, 200, headers: {
      'content-type': ['text/plain'],
    }));
    await t.pumpAndSettle();
    expect(find.text('track JapaneseASMR'), findsOneWidget);
    expect(find.text('Track 1'), findsNothing);
    expect(await UnifiedSourcePreferences.loadPreferredSource(), second);
  });

  testWidgets('Jina times out without retrying or falling back to a mirror', (t) async {
    final http = await deniedDetail(t);
    final pending = Completer<ResponseBody>();
    http.reader = () => pending.future;
    await t.tap(find.text(tryReader));
    await t.pump(Duration.zero);
    await t.pump(const Duration(seconds: 31));
    await t.pumpAndSettle();
    expect(find.textContaining('Koneksi ke Jina gagal'), findsOneWidget);
    expect(find.textContaining('waktu habis'), findsOneWidget);
    expect(find.text('Coba lagi'), findsOneWidget);
    expect(http.requests.last.cancelToken?.isCancelled, isTrue);
    expect(http.requests.map((r) => r.uri.host), ['hentaiasmr.moe', 'r.jina.ai']);
    expect(b.calls, 1);
    pending.complete(ResponseBody.fromString('', 401));
    await t.pumpAndSettle();
    expect(find.textContaining('HTTP 401'), findsNothing);
  });

  testWidgets('a late direct denial cannot offer Jina for a different source', (t) async {
    detailSources(const [
      UnifiedSourceRef(source: UnifiedSourceKind.hentaiAsmr, localId: 'RJ123456',
          canonicalId: 'RJ123456', detailUrl: 'https://hentaiasmr.moe/rj123456.html'),
      japaneseRef,
    ]);
    final request = Completer<void>();
    var requested = false;
    final dio = Dio()..interceptors.add(InterceptorsWrapper(onRequest: (r, h) async {
      requested = true;
      await request.future;
      final denial = Response<String>(requestOptions: r, statusCode: 403);
      h.reject(DioException.badResponse(statusCode: 403, requestOptions: r, response: denial));
    }));
    await show(t, work, adapter: HentaiAsmrSourceAdapter(dio: dio), history: readerRef.source);
    expect(requested, isTrue);
    await choose(t, second.label);
    request.complete();
    await t.pumpAndSettle();
    expect(find.text('track JapaneseASMR'), findsOneWidget);
    expect(find.textContaining('HTTP 403'), findsNothing);
    expect(find.text(tryReader), findsNothing);
  });

  testWidgets('HentaiASMR manual detail reports denial, rejects challenges and retries directly', (t) async {
    const kind = UnifiedSourceKind.hentaiAsmr;
    registry.clear();
    register(work, [kind, second]);
    final requests = <RequestOptions>[];
    var status = 403;
    var html = 'private response';
    final dio = Dio()..interceptors.add(InterceptorsWrapper(onRequest: (r, h) {
      requests.add(r);
      final response = Response<String>(requestOptions: r, statusCode: status, data: html);
      if (status == 200) {
        h.resolve(response);
      } else {
        h.reject(DioException.badResponse(statusCode: status, requestOptions: r, response: response));
      }
    }));
    final player = _Playback();
    await show(t, work, adapter: HentaiAsmrSourceAdapter(dio: dio), playback: player);
    expect(find.text('track JapaneseASMR'), findsOneWidget);
    requests.clear();
    await choose(t, kind.label);
    await t.pumpAndSettle();
    expect(find.textContaining('HentaiASMR menolak akses langsung (HTTP 403)'), findsOneWidget);
    expect(find.textContaining('private response'), findsNothing);
    expect(find.text('track JapaneseASMR'), findsNothing);
    expect(requests, hasLength(1));
    status = 302;
    await t.tap(find.text('Coba lagi'));
    await t.pumpAndSettle();
    expect(find.textContaining('HTTP 302'), findsOneWidget);
    expect(find.text(tryReader), findsNothing);
    status = 200;
    html = '<title>Just a moment...</title><audio src="/challenge.mp3"></audio>';
    await t.tap(find.text('Coba lagi'));
    await t.pumpAndSettle();
    expect(find.textContaining('verifikasi'), findsOneWidget);
    expect(find.text(tryReader), findsNothing);
    expect(find.textContaining('Putar semua'), findsNothing);
    html = '<h1>RJ123456</h1>${List.generate(8, (i) =>
        '<audio src="https://cdn.hentaiasmr.moe/mf/$i.mp3"></audio>').join()}';
    await t.tap(find.text('Coba lagi'));
    await t.pumpAndSettle();
    expect(find.text('Putar semua (8)'), findsOneWidget);
    expect(find.text('Coba lagi'), findsNothing);
    await t.tap(find.byTooltip('Putar 0.mp3'));
    await t.pumpAndSettle();
    expect(player.currentTrack?.sourceKey, kind.id);
    status = 403;
    await t.tap(find.byTooltip('Refresh semua sumber'));
    await t.pumpAndSettle();
    expect(find.textContaining('HTTP 403'), findsOneWidget);
    expect(find.textContaining('Putar semua'), findsNothing);
    expect(requests, hasLength(5));
    for (final r in requests) {
      expect(r.uri.origin, HentaiAsmrSourceAdapter.baseUrl);
      expect(r.followRedirects, isFalse);
    }
    expect(b.calls, 1);
  });

  testWidgets('late Automatic JapaneseASMR cannot replace manual HentaiASMR', (t) async {
    const kind = UnifiedSourceKind.hentaiAsmr;
    registry.clear();
    register(work, [kind, second]);
    final pending = Completer<List<dynamic>>();
    final detail = Completer<Work>();
    b.tracks = () => pending.future;
    b.detail = () => detail.future;
    final adapter = Adapter(kind);
    adapter.tracks = () async => [];
    await show(t, work, adapter: adapter);
    expect(b.calls, 1);
    adapter.tracks = () async => audio('track HentaiASMR');
    await choose(t, kind.label);
    pending.complete(audio('obsolete'));
    detail.complete(work.copyWith(title: 'old detail'));
    await t.pumpAndSettle();
    expect(find.text('track HentaiASMR'), findsOneWidget);
    expect(find.text('obsolete'), findsNothing);
    expect(find.text('old detail'), findsNothing);
    expect(await UnifiedSourcePreferences.loadPreferredSource(), kind);
  });

  testWidgets('a blocked route retires online Play and reopening restores it', (t) async {
    final player = _Playback();
    await show(t, work, playback: player);
    expect(find.text('Putar semua (1)'), findsOneWidget);
    VpnRoute.blocked = true;
    addTearDown(() => VpnRoute.blocked = false);
    await t.tap(find.text('Putar semua (1)'));
    await t.pumpAndSettle();
    expect(player.currentTrack, isNull);
    expect(find.textContaining('Belum diunduh'), findsOneWidget);
    expect(find.textContaining('Putar semua'), findsNothing);
    VpnRoute.blocked = false;
    await t.tap(find.text('Coba lagi'));
    await t.pumpAndSettle();
    expect(find.text('Putar semua (1)'), findsOneWidget);
  });

  testWidgets('transport present but track cache expired and service unreachable', (t) async {
    final queue = _Queue()..paths['saved'] = '/downloads/123456/Disc/Track01.wav';
    queue.files['saved'] = ('Disc/Track01.wav', '$host/file');
    queue.emit(DownloadStatus.completed);
    a.tracks = () async => throw const SocketException('offline');
    await UnifiedSourcePreferences.savePreferredSource(one);
    final player = _Playback();
    await show(t, work, queue: queue, playback: player);
    await t.pumpAndSettle();
    await t.tap(find.text('Putar semua (1)'));
    await t.pumpAndSettle();
    expect(player.currentTrack?.url, 'file:///downloads/123456/Disc/Track01.wav');
    expect(b.calls, 0);
  });

  for (final cached in [true, false]) {
    for (final downloaded in [true, false]) {
      testWidgets('RJ01683351 offline: track cache $cached, file $downloaded', (t) async {
        VpnRoute.blocked = true;
        addTearDown(() => VpnRoute.blocked = false);
        const item = Work(id: 1683351, title: 'Saved', sourceId: 'RJ01683351');
        const name = 'Track01.wav';
        const hash = 'verified';
        const path = '/downloads/1683351/$name';
        const row = {'type': 'audio', 'title': name, 'hash': hash, 'mediaStreamUrl': '$host/file'};
        registry.clear();
        registry.ensureFromWork(item);
        final queue = _Queue();
        for (final key in [hash, 'hentai_asmr:1683351:$hash', 'paused']) {
          queue.tasks.add(DownloadTask(
            id: key, workId: item.id, workTitle: item.title, fileName: name,
            hash: key, downloadUrl: '$host/file', createdAt: DateTime(2026),
            status: key == 'paused' ? DownloadStatus.paused : DownloadStatus.completed,
          ));
          if (downloaded || key != hash) queue.paths[key] = key == hash ? path : '/other/$name';
        }
        final disk = await AudioFileUrlResolver(
          resolveDownloadedPath: queue.getDownloadedFilePath,
          resolveCachedAudioPath: (_) async => null,
          downloadRootPath: () async => '/downloads',
          fileExists: (p) async => downloaded && p == path,
        ).resolveOffline(file: row, workDir: '/downloads/1683351', parentPath: '');
        expect(disk, downloaded ? 'file://$path' : null);
        a.detail = () async => item;
        a.tracks = () async {
          if (!cached) throw const SocketException('offline');
          return [row];
        };
        final player = _Playback();
        await show(t, item, playback: player, queue: queue);
        await t.pumpAndSettle();
        if (downloaded) {
          await t.tap(find.byTooltip('Putar $name'));
          await t.pumpAndSettle();
          expect(player.currentTrack?.url, disk);
          expect(player.currentTrack?.sourceKey, one.id);
          expect(player.currentTrack?.hash, hash);
          queue.paths.remove(hash);
          await t.tap(find.text('Putar semua (1)'));
          await t.pumpAndSettle();
          expect(find.textContaining('Putar semua'), findsNothing);
        }
        expect(find.byTooltip('Putar $name'), findsNothing);
        expect(find.textContaining('Belum diunduh'), findsOneWidget);
        expect(a.calls, 0);
      });
    }
  }

  testWidgets('JapaneseASMR and ASMR Hentai resume by saved ID and share only local Mark', (
    t,
  ) async {
    detailSources([japaneseRef, netRef]);
    final playback = _Playback();
    var calls = 0;
    for (final (source, id, length) in [(japaneseRef, 'chapter-3', 240), (netRef, 'a_nk0', 180)]) {
      await TrackPlaybackProgressStore.instance.save(
        AudioTrack(
          id: 'old:$id',
          title: 'Old name',
          url: 'https://media.invalid/old',
          sourceKey: source.source.id,
          sourceWorkId: source.localId,
          sourceTrackId: id,
        ),
        Duration(seconds: length ~/ 4),
        duration: Duration(seconds: length),
      );
    }
    await show(
      t,
      work,
      onApi: () => calls++,
      playback: playback,
      adapter: JapaneseAsmrSourceAdapter(dio: fixtureClient(japanesePage)),
      mirror: AsmrHentaiNetSourceAdapter(dio: netClient()),
      subtitles: SourceSubtitleService(
        dio: netClient(transcript: (id) async => id == 'a_nk0' ? netTranscript : {'b': []}),
      ),
    );
    await t.pumpAndSettle();
    void controls() {
      expect(find.byTooltip('Unduh file'), findsNothing);
      expect(find.byIcon(Icons.download_outlined), findsNothing);
      expect(find.textContaining(RegExp('HLS|Chapter|offset|m3u8|hostname|GMT')), findsNothing);
      expect(find.text('Terakhir 25%'), findsOneWidget);
      for (final label in ['Favorit', 'Beri rating', 'Koleksi', 'Resource Files', 'Trans']) {
        expect(find.text(label), findsOneWidget);
      }
    }

    controls();
    expect(find.text('Circle: Studio A  |  Pengisi suara: Nara'), findsOneWidget);
    expect(find.text('12:30  ·  R15'), findsOneWidget);
    expect(find.text('Tanggal rilis: 2026-09-10'), findsOneWidget);
    expect(find.text('Genre / Tag (4)'), findsOneWidget);
    for (final label in ['Menjilat telinga', 'Bisikan', 'Relaksasi', 'Ear Cleaning']) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.text('Nara'), findsNothing);
    await t.tap(find.text('Lanjutkan mendengarkan\nGarden · 01:00'));
    await t.pumpAndSettle();
    expect(playback.position, const Duration(minutes: 1));
    expect(playback.currentTrack!.sourceTrackId, 'chapter-3');
    expect(playback.currentTrack!.startOffset, const Duration(minutes: 4));
    expect(playback.currentTrack!.playbackHeaders['Referer'], japaneseRef.detailUrl);
    await t.tap(find.byIcon(Icons.bookmark_border));
    await t.pumpAndSettle();
    await t.tap(find.text('Ditandai'));
    await t.pump();
    await t.tap(find.text('Konfirmasi'));
    await t.pumpAndSettle();
    await choose(t, netRef.source.label);
    await t.pumpAndSettle();
    controls();
    expect(find.byTooltip('Mark · Ditandai'), findsOneWidget);
    expect(find.text('Circle: Studio B  |  Pengisi suara: Nara, Aoi'), findsOneWidget);
    expect(find.text('06:00  ·  R15'), findsOneWidget);
    expect(find.textContaining('Subtitle · Jepang'), findsOneWidget);
    expect(find.text('Tanggal rilis: 2026-09-08'), findsOneWidget);
    expect(find.byTooltip('Putar a_nk0'), findsOneWidget);
    expect(find.text('Deskripsi'), findsOneWidget);
    expect(find.text((netInfo['g'] as String).split('<br>').last), findsOneWidget);
    expect(find.text('Baca selengkapnya'), findsNothing);
    await t.tap(find.text('Lanjutkan mendengarkan\na_nk0 · 00:45'));
    await t.pumpAndSettle();
    expect(playback.position, const Duration(seconds: 45));
    expect(playback.currentTrack!.sourceTrackId, 'a_nk0');
    expect(playback.currentTrack!.url, endsWith('/RJ123456/a_nk0.opus'));
    await choose(t, second.label);
    expect(find.textContaining('Subtitle'), findsNothing);
    expect(find.byTooltip('Mark · Ditandai'), findsOneWidget);
    expect(await UnifiedSourcePreferences.loadPreferredSource(), second);
    expect(calls, 0);
  });

  testWidgets('JapaneseASMR does not restore contaminated history or assumed ratings', (t) async {
    detailSources([japaneseRef]);
    await show(
      t,
      work.copyWith(
        age: 'R18',
        description: 'window.location.hostname',
        tags: const [Tag(id: 1, name: 'Promo')],
      ),
      adapter: JapaneseAsmrSourceAdapter(
        dio: fixtureClient('''
        <title>Rain [RJ123456]</title>
        <audio src="https://v.weeab0o.xyz/real.mp3"></audio>
      '''),
      ),
      mirror: AsmrHentaiNetSourceAdapter(dio: netClient()),
    );
    await t.pumpAndSettle();
    expect(find.byTooltip('Putar real.mp3'), findsOneWidget);
    expect(
      find.textContaining(RegExp('R18|Deskripsi|Tag \\(|hostname|Promo|Subtitle')),
      findsNothing,
    );
    expect(find.byTooltip('Unduh file'), findsNothing);
  });

  testWidgets('ASMR Hentai explains a rejected audio request and allows reselection', (t) async {
    detailSources([netRef]);
    final player = _Playback()..failure = OpusFailure.http;
    await show(t, work, adapter: AsmrHentaiNetSourceAdapter(dio: netClient()), playback: player);
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Putar Dusk'));
    await t.pumpAndSettle();
    expect(find.textContaining('Server menolak permintaan audio.'), findsOneWidget);
    expect(find.textContaining('Pilih ulang trek'), findsOneWidget);
    player.failure = null;
    player.currentTrack = null;
    await t.tap(find.byTooltip('Putar Dusk'));
    await t.pumpAndSettle();
    expect(player.currentTrack?.sourceKey, 'asmr_hentai_net');
  });

  testWidgets('ASMR Hentai ignores catalog flags, preferences and empty transcripts', (t) async {
    detailSources([netRef]);
    final settings = SubtitleLanguageSettings.instance;
    await settings.setSourceLanguage('en');
    addTearDown(() => settings.setSourceLanguage('auto'));
    await show(
      t,
      work.copyWith(hasSubtitle: true),
      adapter: AsmrHentaiNetSourceAdapter(dio: netClient()),
    );
    await t.pumpAndSettle();
    expect(find.textContaining('Subtitle'), findsNothing);
    expect(find.byTooltip('Putar Dusk'), findsOneWidget);
    expect(settings.sourceLanguage, 'en');
  });

  testWidgets('ASMR Hentai shows a transcript without guessing an undeclared language', (t) async {
    detailSources([netRef]);
    await show(
      t,
      work,
      adapter: AsmrHentaiNetSourceAdapter(dio: netClient(info: {...netInfo, 'g': 'Rain.'})),
      subtitles: SourceSubtitleService(dio: netClient(transcript: (_) async => netTranscript)),
    );
    await t.pumpAndSettle();
    expect(find.text('Sumber: Otomatis · ASMR Hentai · Subtitle'), findsOneWidget);
  });

  testWidgets('late ASMR Hentai transcripts cannot attach to JapaneseASMR', (t) async {
    detailSources([japaneseRef, netRef]);
    final pending = Completer<Map<String, Object>>();
    var requested = false;
    await show(
      t,
      work,
      adapter: JapaneseAsmrSourceAdapter(dio: fixtureClient(japanesePage)),
      mirror: AsmrHentaiNetSourceAdapter(dio: netClient()),
      subtitles: SourceSubtitleService(
        dio: netClient(
          transcript: (_) {
            requested = true;
            return pending.future;
          },
        ),
      ),
    );
    await choose(t, netRef.source.label);
    await t.pumpAndSettle();
    expect(requested, isTrue);
    await choose(t, second.label);
    pending.complete(netTranscript);
    await t.pumpAndSettle();
    expect(find.textContaining('Subtitle'), findsNothing);
    expect(find.byTooltip('Putar Rain'), findsOneWidget);
  });

  testWidgets('Direct picker excludes paused and busy files until an explicit resume', (t) async {
    only(UnifiedSourceKind.hentaiAsmr);
    final queue = _Queue();
    addTearDown(queue.changes.close);
    a.tracks = () async => [direct('rain.mp3'), direct('wind.mp3')];
    await show(t, work, queue: queue);
    await t.tap(find.byTooltip('Unduh file'));
    await t.pumpAndSettle();
    await t.tap(find.text('Unduh (2)'));
    await t.pumpAndSettle();
    queue.paths[queue.keys.values.first] = '/download/rain.mp3';
    queue.emit(DownloadStatus.paused);
    await t.pumpAndSettle();
    expect(find.text('Lanjutkan unduhan'), findsOneWidget);
    await t.tap(find.byTooltip('Unduh file'));
    await t.pumpAndSettle();
    expect(find.widgetWithText(CheckboxListTile, 'rain.mp3'), findsNothing);
    await t.tap(find.text('Unduh (1)'));
    await t.pumpAndSettle();
    expect(queue.queued.last, endsWith('/wind.mp3'));
    queue.paths[queue.keys.values.last] = '/download/wind.mp3';
    for (final state in [
      DownloadStatus.pending,
      DownloadStatus.downloading,
      DownloadStatus.paused,
    ]) {
      queue.emit(state);
      await t.pumpAndSettle();
      expect(find.byTooltip('Unduh file'), findsNothing);
    }
  });

  testWidgets('Direct picker hides a destination occupied by a different task', (t) async {
    only(UnifiedSourceKind.hentaiAsmr);
    final queue = _Queue();
    addTearDown(queue.changes.close);
    queue.paths['hentai_asmr:old'] = '/download/rain.mp3';
    queue.files['hentai_asmr:old'] = ('HentaiASMR/rain.mp3', 'https://media.invalid/old.mp3');
    queue.emit(DownloadStatus.paused);
    a.tracks = () async => [direct('rain.mp3')];
    await show(t, work, queue: queue);
    expect(find.byTooltip('Unduh file'), findsNothing);
    expect(find.byTooltip('Putar rain.mp3'), findsOneWidget);
    queue.paths.clear();
    queue.emit(DownloadStatus.pending);
    await t.pumpAndSettle();
    expect(find.byTooltip('Unduh file'), findsOneWidget);
  });

  testWidgets('Open source sends only a public page from restored History', (t) async {
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    String? opened;
    messenger.setMockMethodCallHandler(channel, (call) async {
      opened = call.arguments['url'];
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    detailSources([japaneseRef.copyWith(detailUrl: '${japaneseRef.detailUrl}?session=private#old')]);
    await show(t, work, history: second, adapter: b);
    await t.tap(find.byTooltip('Buka JapaneseASMR'));
    await t.pumpAndSettle();
    expect(opened, japaneseRef.detailUrl);
  });

  testWidgets('Direct downloads recheck disk on return before offering another download', (
    t,
  ) async {
    only(UnifiedSourceKind.hentaiAsmr);
    final queue = _Queue();
    addTearDown(queue.changes.close);
    a.tracks = () async => [direct('rain.mp3')];
    await show(t, work, queue: queue);
    await t.tap(find.byTooltip('Unduh file'));
    await t.pumpAndSettle();
    await t.tap(find.text('Unduh (1)'));
    await t.pumpAndSettle();
    queue.paths[queue.keys.values.single] = '/download/rain.mp3';
    queue.emit(DownloadStatus.completed);
    await t.pumpAndSettle();
    expect(find.text('Tersedia offline'), findsOneWidget);
    expect(find.text('Offline 1/1'), findsOneWidget);
    queue.paths.clear();
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(find.text('Tersedia offline'), findsNothing);
    expect(find.text('Offline 1/1'), findsNothing);
    expect(find.text('Belum diunduh'), findsOneWidget);
    expect(find.byTooltip('Unduh file'), findsOneWidget);
  });

  test('External resolution excludes account media and private playback headers', () {
    final resolved = ResolvedSourceTracks(
      source: registry.bundleFor(work.id)!.sources.last,
      usedFallback: false,
      files: [
        {...direct('account.mp3'), 'mediaStreamUrl': '$host/private.mp3'},
        {
          ...direct('public.mp3'),
          'mediaStreamUrl': 'https://v.weeab0o.xyz/public.mp3',
          'headers': {
            'Cookie': 'other-session',
            'authorization': 'Bearer old',
            'X-Account': 'account',
            'Referer': 'https://japaneseasmr.com/123456/',
          },
        },
      ],
    );
    final tracks = service.buildAudioTracks(work: work, resolved: resolved, host: host, token: '');
    expect(tracks.map((t) => t.title), ['public.mp3']);
    expect(tracks.single.playbackHeaders, {'Referer': 'https://japaneseasmr.com/123456/'});
  });

  test('External resolution keeps public headers on the declared media origin', () {
    final resolved = ResolvedSourceTracks(
      source: registry.bundleFor(work.id)!.sources.last,
      usedFallback: false,
      files: [
        {
          ...direct('unrelated.mp3'),
          'headers': {'Referer': 'https://japaneseasmr.com/123456/'},
        },
      ],
    );
    final tracks = service.buildAudioTracks(work: work, resolved: resolved, host: host, token: '');
    expect(tracks.single.playbackHeaders, isEmpty);
  });

  testWidgets('HentaiASMR keeps the original queue file for a named track', (
    t,
  ) async {
    only(UnifiedSourceKind.hentaiAsmr);
    final queue = _Queue();
    addTearDown(queue.changes.close);
    final playback = _Playback();
    await show(
      t,
      work.copyWith(description: 'RJ123456: Rain & Wind'),
      queue: queue,
      playback: playback,
      adapter: HentaiAsmrSourceAdapter(dio: fixtureClient(directPage)),
    );
    expect(find.text('Rain & Wind'), findsOneWidget);
    expect(find.text('Deskripsi'), findsNothing);
    expect(find.text('1:32:16  ·  R18'), findsOneWidget);
    expect(find.text('04:18'), findsOneWidget);
    expect(find.text('Belum diunduh'), findsNWidgets(3));
    await t.tap(find.byTooltip('Putar Rainfall'));
    await t.pump();
    expect(playback.currentTrack!.url, endsWith('/audio/2.mp3'));
    expect(playback.currentTrack!.playbackHeaders, isEmpty);
    await t.tap(find.byTooltip('Unduh file'));
    await t.pumpAndSettle();
    await t.tap(find.text('Pilih Semua'));
    await t.pump();
    await t.tap(find.widgetWithText(CheckboxListTile, '2.mp3'));
    await t.pump();
    await t.tap(find.text('Unduh (1)'));
    await t.pumpAndSettle();
    expect(queue.queued.single, '123456:HentaiASMR/2.mp3');
    final key = queue.keys.values.single;
    queue.paths[key] = '/download/2.mp3';
    for (final (status, label) in [
      (DownloadStatus.pending, 'Menunggu'),
      (DownloadStatus.downloading, 'Mengunduh · 25%'),
      (DownloadStatus.failed, 'Coba unduh lagi'),
      (DownloadStatus.completed, 'Tersedia offline'),
    ]) {
      queue.emit(status);
      await t.pumpAndSettle();
      expect(
        find.descendant(
          of: find.descendant(of: find.byType(UnifiedResourceFiles), matching: find.widgetWithText(Card, 'Rainfall')),
          matching: find.text(label),
        ),
        findsOneWidget,
      );
      expect(find.text('Belum diunduh'), findsNWidgets(2));
      if (status == DownloadStatus.failed) {
        await t.tap(find.text(label));
        await t.pumpAndSettle();
        expect(queue.queued, hasLength(2));
        expect(queue.queued.last, queue.queued.first);
        expect(queue.keys.values.single, key);
      }
    }
    await t.tap(find.byTooltip('Putar Rainfall'));
    await t.pump();
    expect(playback.currentTrack!.url, 'file:///download/2.mp3');
    expect(playback.currentTrack!.sourceTrackId, 'hentai_asmr:123456:1');
  });

  testWidgets('HentaiASMR hides assumed rating and unavailable downloads', (
    t,
  ) async {
    only(UnifiedSourceKind.hentaiAsmr);
    await show(
      t,
      work.copyWith(age: 'R18'),
      adapter: HentaiAsmrSourceAdapter(
        dio: fixtureClient(
          '<h1>Rain</h1><audio src="/1.mp3?token=bad"></audio>',
        ),
      ),
    );
    expect(find.text('Rain'), findsOneWidget);
    expect(find.textContaining('R18'), findsNothing);
    expect(find.byTooltip('Unduh file'), findsNothing);
  });

  testWidgets('ASMR+18 resumes the original file after skipping a conflicting RJ', (t) async {
    only(UnifiedSourceKind.asmr18);
    final playback = _Playback();
    await TrackPlaybackProgressStore.instance.save(
      const AudioTrack(
        id: 'saved',
        title: 'rain.mp3',
        url: 'https://asmr18.fans/file/RJ123456/rain.mp3',
        sourceKey: 'asmr18',
        sourceWorkId: '123456',
        sourceTrackId: 'media-2',
      ),
      const Duration(seconds: 23),
    );
    await show(
      t,
      work,
      playback: playback,
      adapter: Asmr18SourceAdapter(dio: fixtureClient('''
        <h1>RJ123456</h1>
        <audio src="/file/RJ654321/other.mp3"></audio>
        <audio src="/file/RJ123456/rain.mp3"></audio>
        <audio src="/file/RJ123456/wind.mp3"></audio>
      ''')),
    );
    await t.tap(find.textContaining('Lanjutkan mendengarkan'));
    await t.pump();
    expect(playback.currentTrack?.url, endsWith('/rain.mp3'));
    expect(playback.position, const Duration(seconds: 23));
  });

  testWidgets('ASMR+18 renders parsed chapters and resumes without downloads', (
    t,
  ) async {
    only(UnifiedSourceKind.asmr18);
    final playback = _Playback();
    await TrackPlaybackProgressStore.instance.save(
      const AudioTrack(
        id: 'saved',
        title: 'old',
        url: 'https://media.invalid/old',
        sourceKey: 'asmr18',
        sourceWorkId: '123456',
        sourceTrackId: 'chapter-4',
      ),
      const Duration(seconds: 45),
      duration: const Duration(minutes: 3),
    );
    await show(
      t,
      work,
      playback: playback,
      adapter: Asmr18SourceAdapter(dio: fixtureClient(chapterPage)),
    );
    expect(
      find.text('Circle: Studio A  |  Pengisi suara: Nara'),
      findsOneWidget,
    );
    expect(find.text('Tanggal rilis: 2026-09-18'), findsOneWidget);
    expect(find.text('15:00  ·  全年齢'), findsOneWidget);
    expect(find.byTooltip('Unduh file'), findsNothing);
    expect(find.byIcon(Icons.download_outlined), findsNothing);
    expect(find.text('Belum diunduh'), findsNothing);
    expect(
      find.textContaining(RegExp('HLS|offset|m3u8', caseSensitive: false)),
      findsNothing,
    );
    expect(find.byTooltip('Putar 02 Rain'), findsOneWidget);
    expect(find.byTooltip('Putar EX'), findsOneWidget);
    expect(find.text('Terakhir 25%'), findsOneWidget);
    await t.tap(find.text('Lanjutkan mendengarkan\n06-β · 00:45'));
    await t.pump();
    expect(playback.currentTrack!.sourceTrackId, 'chapter-4');
    expect(playback.currentTrack!.startOffset, const Duration(minutes: 10));
    expect(playback.position, const Duration(seconds: 45));
    expect(find.text('Genre / Tag (3)'), findsOneWidget);
    expect(find.text('Stereo'), findsOneWidget);
    expect(find.text('Deskripsi'), findsOneWidget);
    expect(find.text('A quiet evening.'), findsOneWidget);
  });

  testWidgets(
    'Mark is local, survives mirrors and opening history after restart',
    (t) async {
      registry.clear();
      a = Adapter(UnifiedSourceKind.hentaiAsmr);
      register(work, [a.kind, second]);
      var calls = 0;
      await show(t, work, onApi: () => calls++);
      expect(find.byType(BackButton), findsOneWidget);
      expect(find.text('RJ123456'), findsOneWidget);
      expect(find.text('Favorit'), findsOneWidget);
      expect(find.text('Beri rating'), findsOneWidget);
      expect(find.text('Koleksi'), findsOneWidget);
      expect(
        t.getTopLeft(find.text('Favorit')).dy,
        lessThan(t.getTopLeft(find.text('Resource Files')).dy),
      );
      await t.tap(find.byIcon(Icons.bookmark_border));
      await t.pumpAndSettle();
      for (final name in [
        'Ditandai',
        'Sedang didengarkan',
        'Sudah didengarkan',
        'Dengarkan ulang',
        'Ditunda',
      ]) {
        expect(find.text(name), findsOneWidget);
      }
      await t.tap(find.text('Ditunda'));
      await t.pump();
      await t.tap(find.text('Konfirmasi'));
      await t.pumpAndSettle();
      await choose(t, second.label);
      expect(find.byTooltip('Mark · Ditunda'), findsOneWidget);
      await t.tap(find.text('Favorit'));
      await t.pumpAndSettle();
      await t.tap(find.text('Beri rating'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('4/5'));
      await t.pumpAndSettle();
      await t.tap(find.text('Koleksi'));
      await t.pumpAndSettle();
      expect(find.text('Tambahkan ke koleksi'), findsOneWidget);
      Navigator.of(t.element(find.text('Tambahkan ke koleksi'))).pop();
      await t.pumpAndSettle();
      await t.pumpWidget(const SizedBox());
      registry.clear();
      register(work, [second]);
      await show(t, work, history: second, onApi: () => calls++);
      expect(find.byTooltip('Mark · Ditunda'), findsOneWidget);
      await t.tap(find.byTooltip('Mark · Ditunda'));
      await t.pumpAndSettle();
      await t.tap(find.text('Ditandai'));
      await t.pump();
      await t.tap(find.text('Konfirmasi'));
      await t.pumpAndSettle();
      expect(
        (await LocalWorkMarkService.instance.load()).single.status,
        LocalMarkStatus.marked,
      );
      await t.tap(find.byTooltip('Mark · Ditandai'));
      await t.pumpAndSettle();
      await t.tap(find.text('Hapus'));
      await t.pumpAndSettle();
      final kept = (await LocalWorkMarkService.instance.load()).single;
      expect((kept.isFavorite, kept.rating, kept.status), (true, 4, null));
      await t.tap(find.text('Difavoritkan'));
      await t.pumpAndSettle();
      await t.tap(find.text('Rating 4/5'));
      await t.pumpAndSettle();
      await t.tap(find.text('Hapus rating'));
      await t.pumpAndSettle();
      expect(await LocalWorkMarkService.instance.load(), isEmpty);
      expect(calls, 0);
    },
  );

  testWidgets(
    'metadata is conditional, accessible and source-specific during refresh',
    (t) async {
      only(UnifiedSourceKind.asmrHentaiNet);
      final title = 'Full work title ' * 5;
      a.detail = () async => Work(
        id: work.id,
        title: title,
        name: 'Circle One',
        release: '2026-08-02',
        vas: const [Va(id: 'va', name: 'Performer')],
        rateAverage: 4.5,
        price: 400,
        dlCount: 70,
        description: 'Notes',
        images: const ['https://media.invalid/portrait.jpg'],
        tags: [for (var i = 0; i < 15; i++) Tag(id: i, name: 'Genre $i')],
      );
      a.tracks = () async => [
        ...audio('Long track title ' * 5),
        {...direct('lines.srt', type: 'subtitle'), 'language': '日本語'},
      ];
      await show(t, work, narrow: true, english: true);
      expect(
        t.widget<CachedNetworkImage>(find.byType(CachedNetworkImage)).fit,
        BoxFit.contain,
      );
      expect(t.widget<Text>(find.text(title.trim())).style!.fontSize, 16);
      expect(find.textContaining('Subtitle · Japanese'), findsOneWidget);
      expect(find.bySemanticsLabel('Rating 4.5'), findsOneWidget);
      expect(find.text('¥400  ·  70 sold'), findsOneWidget);
      expect(
        find.text('Circle: Circle One  |  Voice Actors: Performer'),
        findsOneWidget,
      );
      expect(find.text('Release Date: 2026-08-02'), findsOneWidget);
      expect(find.text('Description'), findsOneWidget);
      expect(find.text('Notes'), findsOneWidget);
      expect(find.text('Read more'), findsNothing);
      expect(find.text('Genre / Tags (15)'), findsOneWidget);
      expect(find.text('Genre 14'), findsNothing);
      await t.tap(find.text('Expand'));
      await t.pumpAndSettle();
      expect(find.text('Genre 14'), findsOneWidget);
      expect(find.byTooltip('Download files'), findsNothing);
      expect(find.text('Related Works'), findsNothing);
      expect(t.takeException(), isNull);
      a.tracks = () async => throw StateError('private');
      a.detail = () async => throw StateError('private');
      await t.tap(find.byTooltip('Refresh all sources'));
      await t.pumpAndSettle();
      expect(find.text(title.trim()), findsOneWidget);
      expect(find.textContaining('Long track title'), findsOneWidget);
      await t.scrollUntilVisible(find.textContaining('Showing the previous list'), 350,
          scrollable: find.byType(Scrollable).first);
      expect(find.textContaining('Showing the previous list'), findsOneWidget);
      expect(find.textContaining('private'), findsNothing);
    },
  );

  testWidgets(
    'only real cached mirror recommendations appear below local actions',
    (t) async {
      await UnifiedSourcePreferences.savePreferredSource(second);
      await show(t, work, related: true);
      expect(find.text('Karya terkait'), findsOneWidget);
      expect(
        t.getTopLeft(find.text(other.title)).dy,
        greaterThan(t.getTopLeft(find.text('Koleksi')).dy),
      );
      expect(find.text('Deskripsi'), findsNothing);
      expect(find.textContaining('Subtitle'), findsNothing);
      expect(find.textContaining('Lanjutkan mendengarkan'), findsNothing);
      expect(find.byTooltip('Unduh file'), findsNothing);
      final scope = ProviderScope.containerOf(t.element(find.byType(UnifiedWorkDetailScreen)), listen: false);
      scope.read(catalogFilterProvider.notifier).state = CatalogFilter.sfw;
      await t.pumpAndSettle();
      expect(find.text(other.title), findsNothing);
      expect(find.text('Koleksi'), findsOneWidget);
      scope.read(catalogFilterProvider.notifier).state = CatalogFilter.all;
      await t.pumpAndSettle();
      expect(find.text(other.title), findsOneWidget);
    },
  );

  testWidgets(
    'folder translation retries without relabeling or reindexing playback',
    (t) async {
      only(UnifiedSourceKind.asmrHentaiNet);
      final playback = _Playback();
      var failed = true;
      a.tracks = () async => [
        {
          'type': 'folder',
          'title': 'Disc',
          'children': [
            {
              'type': 'audio',
              'title': 'bad',
              'mediaStreamUrl': 'file:///invalid',
            },
            direct('voice.mp3'),
          ],
        },
      ];
      await show(
        t,
        work,
        playback: playback,
        translator: (text, {sourceLang}) async {
          if (failed) throw StateError('translation failed');
          return text.replaceAll('Disc', 'Disk').replaceAll('voice', 'suara');
        },
      );
      expect(find.textContaining('Subtitle'), findsNothing);
      expect(find.text('voice.mp3'), findsNothing);
      await t.tap(find.text('Disc'));
      await t.pumpAndSettle();
      await t.tap(find.text('Trans'));
      await t.pumpAndSettle();
      expect(find.text('voice.mp3'), findsOneWidget);
      expect(find.byTooltip('Putar bad'), findsNothing);
      failed = false;
      await t.tap(find.text('Coba lagi'));
      await t.pumpAndSettle();
      expect(find.text('Disk'), findsOneWidget);
      await t.tap(find.byTooltip('Putar suara.mp3'));
      await t.pump();
      expect(
        (playback.currentTrack?.title, playback.currentTrack?.hash),
        ('voice.mp3', 'voice.mp3'),
      );
      await t.tap(find.text('Asli'));
      await t.pumpAndSettle();
      await t.tap(find.text('Disc'));
      await t.pumpAndSettle();
      expect(find.text('voice.mp3'), findsNothing);
    },
  );

  testWidgets(
    'ASMR+18 resumes the exact chapter and relative position, not the first hash',
    (t) async {
      only(UnifiedSourceKind.asmr18);
      final playback = _Playback();
      a.tracks = () async => [
        for (var i = 0; i < 2; i++)
          {
            ...direct('stream.mp3'),
            'title': 'Part $i',
            'hash': 'shared',
            'sourceTrackId': 'part-$i',
            'startOffset': 100 * i,
            'endOffset': 100 * (i + 1),
          },
      ];
      await TrackPlaybackProgressStore.instance.save(
        AudioTrack(
          id: 'saved',
          title: 'old',
          url: 'https://media.invalid/old',
          sourceKey: a.kind.id,
          sourceWorkId: '123456',
          sourceTrackId: 'part-1',
          hash: 'shared',
        ),
        const Duration(seconds: 23),
        duration: const Duration(seconds: 100),
      );
      await show(t, work, playback: playback);
      expect(find.byType(ExpansionTile), findsNothing);
      expect(find.byTooltip('Unduh file'), findsNothing);
      expect(find.text('01:40'), findsNWidgets(2));
      expect(find.text('Terakhir 23%'), findsOneWidget);
      await t.tap(find.text('Lanjutkan mendengarkan\nPart 1 · 00:23'));
      await t.pump();
      expect(playback.currentTrack?.sourceTrackId, 'part-1');
      expect(playback.position, const Duration(seconds: 23));
      expect(playback.mode, AudioTapPlaylistMode.replaceQueue);
      await TrackPlaybackProgressStore.instance.save(
        playback.currentTrack!,
        const Duration(seconds: 100),
        completed: true,
      );
      await t.pumpAndSettle();
      expect(find.textContaining('Lanjutkan mendengarkan'), findsNothing);
      expect(find.text('Selesai'), findsOneWidget);
    },
  );

  testWidgets('chapter names and start times remain readable at 200% with accessible play buttons', (t) async {
    only(second);
    const title = 'Second scene with a very long chapter name and additional credits 第二章';
    final player = _Playback();
    a.tracks = () async => [
      for (var i = 0; i < 2; i++)
        {
          ...direct('one.mp3'), 'title': i == 0 ? 'First scene' : title, 'sourceTrackId': 'chapter-$i',
          'startOffset': 3600 * i, 'endOffset': 3600 * (i + 1),
        },
    ];
    await show(t, work, narrow: true, playback: player);
    await t.pumpAndSettle();
    expect(find.text('Mulai 1:00:00'), findsOneWidget);
    final button = find.byTooltip('Putar $title');
    expect(t.getSemantics(button).getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    await t.ensureVisible(button);
    await t.tap(button);
    await t.pumpAndSettle();
    expect(player.currentTrack?.title, title);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'JapaneseASMR chapter downloads group once and never queue a protected stream',
    (t) async {
      only(second);
      final playback = _Playback();
      final queue = _Queue();
      addTearDown(queue.changes.close);
      var protected = true;
      a.tracks = () async => [
        for (var i = 0; i < 2; i++)
          {
            ...direct('stream.mp3'),
            'hash': 'shared',
            'title': 'Scene $i',
            'mediaStreamUrl': 'https://v.weeab0o.xyz/stream.mp3',
            'sourceTrackId': 'part-$i',
            'startOffset': 100 * i,
            'endOffset': 100 * (i + 1),
            if (protected) 'headers': {'Referer': 'https://japaneseasmr.com/'},
          },
      ];
      await show(t, work, playback: playback, queue: queue, english: true);
      expect(find.text('Starts 01:40'), findsOneWidget);
      expect(find.byTooltip('Download files'), findsNothing);
      expect(
        find.textContaining('In-app downloads are unavailable'),
        findsOneWidget,
      );
      await t.tap(find.byTooltip('Play Scene 1'));
      await t.pump();
      expect(
        playback.currentTrack?.playbackHeaders['Referer'],
        'https://japaneseasmr.com/',
      );
      protected = false;
      await t.tap(find.byTooltip('Refresh all sources'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('Download files'));
      await t.pumpAndSettle();
      expect(find.text('stream.mp3'), findsOneWidget);
      await t.tap(find.text('Download (1)'));
      await t.pumpAndSettle();
      expect(queue.queued, ['123456:JapaneseASMR/stream.mp3']);
      queue.paths[queue.keys.values.single] = '/download/stream.mp3';
      queue.emit(DownloadStatus.completed);
      await t.pumpAndSettle();
      expect(find.text('Available offline'), findsNWidgets(2));
      await t.tap(find.byTooltip('Play Scene 1'));
      await t.pump();
      expect(playback.currentTrack?.url, 'file:///download/stream.mp3');
      expect(playback.currentTrack?.sourceTrackId, 'part-1');
      expect(playback.currentTrack?.startOffset, const Duration(seconds: 100));
      expect(playback.mode, AudioTapPlaylistMode.replaceQueue);
      await show(t, work, queue: queue, english: true, active: playback.currentTrack,
          elapsed: const Duration(seconds: 17));
      // The active-track animation keeps scheduling frames.
      await t.pump(const Duration(milliseconds: 500));
      expect(find.text('Playing'), findsOneWidget);
      await t.tap(find.byIcon(Icons.bookmark_border));
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
      await t.tap(find.text('Marked'));
      await t.pump();
      await t.tap(find.text('Confirm'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
      await t.pump();
      expect(find.byTooltip('Mark · Marked'), findsOneWidget);
      final saved = queue.tasks.single.toJson();
      expect(saved['chapters'].toString(), isNot(contains('https://')));
      queue.tasks = [DownloadTask.fromJson(saved)];
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
      a.tracks = () async => throw const SocketException('offline');
      final reopened = _Playback();
      await show(t, work, playback: reopened, queue: queue);
      await t.pumpAndSettle();
      expect(find.text('Mulai 01:40'), findsOneWidget);
      expect(find.byTooltip('Mark · Ditandai'), findsOneWidget);
      await t.tap(find.text('Lanjutkan mendengarkan\nScene 1 · 00:17'));
      await t.pumpAndSettle();
      expect(reopened.currentTrack?.sourceTrackId, 'part-1');
      expect(reopened.position, const Duration(seconds: 17));
      await t.tap(find.text('Scene 1'));
      await t.pumpAndSettle();
      expect(reopened.currentTrack?.url, 'file:///download/stream.mp3');
      expect(reopened.currentTrack?.sourceTrackId, 'part-1');
      expect(reopened.currentTrack?.startOffset, const Duration(seconds: 100));
      expect(queue.queued, hasLength(1));
    },
  );

  testWidgets(
    'a download-only visit cannot inherit audio or change the preferred mirror',
    (t) async {
      registry.clear();
      a = Adapter(UnifiedSourceKind.eroVoice);
      register(work, [second, a.kind]);
      await UnifiedSourcePreferences.savePreferredSource(second);
      await show(t, work);
      await choose(t, a.kind.label);
      expect(find.text('Sumber: EroVoice · Khusus unduhan'), findsOneWidget);
      expect(find.text('track JapaneseASMR'), findsNothing);
      expect(find.byIcon(Icons.play_arrow), findsNothing);
      expect(await UnifiedSourcePreferences.loadPreferredSource(), second);
      await choose(t, second.label);
      expect(find.text('track JapaneseASMR'), findsOneWidget);
      expect(find.text('track EroVoice'), findsNothing);
    },
  );

  testWidgets(
    'direct files support subset, all, progress, retry and offline previews',
    (t) async {
      only(UnifiedSourceKind.hentaiAsmr);
      final queue = _Queue();
      addTearDown(queue.changes.close);
      final text = File('${dir.path}/readme.txt');
      final image = File('${dir.path}/extra.png');
      await t.runAsync(() async {
        await text.writeAsString('Bonus notes');
        await image.writeAsBytes(
          base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
          ),
        );
      });
      a.tracks = () async => [
        direct('one.mp3'),
        direct('readme.txt', type: 'text'),
        direct('extra.png', type: 'image'),
        direct('playlist.m3u8'),
        {
          ...direct('unsafe.mp3'),
          'mediaStreamUrl': 'https://media.invalid/unsafe.mp3?token=bad',
        },
        {
          ...direct('protected.mp3'),
          'headers': {'Cookie': 'example'},
        },
      ];
      final routes = _PreviewRoutes();
      await show(t, work, queue: queue, routes: routes);
      expect(find.text('Belum diunduh'), findsNWidgets(3));
      await t.tap(find.byTooltip('Unduh file'));
      await t.pumpAndSettle();
      expect(find.byType(CheckboxListTile), findsNWidgets(4));
      await t.tap(find.text('Pilih Semua'));
      await t.pump();
      await t.tap(find.widgetWithText(CheckboxListTile, 'one.mp3'));
      await t.pump();
      await t.tap(find.text('Unduh (1)'));
      await t.pumpAndSettle();
      expect(queue.queued, ['123456:HentaiASMR/one.mp3']);
      await t.tap(find.byTooltip('Unduh file'));
      await t.pumpAndSettle();
      await t.tap(find.text('Unduh (3)'));
      await t.pumpAndSettle();
      expect(queue.queued.length, 4);
      queue.paths[queue.keys['HentaiASMR/readme.txt']!] = text.path;
      queue.paths[queue.keys['HentaiASMR/extra.png']!] = image.path;
      queue.emit(DownloadStatus.downloading);
      await t.pumpAndSettle();
      expect(find.text('Mengunduh · 25%'), findsNWidgets(2));
      queue.emit(DownloadStatus.failed);
      await t.pumpAndSettle();
      await t.tap(find.text('Coba unduh lagi').first);
      await t.pumpAndSettle();
      expect(queue.queued.last, endsWith('HentaiASMR/readme.txt'));
      queue.emit(DownloadStatus.completed);
      await t.pumpAndSettle();
      expect(find.text('Tersedia offline'), findsNWidgets(2));
      for (final file in ['readme.txt', 'extra.png']) {
        final button = find.descendant(
          of: find.widgetWithText(Row, file),
          matching: find.byType(IconButton),
        );
        final open = t.widget<IconButton>(button).onPressed!;
        await t.runAsync(() async {
          routes.nextDialog = Completer<void>();
          open();
          await routes.nextDialog!.future.timeout(const Duration(seconds: 5));
        });
        await t.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        if (file == 'readme.txt') {
          expect(find.text('Bonus notes'), findsOneWidget);
        } else {
          expect(find.byType(InteractiveViewer), findsOneWidget);
        }
        await t.tap(find.byType(CloseButton));
        await t.pumpAndSettle();
      }
    },
  );

  testWidgets('RJ01697569 feed mirrors reach Resource Files when the permalink has no links', (t) async {
    final dio = Dio();
    var feed = eroFeed();
    dio.interceptors.add(InterceptorsWrapper(onRequest: (r, h) {
      final body = r.uri.path == '/feeds/posts/default'
          ? feed
          : '<html><title>Content Warning</title><body>Blogger</body></html>';
      h.resolve(Response<String>(requestOptions: r, statusCode: 200, data: body));
    }));
    final adapter = EroVoiceSourceAdapter(dio: dio);
    registry.clear();
    final sources = Sources(adapters: [adapter], registry: registry);
    final result = await t.runAsync(() => sources.search(keyword: 'RJ01697569', page: 1, pageSize: 40));
    final queue = _Queue();
    await show(t, result!.works.single, adapter: adapter, queue: queue);
    await t.pumpAndSettle();
    for (final label in ['TeraBox', 'MEGA', 'Pixeldrain', 'MediaFire', 'ReSharer']) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.textContaining('Tautan yang sama'), findsNWidgets(2));
    expect(find.text('File unduhan belum dapat dibaca otomatis.'), findsNothing);
    expect(find.byIcon(Icons.play_arrow), findsNothing);
    expect(find.byIcon(Icons.download_outlined), findsNothing);
    feed = eroFeed(links: '');
    await t.tap(find.byTooltip('Refresh semua sumber'));
    await t.pumpAndSettle();
    expect(find.textContaining('Halaman iklan'), findsNothing);
    expect(find.text('File unduhan belum dapat dibaca otomatis.'), findsOneWidget);
    expect(queue.tasks, isEmpty);
  });

  testWidgets('EroVoice does not keep ad links during refresh, failure or picker cancellation', (t) async {
    only(UnifiedSourceKind.eroVoice);
    final picker = _CancelPicker();
    FilePicker.platform = picker;
    final queue = _Queue();
    a.tracks = () async => [
      for (final label in ['MediaFire', 'Pixeldrain'])
        {'type': 'downloadPage', 'title': label, 'pageUrl': 'https://ouo.io/same'},
    ];
    await show(t, work, queue: queue);
    expect(find.text('Halaman iklan · ouo.io'), findsNWidgets(2));
    expect(find.byIcon(Icons.arrow_outward), findsNWidgets(2));
    expect(find.textContaining('Tautan yang sama'), findsNWidgets(2));
    expect(find.textContaining('tombol unduh palsu'), findsOneWidget);
    expect(find.text('File unduhan belum dapat dibaca otomatis.'), findsNothing);
    expect(find.byIcon(Icons.play_arrow), findsNothing);
    expect(find.byIcon(Icons.download_outlined), findsNothing);
    await t.tap(find.text('Pilih file hasil unduhan'));
    await t.pumpAndSettle();
    expect(picker.calls, 1);
    expect(queue.tasks, isEmpty);
    final response = Completer<List<dynamic>>();
    a.tracks = () => response.future;
    await t.tap(find.byTooltip('Refresh semua sumber'));
    await t.pump();
    expect(find.textContaining('Halaman iklan'), findsNothing);
    response.completeError(const FormatException());
    await t.pumpAndSettle();
    expect(find.textContaining('Halaman iklan'), findsNothing);
    expect(find.text('Pilih file hasil unduhan'), findsOneWidget);
  });

  testWidgets('EroVoice large dark host cards announce shared links and return to the same work', (t) async {
    only(UnifiedSourceKind.eroVoice);
    a.tracks = () async => [
      for (final label in ['MediaFire', 'Pixeldrain'])
        {'type': 'downloadPage', 'title': label, 'pageUrl': 'https://ouo.press/shared'},
    ];
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform_views, (call) async {
      if (call.method == 'create') return 1;
      if (call.method == 'resize') return call.arguments;
      return null;
    });
    await show(t, work, narrow: true, english: true, queue: _Queue());
    for (final label in ['MediaFire', 'Pixeldrain']) {
      expect(find.bySemanticsLabel('$label, Ad page · ouo.press, Shared link'), findsOneWidget);
    }
    expect(find.textContaining('fake download'), findsOneWidget);
    await t.tap(find.byIcon(Icons.arrow_outward).first);
    await t.pumpAndSettle();
    await t.tap(find.text('Try another host'));
    await t.pumpAndSettle();
    expect(find.text('Pixeldrain'), findsOneWidget);
    expect(find.text('Ad page · ouo.press'), findsNWidgets(2));
    expect(t.takeException(), isNull);
  });

  testWidgets('Safe mode revokes page access for this site only and keeps errors per script', (t) async {
    only(UnifiedSourceKind.eroVoice);
    a.tracks = () async => [
      {'type': 'downloadPage', 'title': 'MEGA', 'pageUrl': 'https://ouo.press/fixture'},
    ];
    final messenger = t.binding.defaultBinaryMessenger;
    late MethodChannel channel;
    final updates = <List>[];
    // Even if the private store is unavailable, the live tab must lose access.
    messenger.setMockMethodCallHandler(const MethodChannel('hiraukan/download-tools'), (_) async => null);
    messenger.setMockMethodCallHandler(SystemChannels.platform_views, (call) async {
      if (call.method == 'create') {
        channel = MethodChannel('hiraukan/download-page/${call.arguments['id']}');
        messenger.setMockMethodCallHandler(channel, (method) async {
          if (method.method == 'scripts') updates.add(method.arguments['scripts']);
          return true;
        });
        return 1;
      }
      return call.method == 'resize' ? call.arguments : null;
    });
    await show(t, work, queue: _Queue());
    await t.tap(find.text('MEGA'));
    await t.pumpAndSettle();
    await t.tap(find.byType(PopupMenuButton<String>));
    await t.pumpAndSettle();
    await t.tap(find.text('Script pengguna'));
    await t.pumpAndSettle();
    final scripts = t.widget<UserScriptsScreen>(find.byType(UserScriptsScreen)).scripts;
    for (final name in ['First', 'Second']) {
      scripts.add(UserScript.parse('''// ==UserScript==
// @name $name
// @match *://*/*
// @grant unsafeWindow
// ==/UserScript==
void unsafeWindow;
''')
        ..selected.addAll(['ouo.press', 'files.test'])
        ..enabled = true);
    }
    Navigator.of(t.element(find.byType(UserScriptsScreen))).pop();
    await t.pumpAndSettle();
    expect(find.byType(UserScriptsScreen), findsNothing);
    expect(updates.single, hasLength(2));
    await messenger.handlePlatformMessage(channel.name,
        channel.codec.encodeMethodCall(MethodCall('scriptError', [scripts.first.key, 'run'])), null);
    await t.pumpAndSettle();
    expect(scripts.map((s) => s.lastError), ['run', null]);
    await t.tap(find.text('2 script aktif · Mode aman di situs ini'));
    await t.pumpAndSettle();
    expect(find.text('0 script aktif'), findsOneWidget);
    expect(updates.last.map((rule) => rule['hosts']), [['files.test'], ['files.test']]);
    final restored = UserScript.restore(jsonEncode(scripts));
    expect(restored.map((s) => s.lastError), ['run', null]);
    expect(restored.every((s) => s.enabled && s.muted.contains('ouo.press')), isTrue);
  });

  testWidgets('Only a confirmed browser event queues a file for the original work', (t) async {
    only(UnifiedSourceKind.eroVoice);
    const page = 'https://ouo.press/original';
    const url = 'https://files.test/get?sig=private';
    final queue = _Queue();
    a.tracks = () async => [
      {'type': 'downloadPage', 'title': 'MEGA', 'pageUrl': page},
    ];
    final messenger = t.binding.defaultBinaryMessenger;
    late MethodChannel channel;
    final actions = <MethodCall>[];
    var current = 'https://pixeldrain.com/u/demo?session=private#token';
    messenger.setMockMethodCallHandler(SystemChannels.platform_views, (call) async {
      if (call.method == 'create') {
        channel = MethodChannel('hiraukan/download-page/${call.arguments['id']}');
        messenger.setMockMethodCallHandler(channel, (method) async {
          actions.add(method);
          if (method.method == 'current') return current;
          return true;
        });
        return 1;
      }
      if (call.method == 'resize') return call.arguments;
      return null;
    });
    void fire(String event, Object? args) {
      unawaited(messenger.handlePlatformMessage(channel.name,
          channel.codec.encodeMethodCall(MethodCall(event, args)), null));
    }
    final vpn = VpnController.instance;
    final prior = vpn.phase;
    addTearDown(() => vpn.phase = prior);
    vpn.phase = VpnPhase.connected;
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await show(t, work, queue: queue, narrow: true);
    await t.tap(find.text('MEGA'));
    await t.pumpAndSettle();
    expect(actions.single.arguments, {'url': page, 'scripts': isEmpty});
    expect(find.textContaining('rute belum dikonfirmasi'), findsOneWidget);
    fire('network', 'outside');
    await t.pump();
    expect(find.textContaining('Browser: jaringan biasa'), findsOneWidget);
    expect(find.textContaining('VPN Hiraukan: tersambung'), findsOneWidget);
    expect(find.text('Buka di browser lain'), findsOneWidget);
    const filterLabel = 'Blokir iklan di browser unduhan';
    Future<void> toggleFilter({required bool checked}) async {
      await t.tap(find.byType(PopupMenuButton<String>));
      await t.pumpAndSettle();
      final option = find.widgetWithText(CheckedPopupMenuItem<String>, filterLabel);
      expect(t.widget<CheckedPopupMenuItem<String>>(option).checked, checked);
      expect(find.textContaining('Mengurangi iklan pihak ketiga.'), findsOneWidget);
      await t.tap(find.text(filterLabel));
      await t.pumpAndSettle();
    }
    await toggleFilter(checked: false);
    expect(actions.last.arguments, {'host': 'ouo.press', 'enabled': true});
    fire('host', 'files.test');
    fire('blocked', null);
    await t.pumpAndSettle();
    expect(find.text('files.test'), findsOneWidget);
    expect(find.textContaining('diblokir'), findsOneWidget);
    await toggleFilter(checked: false);
    expect(actions.last.arguments, {'host': 'files.test', 'enabled': true});
    await toggleFilter(checked: true);
    expect(actions.last.arguments, {'host': 'files.test', 'enabled': false});
    expect(find.text('Muat ulang halaman untuk menerapkan setelan iklan.'), findsOneWidget);
    fire('host', 'ouo.press');
    await t.pump();
    await toggleFilter(checked: true);
    expect(actions.last.arguments, {'host': 'ouo.press', 'enabled': false});
    expect(actions.map((m) => m.method), ['open', 'adFilter', 'adFilter', 'adFilter', 'adFilter']);
    expect(find.textContaining('Browser: jaringan biasa'), findsOneWidget);
    fire('download', [url, 'Album.zip', 1024]);
    fire('download', [url, 'Unwanted.zip', 1024]);
    await t.pumpAndSettle();
    expect(find.textContaining('Album.zip'), findsOneWidget);
    expect(find.textContaining('Unwanted.zip'), findsNothing);
    expect(find.textContaining('sig='), findsNothing);
    await t.tap(find.text('Batal'));
    await t.pumpAndSettle();
    expect(queue.confirmed, isEmpty);
    const pixeldrain = 'https://pixeldrain.com/api/file/example?download';
    fire('download', [pixeldrain, 'RJ01746673.rar', 337 * 1024 * 1024, true]);
    await t.pumpAndSettle();
    expect(find.textContaining('pixeldrain.com'), findsNWidgets(2));
    expect(t.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value, isFalse);
    await t.ensureVisible(find.byType(CheckboxListTile));
    await t.tap(find.byType(CheckboxListTile));
    await t.pumpAndSettle();
    expect(find.textContaining('RJ01746673.rar'), findsOneWidget);
    expect(find.textContaining('337'), findsOneWidget);
    await t.ensureVisible(find.text('Unduh'));
    await t.tap(find.text('Unduh'));
    await t.pumpAndSettle();
    expect(queue.confirmed, [(work.id, 'RJ01746673.rar', pixeldrain, 337 * 1024 * 1024)]);
    expect(queue.approved?.name, channel.name);
    await t.tap(find.byTooltip('Muat ulang'));
    await t.pump();
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = call.arguments['text'] as String;
      return null;
    });
    await t.tap(find.byType(PopupMenuButton<String>));
    await t.pumpAndSettle();
    await t.tap(find.text('Salin tautan'));
    await t.pumpAndSettle();
    expect(copied, isNull);
    await t.tap(find.text('Salin'));
    await t.pumpAndSettle();
    expect(copied, 'https://pixeldrain.com/u/demo');
    current = 'https://files.test/token/secret';
    await t.tap(find.byType(PopupMenuButton<String>));
    await t.pumpAndSettle();
    await t.tap(find.text('Salin tautan'));
    await t.pumpAndSettle();
    expect(copied, 'https://pixeldrain.com/u/demo');
    expect(find.textContaining('tidak dapat disalin'), findsOneWidget);
    await t.tap(find.byType(PopupMenuButton<String>));
    await t.pumpAndSettle();
    await t.tap(find.text('Maju'));
    await t.pumpAndSettle();
    await t.tap(find.byType(PopupMenuButton<String>));
    await t.pumpAndSettle();
    await t.tap(find.text('Hapus sesi browser'));
    await t.pumpAndSettle();
    expect(actions.skip(5).map((m) => m.method), ['reload', 'current', 'current', 'forward', 'clear']);
    expect(find.byType(AndroidView), findsNothing);
    expect(vpn.phase, VpnPhase.connected);
  });

  testWidgets('EroVoice remains download-only when files are unreadable and on retry', (t) async {
    only(UnifiedSourceKind.eroVoice);
    a.tracks = () async => [];
    await show(t, work);
    expect(find.text('Resource Files · Khusus unduhan'), findsOneWidget);
    expect(find.text('File unduhan belum dapat dibaca otomatis.'), findsOneWidget);
    expect(find.byTooltip('Buka EroVoice'), findsOneWidget);
    expect(find.text('Buka EroVoice'), findsOneWidget);
    expect(find.byTooltip('Lihat file unduhan'), findsOneWidget);
    expect(find.byIcon(Icons.download_outlined), findsNothing);
    await t.tap(find.byTooltip('Lihat file unduhan'));
    await t.pumpAndSettle();
    expect(find.byType(CheckboxListTile), findsNothing);
    expect(find.text('Download'), findsNothing);
    expect(find.byTooltip('Unduh file'), findsNothing);
    a.tracks = () async => [direct('voice.mp3')];
    await t.tap(find.text('Coba lagi'));
    await t.pumpAndSettle();
    expect(find.byTooltip('Unduh file'), findsOneWidget);
    expect(find.text('voice.mp3'), findsOneWidget);
    expect(find.byIcon(Icons.play_arrow), findsNothing);
    await t.tap(find.byIcon(Icons.bookmark_border));
    await t.pumpAndSettle();
    await t.tap(find.text('Ditandai'));
    await t.pump();
    await t.tap(find.text('Konfirmasi'));
    await t.pumpAndSettle();
    expect(find.byTooltip('Mark · Ditandai'), findsOneWidget);
  });

  testWidgets('EroVoice shows verified credits and queues a subset or all without playback', (
    t,
  ) async {
    registry.clear();
    registry.register(
      const UnifiedWorkBundle(work: work, canonicalKey: 'id:RJ123456', sources: [eroRef]),
    );
    final q = _Queue();
    await show(
      t,
      work,
      adapter: EroVoiceSourceAdapter(dio: fixtureClient(eroPage)),
      queue: q,
    );
    await t.pumpAndSettle();
    expect(find.byType(BackButton), findsOneWidget);
    expect(find.byType(AspectRatio), findsWidgets);
    for (final label in [
      'RJ123456',
      'Evening garden',
      'Sumber: EroVoice · Khusus unduhan',
      'Tidak bisa diputar langsung dari EroVoice.',
      'Tanggal rilis: 2026-09-02',
      'Genre / Tag (2)',
      'Deskripsi',
      'Rain.mp3',
      'Garden.zip',
      'MP3 · 2.0 KB',
      'ZIP · 4 MB',
      'Favorit',
      'Beri rating',
      'Koleksi',
    ]) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.textContaining('Rating R18'), findsOneWidget);
    expect(find.textContaining('Circle: North Studio'), findsOneWidget);
    expect(find.textContaining('Pengisi suara: Nara'), findsOneWidget);
    expect(find.byTooltip('Terjemahkan nama folder dan file'), findsOneWidget);
    expect(find.text('Belum diunduh'), findsNWidgets(2));
    expect(find.text('Dengarkan'), findsNothing);
    expect(find.text('Unduh'), findsOneWidget);
    expect(find.byIcon(Icons.play_arrow), findsNothing);
    expect(
      t.getTopLeft(find.text('Favorit')).dy,
      lessThan(t.getTopLeft(find.text('Garden.zip')).dy),
    );
    expect(
      t.getTopLeft(find.byTooltip('Unduh file')).dx,
      lessThan(t.getTopLeft(find.byIcon(Icons.more_vert)).dx),
    );
    await t.tap(find.text('Unduh'));
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(CheckboxListTile, 'Garden.zip'));
    await t.pump();
    await t.tap(find.text('Unduh (1)'));
    await t.pumpAndSettle();
    expect(q.urls.single, endsWith('Rain.mp3?sig=old'));
    await t.tap(find.byTooltip('Unduh file'));
    await t.pumpAndSettle();
    await t.tap(find.text('Unduh (2)'));
    await t.pumpAndSettle();
    expect(q.urls, hasLength(3));
    expect(q.urls.last, endsWith('Garden.zip'));
    expect(q.keys.values.toSet(), hasLength(2));
  });

  testWidgets('EroVoice follows pending, progress, retry, local resume, archive and deletion', (
    t,
  ) async {
    only(UnifiedSourceKind.eroVoice);
    final q = _Queue();
    final playback = _Playback();
    var sig = 'expired';
    a.tracks = () async => [
      {...direct('Rain.mp3'), 'mediaDownloadUrl': 'https://media.invalid/Rain.mp3?sig=$sig'},
      direct('Garden.zip', type: 'archive'),
    ];
    await show(t, work, playback: playback, queue: q);
    await t.tap(find.byTooltip('Unduh Rain.mp3'));
    await t.pumpAndSettle();
    final key = q.keys.values.single;
    q.paths[key] = '/sandbox/Rain.mp3';
    for (final (state, label) in [
      (DownloadStatus.pending, 'Menunggu'),
      (DownloadStatus.downloading, 'Mengunduh · 25%'),
      (DownloadStatus.paused, 'Lanjutkan unduhan'),
      (DownloadStatus.failed, 'Coba unduh lagi'),
    ]) {
      q.emit(state);
      await t.pumpAndSettle();
      expect(find.text(label), findsOneWidget);
      expect(find.byIcon(Icons.play_arrow), findsNothing);
    }
    sig = 'renewed';
    await t.tap(find.text('Coba unduh lagi'));
    await t.pumpAndSettle();
    expect(q.urls.last, endsWith('sig=renewed'));
    expect(q.keys.values.single, key);
    await t.tap(find.byTooltip('Unduh Garden.zip'));
    q.paths[q.keys.values.last] = '/sandbox/Garden.zip';
    q.emit(DownloadStatus.completed);
    await t.pumpAndSettle();
    expect(find.text('Tersedia offline'), findsNWidgets(2));
    expect(find.byTooltip('Unduh file'), findsNothing);
    expect(find.byIcon(Icons.download_outlined), findsNothing);
    await t.ensureVisible(find.text('Ekstrak audio'));
    await t.tap(find.text('Ekstrak audio'));
    await t.pumpAndSettle();
    expect(find.textContaining('Arsip tetap disimpan'), findsOneWidget);
    await t.tap(find.text('Nanti'));
    await t.pumpAndSettle();
    expect(find.text('Tersedia offline'), findsNWidgets(2));
    expect(find.byIcon(Icons.play_arrow), findsOneWidget);
    expect(find.textContaining('Lanjutkan mendengarkan'), findsNothing);
    await t.tap(find.byTooltip('Putar file lokal Rain.mp3'));
    await t.pumpAndSettle();
    final local = playback.currentTrack!;
    expect(
      (local.hash, local.url, local.sourceKey),
      (key, 'file:///sandbox/Rain.mp3', 'ero_voice'),
    );
    expect(local.playbackHeaders, isEmpty);
    await TrackPlaybackProgressStore.instance.save(
      local,
      const Duration(seconds: 16),
      duration: const Duration(seconds: 64),
    );
    await t.pumpAndSettle();
    expect(find.textContaining('Rain.mp3 · 00:16'), findsOneWidget);
    await t.tap(find.textContaining('Lanjutkan mendengarkan'));
    await t.pumpAndSettle();
    expect(playback.position, const Duration(seconds: 16));
    a.tracks = () async => [];
    await t.tap(find.byTooltip('Refresh semua sumber'));
    await t.pumpAndSettle();
    expect(find.byIcon(Icons.play_arrow), findsNWidgets(2));
    expect(find.text('Buka EroVoice'), findsOneWidget);
    q.paths.remove(key);
    q.emit(DownloadStatus.completed);
    await t.pumpAndSettle();
    expect(find.byIcon(Icons.play_arrow), findsNothing);
    expect(find.textContaining('Lanjutkan mendengarkan'), findsNothing);
    expect(find.text('Tersedia offline'), findsOneWidget);
  });

  testWidgets('EroVoice Resource Files expands offline tracks and separate image and text bonuses', (t) async {
    only(UnifiedSourceKind.eroVoice);
    a.tracks = () async => [];
    final queue = _Queue();
    final player = _Playback();
    final routes = _PreviewRoutes();
    final text = File('${dir.path}/scenario.txt');
    final image = File('${dir.path}/art.png');
    await t.runAsync(() async {
      await text.writeAsString('Scene one');
      await image.writeAsBytes(base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='));
    });
    for (final entry in {'Main/01.mp3': '/disk/01.mp3', 'Bonus/scenario.txt': text.path, 'Bonus/art.png': image.path}.entries) {
      final hash = 'ero_voice:import:${queue.tasks.length}';
      queue.paths[hash] = entry.value;
      queue.tasks.add(DownloadTask(
        id: hash, workId: work.id, workTitle: work.title, fileName: 'EroVoice/${entry.key.split('/').last}',
        hash: hash, downloadUrl: '', resourcePath: 'Album/${entry.key}', createdAt: DateTime(2026),
        status: DownloadStatus.completed,
      ));
    }
    await show(t, work, playback: player, queue: queue, routes: routes, history: UnifiedSourceKind.eroVoice);
    expect(find.text('Pilih folder hasil ekstraksi'), findsOneWidget);
    expect(find.text('Main'), findsNothing);
    for (final folder in ['Album', 'Main']) {
      await t.tap(find.text(folder));
      await t.pumpAndSettle();
    }
    expect(find.text('scenario.txt'), findsNothing);
    await t.tap(find.byTooltip('Putar file lokal 01.mp3'));
    await t.pumpAndSettle();
    expect(player.currentTrack?.url, 'file:///disk/01.mp3');
    expect(player.currentTrack?.hash, 'ero_voice:import:0');
    expect(player.currentTrack?.workId, work.id);
    await t.tap(find.text('Main'));
    await t.pumpAndSettle();
    expect(find.text('01.mp3'), findsNothing);
    await t.tap(find.text('Bonus'));
    await t.pumpAndSettle();
    for (final name in ['art.png', 'scenario.txt']) {
      final button = find.descendant(of: find.widgetWithText(Row, name), matching: find.byType(IconButton));
      final open = t.widget<IconButton>(button).onPressed!;
      await t.runAsync(() async {
        routes.nextDialog = Completer<void>();
        open();
        await routes.nextDialog!.future.timeout(const Duration(seconds: 5));
      });
      await t.pumpAndSettle();
      expect(name == 'art.png' ? find.byType(InteractiveViewer) : find.text('Scene one'), findsOneWidget);
      await t.tap(find.byType(CloseButton));
      await t.pumpAndSettle();
    }
  });

  testWidgets('EroVoice manual view keeps local Mark and ignores late files after Automatic', (
    t,
  ) async {
    registry.clear();
    register(work, [UnifiedSourceKind.eroVoice, second]);
    a = Adapter(UnifiedSourceKind.eroVoice);
    var api = 0;
    final delayed = Completer<List<dynamic>>();
    a.tracks = () => delayed.future;
    await show(t, work, onApi: () => api++);
    expect(find.text('track JapaneseASMR'), findsOneWidget);
    await choose(t, 'EroVoice');
    expect(find.text('track JapaneseASMR'), findsNothing);
    expect(find.text('Resource Files · Khusus unduhan'), findsOneWidget);
    expect(find.byIcon(Icons.play_arrow), findsNothing);
    await t.tap(find.byIcon(Icons.bookmark_border));
    await t.pump(const Duration(seconds: 1));
    await t.pump(const Duration(seconds: 1));
    await t.tap(find.text('Ditunda'));
    await t.pump();
    await t.tap(find.text('Konfirmasi'));
    await t.pump(const Duration(seconds: 1));
    await t.pump(const Duration(seconds: 1));
    await choose(t, 'Otomatis');
    delayed.complete([direct('old.mp3')]);
    await t.pumpAndSettle();
    expect(find.text('track JapaneseASMR'), findsOneWidget);
    expect(find.text('old.mp3'), findsNothing);
    expect(find.byTooltip('Mark · Ditunda'), findsOneWidget);
    expect(api, 0);
  });

  testWidgets('EroVoice narrow dark English layout keeps long names and actions accessible', (
    t,
  ) async {
    only(UnifiedSourceKind.eroVoice);
    final name = '${'long ' * 12}rain.mp3';
    a.detail = () async => work.copyWith(title: 'Evening garden ' * 6);
    a.tracks = () async => [direct(name)];
    await show(t, work, narrow: true, english: true);
    expect(find.text('Resource Files · Download only'), findsOneWidget);
    expect(find.text('Not downloaded'), findsOneWidget);
    expect(find.text(name), findsOneWidget);
    expect(find.textContaining('Rating R18'), findsNothing);
    expect(find.text('Description'), findsNothing);
    expect(find.byTooltip('Download $name'), findsOneWidget);
    await t.tap(find.byTooltip('Download files'));
    await t.pumpAndSettle();
    expect(find.text('Download (1)'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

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
    expect(find.text('Pilih sumber lain'), findsOneWidget);
    expect(find.text('Otomatis'), findsOneWidget);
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
    expect(find.text('Sumber: Otomatis · JapaneseASMR'), findsOneWidget);
    expect(find.text('detail JapaneseASMR'), findsOneWidget);
    expect(find.text('detail ASMR.one'), findsNothing);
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
      expect(find.text('Sumber: Otomatis · ASMR.one'), findsOneWidget);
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
  test(
    'automatic fallback cannot borrow the account cover or another source’s credits',
    () async {
      a.tracks = () async => [];
      final resolved = await service.resolveTracks(
        work.copyWith(name: 'Primary circle', sourceUrl: '$host/primary'),
        host: host,
        token: 'session-fixture',
      );
      final track = resolved.tracks.single;
      expect(resolved.source.source, second);
      expect(track.artworkUrl, isNull);
      expect(track.artist, isNull);
      expect(track.album, work.sourceId);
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
