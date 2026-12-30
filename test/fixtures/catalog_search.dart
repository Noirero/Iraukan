import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kikoeru_flutter/src/services/kikoeru_api_service.dart';
import 'package:kikoeru_flutter/src/sources/asmr_one_source_adapter.dart';
import 'package:kikoeru_flutter/src/sources/asmr18_source_adapter.dart';
import 'package:kikoeru_flutter/src/sources/asmr_hentai_net_source_adapter.dart';
import 'package:kikoeru_flutter/src/sources/catalog_filter.dart';
import 'package:kikoeru_flutter/src/sources/ero_voice_source_adapter.dart';
import 'package:kikoeru_flutter/src/sources/hentai_asmr_source_adapter.dart';
import 'package:kikoeru_flutter/src/sources/japanese_asmr_source_adapter.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_models.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_registry.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_service.dart';

const jp = UnifiedSourceKind.japaneseAsmr;
const code = 'RJ01766491';
const emptySearch = '<body class="search search-no-results"></body>';

String card(String id, String rj, [String? rating]) =>
    '''
<li class="site-archive-post">
  ${rating == null ? '' : '<a rel="category tag" href="/category/rating/$rating/">Rating</a>'}
  <h2 class="entry-title"><a href="/$id/">Rain</a></h2>
  <strong>[260101][Circle] Rain [$rj]</strong>
</li>''';

Dio fixture(String Function(Uri) respond) => Dio()
  ..interceptors.add(
    InterceptorsWrapper(
      onRequest: (request, handler) {
        expect(request.headers.containsKey('Authorization'), isFalse);
        expect(request.headers.containsKey('Cookie'), isFalse);
        final body = respond(request.uri);
        if (body.isEmpty) return handler.reject(DioException(requestOptions: request));
        handler.resolve(Response<String>(requestOptions: request, statusCode: 200, data: body));
      },
    ),
  );

UnifiedSourceService service(String Function(Uri) japanese) => UnifiedSourceService(
  adapters: [
    JapaneseAsmrSourceAdapter(dio: fixture(japanese)),
    HentaiAsmrSourceAdapter(dio: fixture((_) => '<a href="/$code.html">Rain</a>')),
  ],
  registry: UnifiedSourceRegistry.instance,
);

class _Api extends Fake implements KikoeruApiService {
  final queries = <String>[];

  @override
  Future<Map<String, dynamic>> searchWorks({
    required String keyword,
    int page = 1,
    int pageSize = 40,
    String? order,
    String? sort,
    int? subtitle,
    int? seed,
    bool includeTranslationWorks = true,
  }) async {
    queries.add(keyword);
    return {
      'works': [
        for (final id in [code, 'BJ01766491', 'RJ01766492'])
          {'id': 1766491, 'source_id': id, 'title': 'Rain', 'age_category_string': 'general'},
        {'id': 123, 'source_url': 'https://www.asmr.one/work/RJ123456', 'title': 'Rain'},
        {'id': 124, 'title': 'Sequel to RJ123456'},
        {'id': 125, 'title': 'Rain [RJ123457]'},
      ],
    };
  }
}

