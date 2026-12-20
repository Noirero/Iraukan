import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kikoeru_flutter/l10n/app_localizations.dart';
import 'package:kikoeru_flutter/src/extensions/audio_extension_provider.dart';
import 'package:kikoeru_flutter/src/extensions/audio_extension_registry.dart';
import 'package:kikoeru_flutter/src/models/sort_options.dart';
import 'package:kikoeru_flutter/src/providers/auth_provider.dart';
import 'package:kikoeru_flutter/src/providers/history_provider.dart';
import 'package:kikoeru_flutter/src/providers/search_result_provider.dart';
import 'package:kikoeru_flutter/src/providers/settings_provider.dart';
import 'package:kikoeru_flutter/src/providers/subtitle_library_provider.dart';
import 'package:kikoeru_flutter/src/providers/works_provider.dart';
import 'package:kikoeru_flutter/src/screens/works_screen.dart';
import 'package:kikoeru_flutter/src/services/kikoeru_api_service.dart'
    hide kikoeruApiServiceProvider;
import 'package:kikoeru_flutter/src/sources/asmr18_source_adapter.dart';
import 'package:kikoeru_flutter/src/sources/catalog_filter.dart';
import 'package:kikoeru_flutter/src/sources/hentai_asmr_source_adapter.dart';
import 'package:kikoeru_flutter/src/sources/japanese_asmr_source_adapter.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_models.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_provider.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_registry.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Auth extends StateNotifier<AuthState> implements AuthNotifier {
  _Auth([super.initial = const AuthState()]);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _History extends StateNotifier<HistoryState> implements HistoryNotifier {
  _History() : super(const HistoryState());
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Subtitles extends SubtitleLibraryNotifier {
  @override
  Future<void> refresh() async {}
}

class _Api extends KikoeruApiService {
  final popularPages = <int>[];

  @override
  Future<Map<String, dynamic>> getPopularWorks({
    int page = 1,
    int pageSize = 20,
    String? keyword,
    int? subtitle,
    List<String>? withPlaylistStatus,
  }) async {
    popularPages.add(page);
    return {
      'works': [
        for (var i = 0; i < pageSize; i++)
          {'id': page * 1000 + i, 'title': 'Popular $i', 'age': page == 1 ? 'R18' : 'general'},
      ],
      'pagination': {'totalCount': pageSize * 2},
    };
  }

  bool fail = false;
  bool empty = false;
  final orders = <(String?, String?)>[];

  @override
  Future<Map<String, dynamic>> getWorks({
    int page = 1,
    int pageSize = 40,
    String? order,
    String? sort,
    int? subtitle,
    int? seed,
  }) async {
    if (fail) throw StateError('offline');
    orders.add((order, sort));
    return {
      'works': [
        if (!empty) {'id': 123456, 'title': 'Test'},
      ],
      'pagination': {'totalCount': empty ? 0 : 1},
    };
  }
}

ProviderContainer _home(_Api api, Dio dio, {bool japanese = false, AuthState auth = const AuthState()}) {
  final container = ProviderContainer(
    overrides: [
      authProvider.overrideWith((_) => _Auth(auth)),
      historyProvider.overrideWith((_) => _History()),
      currentUserProvider.overrideWithValue(null),
      kikoeruApiServiceProvider.overrideWithValue(api),
      subtitleLibraryProvider.overrideWith((_) => _Subtitles()),
      audioExtensionRegistryProvider.overrideWithValue(AudioExtensionRegistry([])),
      unifiedSourceServiceProvider.overrideWithValue(
        UnifiedSourceService(
          adapters: [
            if (japanese) JapaneseAsmrSourceAdapter(dio: dio) else HentaiAsmrSourceAdapter(dio: dio),
          ],
          registry: UnifiedSourceRegistry.instance,
        ),
      ),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

Future<void> _select(ProviderContainer container, HomeSourceFilter source) {
  final ready = Completer<void>();
  final listener = container.listen(worksProvider, (_, next) {
    if (next.sourceFilter == source && next.hasLoaded && !next.isLoading && !ready.isCompleted) {
      ready.complete();
    }
  });
  container.read(worksProvider.notifier).setSourceFilter(source);
  return ready.future.whenComplete(listener.close);
}

void main() {
  for (final mode in ['Newest by default', 'saved release', 'custom server fallback']) {
    testWidgets('ASMR.one requests and displays $mode', (tester) async {
      final saved = mode == 'saved release';
      final custom = mode == 'custom server fallback';
      SharedPreferences.setMockInitialValues({
        if (saved) 'default_sort_order': 'release',
        if (saved) 'default_sort_direction': 'asc',
      });
      final api = _Api()
        ..empty = true
        ..init('', custom ? 'https://custom.test' : KikoeruApiService.remoteHost);
      final container = _home(api, Dio());
      final notifier = container.read(worksProvider.notifier);
      await tester.pump();
      notifier.setSourceFilter(HomeSourceFilter.asmrOne);
      await tester.pump();
      expect(api.orders, [saved ? ('release', 'asc') : ('create_date', 'desc')]);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('default_sort_order'), saved ? 'release' : null);
      tester.view.physicalSize = const Size(540, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            locale: Locale('id'),
            localizationsDelegates: S.localizationsDelegates,
            supportedLocales: S.supportedLocales,
            home: WorksScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.sort));
      await tester.pumpAndSettle();
      final selected = find.byWidgetPredicate((w) => w is RadioListTile && w.selected);
      expect(
        find.descendant(
          of: selected,
          matching: find.text(saved || custom ? 'Tanggal Rilis' : 'Tanggal Katalog'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: selected, matching: find.text(saved ? 'Menaik' : 'Menurun')),
        findsOneWidget,
      );
      if (custom) {
        expect(find.text('Tanggal Katalog'), findsNothing);
        await tester.tap(find.text('Menaik'));
        await tester.pumpAndSettle();
        expect(api.orders, [('create_date', 'desc'), ('create_date', 'asc')]);
      } else {
        await tester.tap(find.text(saved ? 'Tanggal Katalog' : 'Tanggal Rilis'));
        await tester.pumpAndSettle();
        expect(api.orders.last, saved ? ('create_date', 'asc') : ('release', 'desc'));
      }
      expect(prefs.getString('default_sort_order'), saved ? 'release' : null);
    });
  }

  test('Changing preferences off ASMR.one cannot restore its old sort on return', () async {
    SharedPreferences.setMockInitialValues({'default_sort_order': 'release'});
    final api = _Api();
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (req, handler) {
            handler.resolve(
              Response<String>(
                requestOptions: req,
                statusCode: 200,
                data: '<a href="/RJ100000.html">Audio</a>',
              ),
            );
          },
        ),
      );
    final container = _home(api, dio);
    container.read(worksProvider);
    await Future<void>.delayed(Duration.zero);
    await _select(container, HomeSourceFilter.asmrOne);
    await _select(container, HomeSourceFilter.hentaiAsmr);
    await container
        .read(defaultSortProvider.notifier)
        .updateDefaultSort(SortOrder.createDate, SortDirection.desc);
    await _select(container, HomeSourceFilter.asmrOne);
    expect(api.orders, [('release', 'desc'), ('create_date', 'desc')]);
    expect(container.read(worksProvider).sortOption, SortOrder.createDate);
  });

  testWidgets('HentaiASMR explains a 403 and only reads public pages on request', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final requests = <RequestOptions>[];
    var deny = true;
    final dio = Dio()
      ..interceptors.add(InterceptorsWrapper(onRequest: (req, handler) {
        requests.add(req);
        final reader = req.uri.host == 'r.jina.ai';
        if (!reader && deny) {
          return handler.reject(DioException(
            requestOptions: req,
            response: Response(requestOptions: req, statusCode: 403, data: 'private text'),
          ));
        }
        final page = req.path.endsWith('/page/2') ? 2 : 1;
        final start = reader ? page * 100000 : 300000;
        final canonical = 'https://hentaiasmr.moe${page == 1 ? '' : '/page/2'}';
        handler.resolve(Response<String>(
          requestOptions: req,
          statusCode: 200,
          data: '<link rel="canonical" href="$canonical"><a class="current">$page</a>'
              '<a href="/page/2">2</a>'
              '${List.generate(40, (i) => '<a href="/RJ${start + i}.html">Work</a>').join()}',
        ));
      }));
    final container = _home(_Api(), dio);
    final notifier = container.read(worksProvider.notifier);
    await tester.pump();
    notifier.setSourceFilter(HomeSourceFilter.hentaiAsmr);
    await tester.pumpAndSettle();
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(
        locale: Locale('id'),
        localizationsDelegates: S.localizationsDelegates,
        supportedLocales: S.supportedLocales,
        home: WorksScreen(),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.textContaining('HTTP 403'), findsOneWidget);
    expect(find.textContaining('private text'), findsNothing);
    expect(requests.every((r) => r.uri.host == 'hentaiasmr.moe'), isTrue);
    await tester.ensureVisible(find.text('Coba pembaca publik (Jina)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Coba pembaca publik (Jina)'));
    await tester.pumpAndSettle();
    expect(container.read(worksProvider).works.first.sourceId, 'RJ100000');
    expect(container.read(worksProvider).loadedCount, 40);
    final next = notifier.nextPage();
    await tester.pumpAndSettle();
    await next;
    expect(container.read(worksProvider).works.first.sourceId, 'RJ200000');
    expect(container.read(worksProvider).loadedCount, 80);
    expect(requests.where((r) => r.uri.host == 'r.jina.ai').map((r) => r.uri.toString()), [
      'https://r.jina.ai/https://hentaiasmr.moe/',
      'https://r.jina.ai/https://hentaiasmr.moe/page/2',
    ]);
    deny = false;
    final fresh = notifier.refresh();
    await tester.pumpAndSettle();
    await fresh;
    expect(requests.last.uri.host, 'hentaiasmr.moe');
    expect(container.read(worksProvider).works.first.sourceId, 'RJ300000');
    expect(container.read(worksProvider).loadedCount, 40);
  });

  test('A failed HentaiASMR next page retains the last successful page for retry', () async {
    SharedPreferences.setMockInitialValues({});
    var fail = true;
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (req, handler) {
            final first = req.uri.path == '/';
            if (!first && fail) return handler.reject(DioException(requestOptions: req));
            final start = first ? 100000 : 100040;
            handler.resolve(
              Response<String>(
                requestOptions: req,
                statusCode: 200,
                data:
                    List.generate(40, (i) => '<a href="/RJ${start + i}.html">Audio</a>').join() +
                    (first ? '<a href="/page/2">Next</a>' : ''),
              ),
            );
          },
        ),
      );
    final container = _home(_Api(), dio);
    final notifier = container.read(worksProvider.notifier);
    await Future<void>.delayed(Duration.zero);
    await _select(container, HomeSourceFilter.hentaiAsmr);
    WorksState feed() => container.read(worksProvider);
    expect(feed().works, hasLength(40));
    await notifier.nextPage();
    expect(feed().currentPage, 1);
    expect(feed().works.first.sourceId, 'RJ100000');
    expect(feed().sourceHealth[UnifiedSourceKind.hentaiAsmr], UnifiedSourceHealth.degraded);
    expect(feed().loadMoreError, isNotNull);
    fail = false;
    await notifier.nextPage();
    expect(feed().currentPage, 2);
    expect(feed().works.first.sourceId, 'RJ100040');
    expect(feed().loadMoreError, isNull);
  });

  testWidgets('JapaneseASMR retries the failed site page without losing the live catalog', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final paths = <String>[];
    var blocked = true;
    final dio = Dio()
      ..interceptors.add(InterceptorsWrapper(onRequest: (req, handler) {
        final uri = req.uri;
        if (uri.host == 'r.jina.ai') {
          return handler.resolve(Response<String>(
            requestOptions: req, statusCode: 200, data: 'Title: Just a moment...',
          ));
        }
        paths.add(uri.path);
        final page = uri.path == '/' ? 1 : int.parse(uri.pathSegments[1]);
        if (blocked && page == 4) {
          return handler.reject(DioException.badResponse(
            statusCode: 403,
            requestOptions: req,
            response: Response(requestOptions: req, statusCode: 403),
          ));
        }
        final cards = List.generate(14, (i) {
          final id = 200000 + (page - 1) * 14 + i;
          return '<article><h2><a href="/$id/">Work [RJ$id]</a></h2></article>';
        });
        handler.resolve(Response<String>(
          requestOptions: req,
          statusCode: 200,
          data: '${cards.join()}<a href="/page/${page + 1}/">Next</a>',
        ));
      }));
    final container = _home(_Api(), dio, japanese: true);
    final notifier = container.read(worksProvider.notifier);
    await tester.pump();
    final selected = _select(container, HomeSourceFilter.japaneseAsmr);
    await tester.pumpAndSettle();
    await selected;
    WorksState feed() => container.read(worksProvider);
    expect(feed().works, hasLength(40));
    final first = feed().works;
    final next = notifier.nextPage();
    await tester.pumpAndSettle();
    await next;
    expect(feed().works, first);
    expect(feed().currentPage, 1);
    expect(feed().hasMore, isTrue);
    expect(feed().sourceHealth[UnifiedSourceKind.japaneseAsmr], UnifiedSourceHealth.degraded);
    expect(feed().loadMoreError, isNotNull);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(
        locale: Locale('id'),
        localizationsDelegates: S.localizationsDelegates,
        supportedLocales: S.supportedLocales,
        home: WorksScreen(),
      ),
    ));
    await tester.pumpAndSettle();
    blocked = false;
    await tester.tap(find.text('Coba lagi'));
    await tester.pumpAndSettle();
    expect(paths, ['/', '/page/2/', '/page/3/', '/page/4/', '/page/4/', '/page/5/', '/page/6/']);
    expect(feed().currentPage, 2);
    expect(feed().works.first.sourceId, 'RJ200040');
    expect(feed().works.last.sourceId, 'RJ200079');
    expect(feed().sourceHealth[UnifiedSourceKind.japaneseAsmr], UnifiedSourceHealth.healthy);
    expect(find.text('Coba lagi'), findsNothing);
  });

  for (final source in [HomeSourceFilter.hentaiAsmr, HomeSourceFilter.asmrOne]) {
    test('Home ${source.name} refresh replaces results on success and retains them on failure', () async {
      SharedPreferences.setMockInitialValues({});
      final api = _Api();
      final stalled = Completer<RequestInterceptorHandler>();
      var delayNext = false;
      final codes = [
        100000,
        100009,
        100008,
        100007,
        100006,
        ...List.generate(35, (i) => 100010 + i),
      ];
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (req, handler) {
              if (delayNext) {
                delayNext = false;
                stalled.complete(handler);
                return;
              }
              if (api.fail) return handler.reject(DioException(requestOptions: req));
              handler.resolve(
                Response<String>(
                  requestOptions: req,
                  statusCode: 200,
                  data: codes.map((id) => '<a href="/RJ$id.html">Work</a>').join(),
                ),
              );
            },
          ),
        );
      final container = _home(api, dio);
      final notifier = container.read(worksProvider.notifier);
      await Future<void>.delayed(Duration.zero);
      await _select(container, source);
      WorksState feed() => container.read(worksProvider);
      expect(feed().works, isNotEmpty);
      if (source == HomeSourceFilter.hentaiAsmr) {
        expect(feed().works.take(5).map((w) => w.id), codes.take(5));
        delayNext = true;
        final earlier = notifier.refresh();
        final handler = await stalled.future;
        codes.insert(0, 100099);
        await notifier.refresh();
        handler.resolve(
          Response<String>(
            requestOptions: RequestOptions(path: '/'),
            statusCode: 200,
            data: '<a href="/RJ987654.html">Late</a>',
          ),
        );
        await earlier;
        expect(feed().works.take(5).map((w) => w.id), codes.take(5));
        expect(UnifiedSourceRegistry.instance.bundleFor(987654), isNull);
      }
      final visible = feed().works;
      final raw = feed().rawWorks;
      api.fail = true;
      await notifier.refresh();
      expect(feed().works, visible);
      expect(feed().rawWorks, raw);
      expect(feed().hasLoaded, isTrue);
      expect(feed().failedPage, 1);
      expect(feed().sourceHealth[source.unifiedSource], UnifiedSourceHealth.broken);
      expect(feed().loadMoreError, isNotNull);
      api.fail = false;
      await notifier.refresh();
      expect(feed().failedPage, isNull);
      expect(feed().loadMoreError, isNull);
    });
  }

  testWidgets('advanced search keeps the query and sources when filtering or retrying', (tester) async {
    SharedPreferences.setMockInitialValues({});
    var fail = false;
    final queries = <String?>[];
    final dio = Dio()..interceptors.add(InterceptorsWrapper(onRequest: (req, handler) {
      if (req.uri.host == 'japaneseasmr.com') queries.add(req.uri.queryParameters['s']);
      if (fail) return handler.reject(DioException(requestOptions: req));
      handler.resolve(Response<String>(requestOptions: req, statusCode: 200, data: '''
        <article><h2><a href="/501/">Rain [RJ100001]</a></h2>
        <a rel="category tag" href="/category/rating/sfw/">SFW</a></article>
        <article><h2><a href="/502/">Rain [RJ100002]</a></h2></article>
      '''));
    }));
    final container = _home(_Api(), dio, japanese: true);
    final notifier = container.read(searchResultProvider.notifier);
    SearchResultState state() => container.read(searchResultProvider);
    await tester.pump();
    final initial = notifier.initializeSearch(keyword: 'Rain');
    await tester.pumpAndSettle();
    await initial;
    expect(queries, ['Rain']);
    expect(state().loadedCount, 2);
    final sources = state().enabledSources;
    container.read(catalogFilterProvider.notifier).state = CatalogFilter.sfw;
    await tester.pumpAndSettle();
    expect(state().works.single.id, 100001);
    expect(state().loadedCount, 1);
    expect(state().enabledSources, sources);
    fail = true;
    final failed = notifier.refresh();
    await tester.pumpAndSettle();
    await failed;
    expect(state().error, isNotNull);
    expect(state().works.single.id, 100001);
    fail = false;
    final recovered = notifier.refresh();
    await tester.pumpAndSettle();
    await recovered;
    expect(state().error, isNull);
    expect(state().works.single.id, 100001);
    expect(queries, List.filled(4, 'Rain'));
  });

  testWidgets('SFW hides the selected adult archive without overwriting it', (tester) async {
    SharedPreferences.setMockInitialValues({});
    var requests = 0;
    final dio = Dio()..interceptors.add(InterceptorsWrapper(onRequest: (req, handler) {
      requests++;
      handler.resolve(Response<String>(requestOptions: req, statusCode: 200,
          data: '<a href="/RJ100000.html">Rain</a>'));
    }));
    final container = _home(_Api(), dio);
    container.read(worksProvider);
    await tester.pump();
    final selected = _select(container, HomeSourceFilter.hentaiAsmr);
    await tester.pumpAndSettle();
    await selected;
    final before = requests;
    container.read(catalogFilterProvider.notifier).state = CatalogFilter.sfw;
    await tester.pumpAndSettle();
    final hidden = container.read(worksProvider);
    expect(hidden.sourceFilter, HomeSourceFilter.hentaiAsmr);
    expect(hidden.works, isEmpty);
    expect(hidden.loadedCount, 0);
    expect(requests, before);
    container.read(catalogFilterProvider.notifier).state = CatalogFilter.nsfw;
    await tester.pumpAndSettle();
    expect(container.read(worksProvider).works.single.id, 100000);
    expect(requests, greaterThan(before));
  });

  testWidgets('narrow Home can advance past an empty SFW page and count unique works', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final paths = <String>[];
    final dio = Dio()..interceptors.add(InterceptorsWrapper(onRequest: (req, handler) {
      paths.add(req.uri.path);
      final second = req.uri.path == '/page/2/';
      final cards = List.generate(40, (i) {
        final n = (second ? 200000 : 100000) + i;
        return '<article><h2><a href="/$n/">Rain [RJ$n]</a></h2>'
            '<a rel="category tag" href="/category/rating/${second ? 'sfw' : 'maniax'}/">Rating</a></article>';
      });
      handler.resolve(Response<String>(
        requestOptions: req,
        statusCode: 200,
        data: cards.join() + (second ? '' : '<a href="/page/2/">Next</a>'),
      ));
    }));
    final container = _home(_Api(), dio, japanese: true);
    container.read(catalogFilterProvider.notifier).state = CatalogFilter.sfw;
    final notifier = container.read(worksProvider.notifier);
    await tester.pump();
    notifier.setSourceFilter(HomeSourceFilter.japaneseAsmr);
    await tester.pumpAndSettle();
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: ThemeData.dark(),
        locale: const Locale('en'),
        localizationsDelegates: S.localizationsDelegates,
        supportedLocales: S.supportedLocales,
        home: const WorksScreen(),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('0 SFW works loaded'), findsOneWidget);
    expect(paths, ['/']);
    expect(container.read(worksProvider).hasMore, isTrue);
    await tester.scrollUntilVisible(
      find.text('Next'),
      200,
      scrollable: find.descendant(of: find.byType(CustomScrollView), matching: find.byType(Scrollable)).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Next').hitTestable());
    await tester.pumpAndSettle();
    expect(paths, ['/', '/page/2/']);
    expect(find.text('40 SFW works loaded'), findsOneWidget);
    expect(container.read(worksProvider).works.first.id, 200000);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an empty filtered Popular feed can continue without auto-fetching', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = _Api();
    // The simulated API has no cover server.
    final container = _home(api, Dio(), auth: const AuthState(host: null));
    container.read(catalogFilterProvider.notifier).state = CatalogFilter.sfw;
    container.read(worksProvider.notifier).setDisplayMode(DisplayMode.popular);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(
        locale: Locale('en'),
        localizationsDelegates: S.localizationsDelegates,
        supportedLocales: S.supportedLocales,
        home: WorksScreen(),
      ),
    ));
    await tester.pumpAndSettle();
    expect(api.popularPages, [1]);
    expect(container.read(worksProvider).hasMore, isTrue);
    expect(container.read(worksProvider).works, isEmpty);
    await tester.ensureVisible(find.text('Next'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Next').hitTestable());
    await tester.pumpAndSettle();
    expect(api.popularPages, [1, 2]);
    expect(container.read(worksProvider).loadedCount, 40);
    expect(find.text('40 SFW works loaded'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('ASMR+18 exposes independent catalog category filters', () {
    expect(
      Asmr18CatalogCategory.values.map((value) => value.id),
      <String>['all', 'boys', 'girls', 'allages'],
    );
    expect(Asmr18CatalogCategory.boys.label, 'Boys');
    expect(Asmr18CatalogCategory.girls.label, 'Girls');
  });


  test('disabled audio extensions are removed from Home source choices', () {
    const enabled = <String>{
      'miyorare.audio.hentai_asmr',
      'miyorare.audio.ero_voice',
    };

    final choices = availableHomeSourceFilters(enabled);

    expect(choices, contains(HomeSourceFilter.all));
    expect(choices, isNot(contains(HomeSourceFilter.asmrOne)));
    expect(choices, contains(HomeSourceFilter.hentaiAsmr));
    expect(choices, contains(HomeSourceFilter.eroVoice));
  });

  test('source filters map to their audio extension ids', () {
    expect(
      HomeSourceFilter.asmrOne.extensionId,
      'miyorare.audio.asmr_one',
    );
    expect(
      HomeSourceFilter.hentaiAsmr.extensionId,
      'miyorare.audio.hentai_asmr',
    );
    expect(
      HomeSourceFilter.japaneseAsmr.extensionId,
      'miyorare.audio.japanese_asmr',
    );
    expect(
      HomeSourceFilter.asmr18.extensionId,
      'miyorare.audio.asmr18',
    );
    expect(
      HomeSourceFilter.eroVoice.extensionId,
      'miyorare.audio.ero_voice',
    );
    expect(
      HomeSourceFilter.asmrHentaiNet.extensionId,
      'miyorare.audio.asmr_hentai_net',
    );
    expect(HomeSourceFilter.all.extensionId, isNull);
  });
}
