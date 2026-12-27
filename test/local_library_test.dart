import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:kikoeru_flutter/l10n/app_localizations.dart';
import 'package:kikoeru_flutter/src/models/audio_track.dart';
import 'package:kikoeru_flutter/src/models/download_task.dart';
import 'package:kikoeru_flutter/src/models/history_record.dart';
import 'package:kikoeru_flutter/src/models/local_collection.dart';
import 'package:kikoeru_flutter/src/models/local_work_mark.dart';
import 'package:kikoeru_flutter/src/models/work.dart';
import 'package:kikoeru_flutter/src/providers/auth_provider.dart';
import 'package:kikoeru_flutter/src/providers/library_display_provider.dart';
import 'package:kikoeru_flutter/src/providers/local_library_provider.dart';
import 'package:kikoeru_flutter/src/providers/subtitle_library_provider.dart';
import 'package:kikoeru_flutter/src/screens/library_screen.dart';
import 'package:kikoeru_flutter/src/screens/local_library.dart';
import 'package:kikoeru_flutter/src/screens/my_screen.dart';
import 'package:kikoeru_flutter/src/screens/settings_hub_screen.dart';
import 'package:kikoeru_flutter/src/services/kikoeru_api_service.dart' hide kikoeruApiServiceProvider;
import 'package:kikoeru_flutter/src/services/local_collection_service.dart';
import 'package:kikoeru_flutter/src/services/local_work_mark_service.dart';
import 'package:kikoeru_flutter/src/services/storage_service.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_models.dart';
import 'package:kikoeru_flutter/src/widgets/enhanced_work_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Api extends KikoeruApiService {
  int calls = 0;
  @override
  Future<Map<String, dynamic>> getMyReviews({
    int page = 1,
    int pageSize = 20,
    String? filter,
    String order = 'updated_at',
    String sort = 'desc',
  }) async {
    calls++;
    return {
      'works': [],
      'pagination': {'totalCount': 0},
    };
  }
}

