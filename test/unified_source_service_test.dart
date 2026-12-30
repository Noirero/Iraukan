import 'package:flutter_test/flutter_test.dart';
import 'package:kikoeru_flutter/src/models/work.dart';
import 'package:kikoeru_flutter/src/sources/source_adapter.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_models.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_preferences.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_registry.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fixtures/catalog_search.dart' show catalogSearchTests;

class _FakeAdapter implements UnifiedSourceAdapter {
  @override
  final UnifiedSourceKind kind;
  final List<SourceWorkCandidate> candidates;
  final List<dynamic> tracks;
  final bool failSearch;
  final bool failTracks;

  _FakeAdapter({
    required this.kind,
    this.candidates = const [],
    this.tracks = const [],
    this.failSearch = false,
    this.failTracks = false,
  });

  @override
  Future<SourceSearchPage> search({
    required String keyword,
    required int page,
    required int pageSize,
  }) async {
    if (failSearch) throw StateError('search failed');
    return SourceSearchPage(
      items: candidates,
      totalCount: candidates.length,
      hasMore: false,
    );
  }

  @override
  Future<Work> loadDetail(UnifiedSourceRef ref) async {
    return candidates
        .firstWhere((candidate) => candidate.ref.localId == ref.localId)
        .work;
  }

  @override
  Future<List<dynamic>> loadTracks(UnifiedSourceRef ref) async {
    if (failTracks) throw StateError('tracks failed');
    return tracks;
  }

  @override
  Future<UnifiedSourceHealth> checkHealth() async =>
      UnifiedSourceHealth.healthy;
}

SourceWorkCandidate _candidate({
  required UnifiedSourceKind source,
  required int id,
  required String localId,
  required String title,
  String? canonical,
  String? circle,
  String? release,
}) {
  final url = 'https://${source.id}.example/$localId';
  return SourceWorkCandidate(
    work: Work(
      id: id,
      title: title,
      name: circle,
      release: release,
      sourceId: canonical,
      sourceUrl: url,
    ),
    ref: UnifiedSourceRef(
      source: source,
      localId: localId,
      canonicalId: canonical,
      detailUrl: url,
      title: title,
      circle: circle,
    ),
  );
}