void catalogSearchTests() {
  test('RJ01766491: an unavailable JapaneseASMR is not a successful empty search', () async {
    final search = service((_) => '');
    final all = await search.search(keyword: code, page: 1, pageSize: 40);
    final only = await search.search(keyword: code, page: 1, pageSize: 40, enabledSources: {jp});
    expect(all.works.single.sourceId, code);
    expect(only.works, isEmpty);
    expect([all.status, only.status], [UnifiedSearchStatus.partialFailure, UnifiedSearchStatus.failed]);
  });

  test('RJ01766491: a numeric JapaneseASMR permalink indexed without padding', () async {
    final queries = <String?>[];
    final search = service((uri) {
      queries.add(uri.queryParameters['s']);
      return queries.last == 'RJ1766491' ? card('123456', code) : emptySearch;
    });
    for (final sources in [
      null,
      {jp},
    ]) {
      final page = await search.search(keyword: code, page: 1, pageSize: 40, enabledSources: sources);
      expect(page.works.map((work) => work.id), [1766491]);
      if (sources != null) expect(page.works.single.sourceUrl, 'https://japaneseasmr.com/123456/');
      expect(page.health[jp], UnifiedSourceHealth.healthy);
    }
    expect(queries, [code, 'RJ1766491', code, 'RJ1766491']);
  });

  test('six actual adapters: exact RJ variants, title, restricted sources and fresh badges', () async {
    final api = _Api();
    final calls = <UnifiedSourceKind>[];
    Dio html(UnifiedSourceKind source, String response) => fixture((uri) {
      calls.add(source);
      expect(uri.queryParameters[source == UnifiedSourceKind.eroVoice ? 'q' : 's'], anyOf(code, 'Rain'));
      return response;
    });
    final bytes = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) {
            calls.add(UnifiedSourceKind.asmrHentaiNet);
            final payload = AsmrHentaiApiCodec.decode(request.data) as Map;
            expect(payload['b'], anyOf(code, 'Rain'));
            handler.resolve(
              Response<List<int>>(
                requestOptions: request,
                statusCode: 200,
                data: AsmrHentaiApiCodec.encode({
                  'a': [
                    {'a': code, 'b': 'Rain', 'd': 'Adult'},
                  ],
                  'b': 1,
                }),
              ),
            );
          },
        ),
      );
    final registry = UnifiedSourceRegistry.instance;
    final search = UnifiedSourceService(
      registry: registry,
      adapters: [
        AsmrOneSourceAdapter(api),
        JapaneseAsmrSourceAdapter(dio: html(jp, card('4567', code, 'sfw'))),
        HentaiAsmrSourceAdapter(
          dio: html(UnifiedSourceKind.hentaiAsmr, '<a href="/$code.html">Rain</a>'),
        ),
        Asmr18SourceAdapter(dio: html(UnifiedSourceKind.asmr18, '<a href="/allages/$code/">Rain</a>')),
        EroVoiceSourceAdapter(
          dio: html(
            UnifiedSourceKind.eroVoice,
            jsonEncode({
              'feed': {
                'entry': [
                  {
                    'title': {r'$t': 'Rain [$code]'},
                    'link': [
                      {'rel': 'alternate', 'href': 'https://e.erovoice.us/2026/12/rain.html'},
                    ],
                  },
                ],
              },
            }),
          ),
        ),
        AsmrHentaiNetSourceAdapter(dio: bytes),
      ],
    );
    for (final term in [code, 'rj 01766491', 'RJ-1766491', '01766491', ' 1766-491 ', 'rJ0001766491']) {
      final result = await search.search(keyword: term, page: 1, pageSize: 40);
      expect(result.status, UnifiedSearchStatus.complete);
      expect(result.works.single.id, 1766491);
      expect(
        registry.catalogBundle(result.works.single)!.sources.map((s) => s.source),
        unorderedEquals(UnifiedSourceKind.values),
      );
      expect(api.queries.last, code);
    }
    for (final source in UnifiedSourceKind.values) {
      for (final term in ['RJ-01766491', 'Rain']) {
        calls.clear();
        api.queries.clear();
        final result = await search.search(
          keyword: term,
          page: 1,
          pageSize: 40,
          enabledSources: {source},
        );
        if (api.queries.isNotEmpty) calls.add(UnifiedSourceKind.asmrOne);
        expect(calls.toSet(), {source});
        expect(result.status, UnifiedSearchStatus.complete);
        final work = result.works.firstWhere((w) => w.id == 1766491);
        expect(registry.catalogBundle(work)!.sources.single.source, source);
        if (term != 'Rain') expect(result.works, hasLength(1));
      }
      for (final filter in [CatalogFilter.sfw, CatalogFilter.nsfw]) {
        final result = await search.search(
          keyword: code,
          page: 1,
          pageSize: 40,
          filter: filter,
          enabledSources: {source},
        );
        final expected = switch (source) {
          UnifiedSourceKind.asmrOne || jp || UnifiedSourceKind.asmr18 => CatalogFilter.sfw,
          UnifiedSourceKind.hentaiAsmr || UnifiedSourceKind.asmrHentaiNet => CatalogFilter.nsfw,
          UnifiedSourceKind.eroVoice => null,
        };
        expect(result.works.isNotEmpty, expected == filter, reason: '$source $filter');
      }
    }
    final conflict = await search.search(
      keyword: code,
      page: 1,
      pageSize: 40,
      filter: CatalogFilter.sfw,
    );
    expect(conflict.works, isEmpty);
  });

  test('filtered pages require explicit continuation and never fill recursively', () async {
    final paths = <String>[];
    final search = service((uri) {
      paths.add(uri.path);
      if (uri.path == '/page/2/') return card('502', 'RJ100001', 'sfw');
      return '${card('501', 'RJ100000', 'maniax')}<a href="/page/2/">Next</a>';
    });
    Future<UnifiedSearchPage> load(int page) => search.search(
      keyword: '',
      page: page,
      pageSize: 1,
      enabledSources: {jp},
      filter: CatalogFilter.sfw,
    );
    final first = await load(1);
    expect(first.works, isEmpty);
    expect(first.hasMore, isTrue);
    expect(paths, ['/']);
    final second = await load(2);
    expect(second.works.single.id, 100001);
    expect(second.hasMore, isFalse);
    expect(paths, ['/', '/page/2/']);
  });

  test('ASMR.one distinguishes work permalinks and explicit IDs from title mentions', () async {
    final search = UnifiedSourceService(
      registry: UnifiedSourceRegistry.instance,
      adapters: [AsmrOneSourceAdapter(_Api())],
    );
    for (final id in [123456, 123457]) {
      final result = await search.search(keyword: 'RJ$id', page: 1, pageSize: 40);
      expect(result.works.single.id, id);
      expect(result.works.single.title, isNot(contains('Sequel')));
    }
  });

  test('retry on the second ASMR+18 page recovers a failed category in site order', () async {
    var fail = true;
    final requests = <String>[];
    final adapter = Asmr18SourceAdapter(dio: fixture((uri) {
      requests.add(uri.path);
      final category = uri.pathSegments.first;
      final second = uri.path.contains('/page/2/');
      if (second && fail && category == 'girls') return '';
      final index = ['boys', 'girls', 'allages'].indexOf(category);
      return '<a href="/$category/RJ${(second ? 200000 : 100000) + index}/">Rain</a>'
          '${second ? '' : '<a href="/$category/page/2/">Next</a>'}';
    }));
    Future<SourceSearchPage> load(int page) => adapter.search(keyword: 'Rain', page: page, pageSize: 3);
    expect((await load(1)).hasMore, isTrue);
    final incomplete = await load(2);
    expect(incomplete.isPartial, isTrue);
    expect(incomplete.items, hasLength(2));
    fail = false;
    final recovered = await load(2);
    expect(recovered.isPartial, isFalse);
    expect(recovered.items.map((c) => c.ref.canonicalId), ['RJ200000', 'RJ200001', 'RJ200002']);
    expect(requests.where((p) => p.contains('/page/2/')), hasLength(6));
  });

  test('browse and search: unknown and conflicting ratings fail closed, site order survives', () async {
    final search = service(
      (_) => [
        card('501', 'RJ100003', 'sfw'),
        card('502', 'RJ100005', 'maniax'),
        card('503', 'RJ100001', 'sfw'),
        card('504', 'RJ100002'),
        card('505', 'RJ100004', 'extreme'),
        card('506', 'RJ100006', 'r-15'),
        card('507', 'RJ100005', 'sfw'),
      ].join(),
    );
    for (final term in ['', 'Rain']) {
      for (final filter in CatalogFilter.values) {
        final result = await search.search(
          keyword: term,
          page: 1,
          pageSize: 40,
          filter: filter,
          enabledSources: {jp},
        );
        expect(result.status, UnifiedSearchStatus.complete);
        final ids = result.works.map((work) => work.id);
        switch (filter) {
          case CatalogFilter.all:
            expect(ids, hasLength(6));
          case CatalogFilter.sfw:
            expect(ids, [100003, 100001]);
          case CatalogFilter.nsfw:
            expect(ids, [100005, 100004]);
        }
      }
    }
  });

  test('explicit empty requires no reader; a different namespace stays distinct', () async {
    final search = service((uri) {
      expect(uri.host, 'japaneseasmr.com');
      return uri.queryParameters['s'] == code ? card('555', 'BJ01766491') : emptySearch;
    });
    for (final term in [code, 'No such title']) {
      final result = await search.search(keyword: term, page: 1, pageSize: 40, enabledSources: {jp});
      expect(result.works, isEmpty);
      expect(result.status, UnifiedSearchStatus.complete);
    }
  });

  test('a filtered mirror does not reserve a position ahead of visible works', () async {
    final search = service((_) => [
      card('511', 'RJ100002', 'sfw'),
      card('512', 'RJ100001', 'maniax'),
      card('513', 'RJ100002', 'extreme'),
    ].join());
    for (final keyword in ['Rain', '']) {
      Future<UnifiedSearchPage> load(CatalogFilter filter) => search.search(
        keyword: keyword, page: 1, pageSize: 40, filter: filter, enabledSources: {jp},
      );
      expect((await load(CatalogFilter.sfw)).works, isEmpty);
      final adult = await load(CatalogFilter.nsfw);
      expect(adult.works.map((work) => work.id), [100001, 100002]);
      expect(adult.works.last.sourceUrl, endsWith('/513/'));
    }
  });
}