class _Subtitles extends SubtitleLibraryNotifier {
  @override
  Future<void> refresh() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  final marks = LocalWorkMarkService.instance;
  final folders = LocalCollectionService.instance;
  final now = DateTime.utc(2026, 12, 22);
  const local = Work(
    id: 12345,
    sourceId: 'RJ012345',
    title: 'Rain',
    name: 'Circle A',
    sourceUrl: 'https://japaneseasmr.com/12345',
    tags: [Tag(id: 1, name: 'Whisper')],
    vas: [Va(id: 'a', name: 'Aya')],
  );
  const mirror = Work(
    id: 12345,
    sourceId: 'RJ00012345',
    title: 'Rain',
    sourceUrl: 'https://asmr.one/work/12345',
  );
  const other = Work(id: 93, title: 'Apple');
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    tmp = await Directory.systemTemp.createTemp('library_test_');
    Hive.init(tmp.path);
    await StorageService.init();
  });
  setUp(() async {
    await (await StorageService.getPrefs()).clear();
  });
  tearDownAll(() async {
    await Hive.close();
    await tmp.delete(recursive: true);
  });

  test('local marks retain favorite date, verified mirrors and independent filters', () async {
    var saved = await marks.setFavorite([], local, true);
    final added = saved.single.favoritedAt;
    saved = await marks.setRating(saved, local, 4);
    final folder = LocalCollection(id: 'a', name: 'Shelf', createdAt: now, updatedAt: now, works: [mirror]);
    for (final status in LocalMarkStatus.values) {
      saved = await marks.setStatus(saved, local, status);
      final item = libraryEntries(await marks.load(), [folder], [], []).single;
      expect(item.mark!.favoritedAt, added);
      expect(item.belongs(LibraryTab.favorites), isTrue);
      expect(item.belongs(LibraryTab.collections, folder: 'a'), isTrue);
      expect(item.sources, {UnifiedSourceKind.japaneseAsmr, UnifiedSourceKind.asmrOne});
      for (final term in ['rain', 'RJ012345', 'CIRCLE', 'aya', 'WHISPER']) {
        expect(
          item.matches(query: term, status: status, rating: 4, source: UnifiedSourceKind.asmrOne),
          isTrue,
        );
      }
      expect(item.matches(unfinished: true), status != LocalMarkStatus.listened);
      expect(item.matches(rating: 3), isFalse);
      expect(item.matches(source: UnifiedSourceKind.eroVoice), isFalse);
      expect(item.matches(offline: true), isFalse);
    }
    expect(
      libraryEntries(
        [],
        [
          folder.copyWith(
            works: [
              const Work(id: 1, title: 'Same', sourceUrl: 'https://asmr.one/work/1'),
              const Work(id: 1, title: 'Same', sourceUrl: 'https://japaneseasmr.com/1'),
              const Work(id: 1, title: 'Same', sourceUrl: 'https://old.example/a'),
              const Work(id: 1, title: 'Same', sourceUrl: 'https://other.example/b'),
            ],
          ),
        ],
        [],
        [],
      ),
      hasLength(4),
    );
  });

  test('extension files without permalinks retain their origin across favorites and folders', () async {
    const bare = Work(id: 12345, title: 'Saved');
    final task = DownloadTask(
      id: 'a',
      workId: bare.id,
      workTitle: bare.title,
      hash: 'ero_voice:browser:a',
      fileName: 'a.mp3',
      downloadUrl: '',
      createdAt: now,
      status: DownloadStatus.completed,
    );
    final file = LibraryDownload(bare, task, UnifiedSourceKind.eroVoice)..offline = true;
    final work = libraryEntries([], [], [], [file]).single.work;
    final folder = await folders.create([], 'Offline');
    await folders.addWork([folder], folder.id, work);
    final saved = await marks.setFavorite([], work, true);
    await marks.setRating(saved, bare, 3);
    final rows = libraryEntries(await marks.load(), await folders.load(), [], [file]);
    expect(rows, hasLength(2));
    final entry = rows.singleWhere((e) => e.belongs(LibraryTab.favorites));
    expect(entry.sources, {UnifiedSourceKind.eroVoice});
    expect(entry.audio, file);
    expect(entry.belongs(LibraryTab.collections, folder: folder.id), isTrue);
    expect(entry.mark!.rating, isNull);
    await marks.setFavorite(await marks.load(), entry.work, false);
    expect((await marks.load()).single.rating, 3);
    expect(libraryEntries([], await folders.load(), [], [file]).single.audio, file);
  });

  test('moves one snapshot in one save and refuses stale destinations', () async {
    final a = await folders.create([], 'A');
    final b = await folders.create([a], 'B');
    final before = await folders.addWork([a, b], a.id, local);
    await expectLater(folders.moveWork(before, a.id, 'missing', local), throwsStateError);
    expect((await folders.load()).first.works.single, local);
    await folders.moveWork(before, a.id, b.id, mirror);
    final moved = await folders.load();
    expect(moved.first.works, isEmpty);
    expect(moved.last.works.single, local);
  });

  test('sorts independently and does not invent progress or offline audio', () async {
    final task = DownloadTask(
      id: '1',
      workId: local.id,
      workTitle: local.title,
      downloadUrl: '',
      fileName: 'audio.mp3',
      createdAt: now,
      status: DownloadStatus.completed,
    );
    final download = LibraryDownload(local, task, UnifiedSourceKind.japaneseAsmr);
    final first = LocalWorkMark(key: 'a', work: local, isFavorite: true, updatedAt: now, rating: 4);
    final second = LocalWorkMark(
      key: 'b',
      work: other,
      isFavorite: true,
      updatedAt: now.add(const Duration(days: 1)),
      rating: 1,
    );
    final rows = libraryEntries(
      [first, second],
      [],
      [
        HistoryRecord(
          work: local,
          lastPlayedTime: now,
          lastPositionMs: 1234,
          lastTrack: const AudioTrack(id: 't', title: 'track', url: '', workId: 12345),
        ),
        HistoryRecord(work: other, lastPlayedTime: now.subtract(const Duration(days: 1))),
      ],
      [download],
    );
    expect(rows.first.matches(offline: true), isFalse);
    expect(rows.first.canResume, isTrue);
    expect(rows.last.canResume, isFalse);
    download.bytes = 123;
    download.offline = true;
    expect(rows.first.matches(offline: true), isTrue);
    final bare = LibraryDownload(Work(id: local.id, title: 'Saved'), task, UnifiedSourceKind.japaneseAsmr)
      ..offline = true;
    expect(libraryEntries([first], [], [], [bare]).single.audio, bare);
    final unrelated = LibraryDownload(bare.work, task, UnifiedSourceKind.eroVoice);
    expect(libraryEntries([first], [], [], [unrelated]), hasLength(2));
    for (final order in LibraryOrder.values) {
      rows.sort((a, b) => a.compare(b, order, LibraryTab.favorites, null));
      expect(rows.first.work, [LibraryOrder.added, LibraryOrder.title].contains(order) ? other : local);
    }
  });

  testWidgets('Indonesian appearance settings persist across scopes', (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          locale: Locale('id'),
          supportedLocales: S.supportedLocales,
          localizationsDelegates: S.localizationsDelegates,
          home: SettingsHubScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    for (final (title, option) in [
      ('Gaya pemilih Koleksi', 'Dua rak'),
      ('Mode tampilan karya lokal', 'Daftar'),
      ('Tag karya lokal', 'Tampilkan semua'),
    ]) {
      await tester.scrollUntilVisible(find.text(title), 250, scrollable: find.byType(Scrollable).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text(title));
      await tester.pumpAndSettle();
      await tester.tap(find.text(option).last);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(const SizedBox());
    final restored = ProviderContainer();
    addTearDown(restored.dispose);
    expect(restored.read(librarySelectorProvider), LibrarySelector.shelves);
    expect(restored.read(libraryLayoutProvider), LibraryLayout.list);
    expect(restored.read(libraryTagsProvider), LibraryTags.expanded);
  });

  testWidgets('local first, four styles and layouts, online shell and restored selection', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final api = _Api();
    final container = ProviderContainer(
      overrides: [
        libraryHistoryProvider.overrideWith((_) async => []),
        libraryDownloadsProvider.overrideWith((_) => Stream.value([])),
        kikoeruApiServiceProvider.overrideWithValue(api),
        subtitleLibraryProvider.overrideWith((_) => _Subtitles()),
      ],
    );
    addTearDown(container.dispose);
    var browsed = false;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('id'),
          supportedLocales: S.supportedLocales,
          localizationsDelegates: S.localizationsDelegates,
          theme: ThemeData(colorSchemeSeed: Colors.teal, brightness: Brightness.dark),
          home: LibraryScreen(onBrowse: () => browsed = true),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(api.calls, 0);
    expect(find.byType(LocalLibrary), findsOneWidget);
    await tester.tap(find.text('Jelajah'));
    expect(browsed, isTrue);
    for (final style in LibrarySelector.values) {
      container.read(librarySelectorProvider.notifier).select(style);
      await tester.pumpAndSettle();
      expect(find.text('Lokal'), findsOneWidget);
      expect(find.text('ASMR.one'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
    for (final layout in LibraryLayout.values) {
      expect(container.read(libraryLayoutProvider), layout);
      await tester.tap(find.byIcon(layout.icon));
      await tester.pumpAndSettle();
    }
    expect(container.read(libraryLayoutProvider), LibraryLayout.large);
    await tester.tap(find.text('ASMR.one'));
    await tester.pumpAndSettle();
    expect(find.byType(MyScreen), findsOneWidget);
    expect(find.byType(LocalLibrary), findsNothing);
    expect(api.calls, 1);
    final restored = ProviderContainer();
    addTearDown(restored.dispose);
    expect(restored.read(libraryRegionProvider), LibraryRegion.online);
    expect(restored.read(librarySelectorProvider), LibrarySelector.doors);
    await tester.tap(find.text('Lokal'));
    await tester.pumpAndSettle();
    expect(find.byType(MyScreen), findsNothing);
  });

  testWidgets('stored work uses the shared card and only local actions', (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await marks.setFavorite([], local, true);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          libraryHistoryProvider.overrideWith((_) async => []),
          libraryDownloadsProvider.overrideWith((_) => Stream.value([])),
        ],
        child: MaterialApp(
          localizationsDelegates: S.localizationsDelegates,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.7)),
            child: child!,
          ),
          home: LibraryScreen(onBrowse: () {}),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Rain'), findsOneWidget);
    expect(find.text('JapaneseASMR'), findsOneWidget);
    expect(find.text('Continue listening'), findsNothing);
    for (final layout in LibraryLayout.values) {
      expect(find.text('Not downloaded'), findsOneWidget);
      final surface = tester.widget<WorkCardSurface>(find.byType(WorkCardSurface));
      expect(surface.list, layout == LibraryLayout.list);
      expect(surface.details == null, layout == LibraryLayout.cover);
      await tester.tap(find.byIcon(layout.icon));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
    await tester.tap(find.byTooltip('Search'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'nothing');
    await tester.pumpAndSettle();
    expect(find.byType(WorkCardSurface), findsNothing);
    await tester.enterText(find.byType(TextField), 'Aya');
    await tester.pumpAndSettle();
    expect(find.byType(WorkCardSurface), findsOneWidget);
    await tester.longPressAt(tester.getTopLeft(find.byType(WorkCardSurface)) + const Offset(24, 32));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Remove favorite'));
    await tester.tap(find.text('Remove favorite'));
    await tester.pumpAndSettle();
    expect((await marks.load()), isEmpty);
  });
}