void main() {
  catalogSearchTests();
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    UnifiedSourceRegistry.instance.clear();
  });

  test('only single-source browse keeps first occurrence order', () async {
    const source = UnifiedSourceKind.japaneseAsmr;
    final candidates = <SourceWorkCandidate>[
      for (final (code, date) in const [
        ('RJ00100000', '2001-01-01'),
        ('RJ100009', null),
        ('RJ100008', '2026/12/12'),
        ('RJ100000', '2030'),
        ('RJ100007', '2026/12/12'),
        ('BJ100000', ''),
      ])
        _candidate(
          source: source,
          id: -1,
          localId: code,
          title: code,
          canonical: code,
          release: date,
        ),
    ];
    final service = UnifiedSourceService(
      registry: UnifiedSourceRegistry.instance,
      adapters: [
        _FakeAdapter(kind: source, candidates: candidates),
        _FakeAdapter(
          kind: UnifiedSourceKind.hentaiAsmr,
          candidates: [
            _candidate(
              source: UnifiedSourceKind.hentaiAsmr,
              id: -2,
              localId: 'mirror',
              canonical: 'RJ100009',
              title: 'mirror',
            ),
          ],
        ),
      ],
    );
    final browse = await service.search(
      keyword: ' ',
      enabledSources: {source},
      page: 1,
      pageSize: 40,
    );
    expect(browse.works.map((w) => w.sourceId), [
      'RJ00100000',
      'RJ100009',
      'RJ100008',
      'RJ100007',
      'BJ100000',
    ]);
    expect(browse.works.first.id, 100000);
    final keyword = await service.search(
      keyword: 'work',
      enabledSources: {source},
      page: 1,
      pageSize: 40,
    );
    expect(keyword.works.first.release, '2026/12/12');
    final combined = await service.search(keyword: '', page: 1, pageSize: 40);
    expect(combined.works.first.id, 100009);
    expect(service.registry.bundleFor(100009)!.sources, hasLength(2));
  });

  test('Hydration keeps equal provider numbers separate in memory and after restart', () async {
    final registry = UnifiedSourceRegistry.instance;
    final service = UnifiedSourceService(adapters: const [], registry: registry);
    const japanese = Work(
      id: 42,
      sourceId: '42',
      title: 'Same',
      sourceUrl: 'https://japaneseasmr.com/42/',
    );
    final other = japanese.copyWith(sourceUrl: 'https://e.erovoice.us/42.html');
    final first = await service.hydrateWork(japanese);
    expect(first!.sources.single.source, UnifiedSourceKind.japaneseAsmr);
    final next = await service.hydrateWork(other);
    expect(next!.sources.single.source, UnifiedSourceKind.eroVoice);
    registry.clear();
    final restored = await service.hydrateWork(japanese);
    expect(restored!.sources.single.source, UnifiedSourceKind.japaneseAsmr);
  });

  test('same canonical id merges into one logical work with stable id', () async {
    final registry = UnifiedSourceRegistry.instance;
    final asmr = _candidate(
      source: UnifiedSourceKind.asmrOne,
      id: 101,
      localId: '101',
      title: 'Rainy Night',
      canonical: 'RJ123456',
      circle: 'Circle A',
    );
    final mirror = _candidate(
      source: UnifiedSourceKind.hentaiAsmr,
      id: -202,
      localId: 'RJ123456',
      title: 'Rainy Night',
      canonical: 'RJ123456',
      circle: 'Circle A',
    );

    final service = UnifiedSourceService(
      adapters: [
        _FakeAdapter(kind: UnifiedSourceKind.asmrOne, candidates: [asmr]),
        _FakeAdapter(kind: UnifiedSourceKind.hentaiAsmr, candidates: [mirror]),
      ],
      registry: registry,
    );

    final result = await service.search(keyword: 'rain', page: 1, pageSize: 20);
    expect(result.works, hasLength(1));
    expect(result.works.single.id, 123456);
    expect(registry.bundleFor(123456)!.sources, hasLength(2));
  });

  test('canonical ids with different zero padding still merge', () async {
    final registry = UnifiedSourceRegistry.instance;
    final asmr = _candidate(
      source: UnifiedSourceKind.asmrOne,
      id: 303,
      localId: '303',
      title: 'Padded Work',
      canonical: 'RJ01655238',
      circle: 'Circle B',
    );
    final mirror = _candidate(
      source: UnifiedSourceKind.hentaiAsmr,
      id: -304,
      localId: 'RJ1655238',
      title: 'Padded Work',
      canonical: 'RJ1655238',
      circle: 'Circle B',
    );

    final service = UnifiedSourceService(
      adapters: [
        _FakeAdapter(kind: UnifiedSourceKind.asmrOne, candidates: [asmr]),
        _FakeAdapter(kind: UnifiedSourceKind.hentaiAsmr, candidates: [mirror]),
      ],
      registry: registry,
    );

    final result = await service.search(keyword: 'padded', page: 1, pageSize: 20);
    expect(result.works, hasLength(1));
    expect(result.works.single.id, 1655238);
    expect(result.works.single.sourceId, 'RJ01655238');
    expect(registry.bundleFor(1655238)!.sources, hasLength(2));
  });

  test('same RJ keeps the same id when ASMR.one is temporarily absent', () async {
    final registry = UnifiedSourceRegistry.instance;
    final mirror = _candidate(
      source: UnifiedSourceKind.hentaiAsmr,
      id: -8,
      localId: 'RJ123456',
      title: 'Stable Work',
      canonical: 'RJ123456',
    );
    final mirrorOnly = UnifiedSourceService(
      adapters: [
        _FakeAdapter(kind: UnifiedSourceKind.hentaiAsmr, candidates: [mirror]),
      ],
      registry: registry,
    );
    final first = await mirrorOnly.search(
      keyword: 'stable',
      page: 1,
      pageSize: 20,
    );
    expect(first.works.single.id, 123456);

    registry.clear();
    final asmr = _candidate(
      source: UnifiedSourceKind.asmrOne,
      id: 999,
      localId: '999',
      title: 'Stable Work',
      canonical: 'RJ123456',
    );
    final withAsmr = UnifiedSourceService(
      adapters: [
        _FakeAdapter(kind: UnifiedSourceKind.asmrOne, candidates: [asmr]),
        _FakeAdapter(kind: UnifiedSourceKind.hentaiAsmr, candidates: [mirror]),
      ],
      registry: registry,
    );
    final second = await withAsmr.search(
      keyword: 'stable',
      page: 1,
      pageSize: 20,
    );
    expect(second.works.single.id, 123456);
  });

  test('unknown works without creator are not fuzzily merged by title', () async {
    final registry = UnifiedSourceRegistry.instance;
    final first = _candidate(
      source: UnifiedSourceKind.hentaiAsmr,
      id: -1,
      localId: 'post-a',
      title: 'Same Generic Title',
    );
    final second = _candidate(
      source: UnifiedSourceKind.eroVoice,
      id: -2,
      localId: 'post-b',
      title: 'Same Generic Title',
    );

    final service = UnifiedSourceService(
      adapters: [
        _FakeAdapter(kind: UnifiedSourceKind.hentaiAsmr, candidates: [first]),
        _FakeAdapter(kind: UnifiedSourceKind.eroVoice, candidates: [second]),
      ],
      registry: registry,
    );

    final result = await service.search(keyword: 'same', page: 1, pageSize: 20);
    expect(result.works, hasLength(2));
  });

  test('one broken source does not fail federated search', () async {
    final registry = UnifiedSourceRegistry.instance;
    final candidate = _candidate(
      source: UnifiedSourceKind.asmrOne,
      id: 42,
      localId: '42',
      title: 'Available Work',
      canonical: 'RJ654321',
    );
    final service = UnifiedSourceService(
      adapters: [
        _FakeAdapter(kind: UnifiedSourceKind.asmrOne, candidates: [candidate]),
        _FakeAdapter(kind: UnifiedSourceKind.eroVoice, failSearch: true),
      ],
      registry: registry,
    );

    final result = await service.search(keyword: 'available', page: 1, pageSize: 20);
    expect(result.works, hasLength(1));
    expect(result.health[UnifiedSourceKind.asmrOne], UnifiedSourceHealth.healthy);
    expect(result.health[UnifiedSourceKind.eroVoice], UnifiedSourceHealth.broken);
  });

  test('automatic mode falls back when the first source fails', () async {
    final registry = UnifiedSourceRegistry.instance;
    final primary = _candidate(
      source: UnifiedSourceKind.asmrOne,
      id: 88,
      localId: '88',
      title: 'Fallback Work',
      canonical: 'RJ777777',
    );
    final fallback = _candidate(
      source: UnifiedSourceKind.hentaiAsmr,
      id: -89,
      localId: 'RJ777777',
      title: 'Fallback Work',
      canonical: 'RJ777777',
    );
    final service = UnifiedSourceService(
      adapters: [
        _FakeAdapter(
          kind: UnifiedSourceKind.asmrOne,
          candidates: [primary],
          failTracks: true,
        ),
        _FakeAdapter(
          kind: UnifiedSourceKind.hentaiAsmr,
          candidates: [fallback],
          tracks: const [
            {
              'title': '01.mp3',
              'type': 'audio',
              'mediaStreamUrl': 'https://cdn.example/01.mp3',
            }
          ],
        ),
      ],
      registry: registry,
    );

    final search = await service.search(keyword: 'fallback', page: 1, pageSize: 20);
    final work = search.works.single;
    await expectLater(
      service.resolveTracks(work, preferredSource: UnifiedSourceKind.asmrOne),
      throwsA(isA<SourcePlaybackUnavailableException>()),
    );
    final resolved = await service.resolveTracks(work);

    expect(resolved.source.source, UnifiedSourceKind.hentaiAsmr);
    expect(resolved.usedFallback, isTrue);
    final tracks = service.buildAudioTracks(
      work: work,
      resolved: resolved,
      host: 'https://www.asmr.one',
      token: '',
    );
    expect(tracks, hasLength(1));
    expect(tracks.single.url, 'https://cdn.example/01.mp3');
  });

  test('provider interstitial detail falls back without replacing canonical metadata',
      () async {
    final registry = UnifiedSourceRegistry.instance;
    final canonical = _candidate(
      source: UnifiedSourceKind.asmrOne,
      id: 45192,
      localId: '45192',
      title: 'Canonical Work Title',
      canonical: 'RJ01645192',
      circle: 'ichinoya',
    );
    final warning = _candidate(
      source: UnifiedSourceKind.eroVoice,
      id: -45192,
      localId: 'RJ01645192',
      title: 'Sensitive Content Warning',
      canonical: 'RJ01645192',
      circle: 'ichinoya',
    );
    final service = UnifiedSourceService(
      adapters: [
        _FakeAdapter(kind: UnifiedSourceKind.asmrOne, candidates: [canonical]),
        _FakeAdapter(kind: UnifiedSourceKind.eroVoice, candidates: [warning]),
      ],
      registry: registry,
    );

    final search = await service.search(
      keyword: 'RJ01645192',
      page: 1,
      pageSize: 20,
    );
    final work = search.works.single;
    final detail = await service.resolveDetail(
      work,
      preferredSource: UnifiedSourceKind.eroVoice,
    );

    expect(detail.title, 'Canonical Work Title');
    expect(detail.sourceUrl, canonical.ref.detailUrl);
  });

  test('hydration keeps the fresh HentaiASMR card and restores only missing mirrors', () async {
    const saved = Work(id: 1790699, sourceId: 'RJ01790699', title: 'Work');
    const fresh = UnifiedSourceRef(
      source: UnifiedSourceKind.hentaiAsmr, localId: 'RJ01790699', canonicalId: 'RJ01790699',
      detailUrl: 'https://hentaiasmr.moe/RJ01790699-current.html',
    );
    const mirror = UnifiedSourceRef(
      source: UnifiedSourceKind.japaneseAsmr, localId: '42', detailUrl: 'https://japaneseasmr.com/42/',
    );
    UnifiedWorkBundle bundle(List<UnifiedSourceRef> refs) =>
        UnifiedWorkBundle(work: saved, canonicalKey: 'id:RJ1790699', sources: refs);
    await UnifiedSourcePreferences.saveBundle(bundle([
      fresh.copyWith(detailUrl: 'https://hentaiasmr.moe/rj01790699.html'), mirror,
    ]));
    final registry = UnifiedSourceRegistry.instance..register(bundle([fresh]));
    final service = UnifiedSourceService(adapters: const [], registry: registry);
    expect((await service.hydrateWork(saved))!.sources, [fresh, mirror]);
    registry.clear();
    expect((await service.hydrateWork(saved))!.sources, [fresh, mirror]);
  });

  test('multi-source fallback bundle survives a registry restart', () async {
    final registry = UnifiedSourceRegistry.instance;
    final primary = _candidate(
      source: UnifiedSourceKind.asmrOne,
      id: 10,
      localId: '10',
      title: 'Persisted Work',
      canonical: 'RJ888888',
    );
    final fallback = _candidate(
      source: UnifiedSourceKind.hentaiAsmr,
      id: -11,
      localId: 'RJ888888',
      title: 'Persisted Work',
      canonical: 'RJ888888',
    );
    final firstService = UnifiedSourceService(
      adapters: [
        _FakeAdapter(kind: UnifiedSourceKind.asmrOne, candidates: [primary]),
        _FakeAdapter(kind: UnifiedSourceKind.hentaiAsmr, candidates: [fallback]),
      ],
      registry: registry,
    );
    final result = await firstService.search(
      keyword: 'persisted',
      page: 1,
      pageSize: 20,
    );
    final work = result.works.single;
    await firstService.hydrateWork(work);

    registry.clear();
    final secondService = UnifiedSourceService(
      adapters: [
        _FakeAdapter(
          kind: UnifiedSourceKind.asmrOne,
          failTracks: true,
        ),
        _FakeAdapter(
          kind: UnifiedSourceKind.hentaiAsmr,
          tracks: const [
            {
              'title': 'saved.mp3',
              'type': 'audio',
              'mediaStreamUrl': 'https://cdn.example/saved.mp3',
            }
          ],
        ),
      ],
      registry: registry,
    );

    final resolved = await secondService.resolveTracks(work);
    expect(resolved.source.source, UnifiedSourceKind.hentaiAsmr);
    expect(registry.bundleFor(work.id)!.sources, hasLength(2));
  });
}
