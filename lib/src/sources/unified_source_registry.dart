import '../models/work.dart';
import 'source_html_parser.dart';
import 'unified_source_models.dart';

class UnifiedSourceRegistry {
  UnifiedSourceRegistry._();

  static final UnifiedSourceRegistry instance = UnifiedSourceRegistry._();

  final Map<int, UnifiedWorkBundle> _byWorkId = {};
  final Map<String, UnifiedWorkBundle> _byCanonicalKey = {};
  // Badges and artwork belong to this result, not every mirror ever opened.
  var _catalog = Expando<UnifiedWorkBundle>();
  final _details = <(int, UnifiedSourceRef), Work>{};

  UnifiedWorkBundle? catalogBundle(Work work) => _catalog[work] ?? bundleForWork(work);
  bool isCatalogRow(Work work) => _catalog[work] != null;

  Work? cachedDetail(int id, UnifiedSourceRef source) => _details[(id, source)];

  // Session previews only. Never reuse file trees, playback URLs or account state.
  void rememberDetail(UnifiedSourceRef source, Work work) {
    if (source.source == UnifiedSourceKind.asmrOne) return;
    final key = (work.id, source);
    _details.remove(key);
    _details[key] = Work(
      id: work.id, sourceId: work.sourceId, sourceUrl: source.detailUrl,
      title: work.title, name: work.name, vas: work.vas, tags: work.tags,
      rateAverage: work.rateAverage, duration: work.duration, age: work.age,
      release: work.release, price: work.price, dlCount: work.dlCount,
      images: work.images, description: work.description,
    );
    if (_details.length > 24) _details.remove(_details.keys.first);
  }

  // Combine only the mirrors observed in this search, including later pages.
  List<Work> mergeCatalogRows(List<Work> existing, List<Work> incoming) {
    final rows = {for (final work in existing) work.id: work};
    for (final work in incoming) {
      final previous = rows[work.id];
      final first = previous == null ? null : _catalog[previous];
      final next = _catalog[work];
      if (first != null && next != null && first.canonicalKey == next.canonicalKey) {
        final refs = {
          for (final ref in [...first.sources, ...next.sources]) ref.source: ref,
        };
        _catalog[work] = UnifiedWorkBundle(
          work: work,
          canonicalKey: next.canonicalKey,
          sources: refs.values.toList(growable: false),
        );
      }
      rows[work.id] = work;
    }
    return rows.values.toList(growable: false);
  }

  UnifiedWorkBundle? bundleFor(int workId) => _byWorkId[workId];

  // Legacy records may contain a provider-local number instead of a Unified ID.
  static bool matchesWork(Work work, UnifiedWorkBundle bundle) {
    final code = SourceHtmlParser.canonicalMatchKey(work.sourceId ?? work.title);
    if (code != null) return bundle.canonicalKey == 'id:$code';
    final source = sourceForUrl(work.sourceUrl);
    return source == null || bundle.hasSource(source);
  }

  UnifiedWorkBundle? bundleForWork(Work work) {
    final bundle = _byWorkId[work.id];
    return bundle != null && matchesWork(work, bundle) ? bundle : null;
  }

  UnifiedWorkBundle? bundleForCanonical(String canonicalKey) => _byCanonicalKey[canonicalKey];

  bool contains(int workId) => _byWorkId.containsKey(workId);

  void register(UnifiedWorkBundle bundle, {bool restoring = false}) {
    final normalized = _normalizeCanonicalWork(bundle);
    final existing = _byCanonicalKey[normalized.canonicalKey];
    if (existing == null) {
      _store(normalized, aliases: [bundle.work.id]);
      return;
    }

    final refs = <UnifiedSourceKind, UnifiedSourceRef>{
      for (final ref in existing.sources) ref.source: ref,
      for (final ref in normalized.sources)
        if (!restoring || !existing.hasSource(ref.source)) ref.source: ref,
    };
    final merged = UnifiedWorkBundle(
      work: restoring ? existing.work : normalized.work,
      canonicalKey: normalized.canonicalKey,
      sources: refs.values.toList(growable: false)
        ..sort((a, b) => a.source.priority.compareTo(b.source.priority)),
    );

    // Keep previous/development ids as aliases while canonical RJ identity is
    // used by new unified results and persistent state.
    _byWorkId[existing.work.id] = merged;
    _byWorkId[bundle.work.id] = merged;
    _byWorkId[merged.work.id] = merged;
    _byCanonicalKey[merged.canonicalKey] = merged;
  }

  void registerAll(Iterable<UnifiedWorkBundle> bundles) {
    for (final bundle in bundles) {
      _catalog[bundle.work] = bundle;
      register(bundle);
    }
  }

  /// Recreates enough source metadata for persisted history/library entries to
  /// remain usable after an app restart. A persisted multi-source bundle is
  /// loaded asynchronously by UnifiedSourceService before this fallback is used.
  UnifiedWorkBundle? ensureFromWork(Work work, {UnifiedSourceKind? origin, String? sourceWorkId}) {
    final canonical = SourceHtmlParser.canonicalMatchKey(work.sourceId ?? work.title);
    final canonicalKey = canonical == null ? null : 'id:$canonical';
    final existing =
        bundleForWork(work) ?? (canonicalKey == null ? null : _byCanonicalKey[canonicalKey]);
    if (existing != null) {
      _byWorkId[work.id] = existing;
      if (origin == null || existing.sources.any((ref) => ref.source == origin)) {
        return existing;
      }
    }

    // Do not manufacture an ASMR.one mirror for a positive external RJ.
    final urlSource = sourceForUrl(work.sourceUrl);
    if (origin != null && origin != urlSource) return existing;
    final source = urlSource ??
        (work.id > 0 ? UnifiedSourceKind.asmrOne : null);
    if (source == null) return null;

    final detailUrl = work.sourceUrl ?? _defaultDetailUrl(source, work);
    if (detailUrl == null || detailUrl.isEmpty) return null;

    final localId = switch (source) {
      UnifiedSourceKind.asmrOne => work.id.toString(),
      UnifiedSourceKind.hentaiAsmr ||
      UnifiedSourceKind.japaneseAsmr ||
      UnifiedSourceKind.asmr18 ||
      UnifiedSourceKind.eroVoice ||
      UnifiedSourceKind.asmrHentaiNet =>
        sourceWorkId ?? canonical ?? detailUrl,
    };
    final cover = work.images?.isNotEmpty == true ? work.images!.first : null;
    final ref = UnifiedSourceRef(
      source: source,
      localId: localId,
      canonicalId: canonical,
      detailUrl: detailUrl,
      coverUrl: cover,
      title: work.title,
      circle: work.name,
      durationSeconds: work.duration,
    );
    final bundle = UnifiedWorkBundle(
      work: work,
      canonicalKey: canonicalKey ?? 'source:${source.id}:$localId',
      sources: [ref],
    );
    register(bundle);
    return _byWorkId[work.id] ??
        (canonicalKey == null ? null : _byCanonicalKey[canonicalKey]);
  }

  static UnifiedSourceKind? sourceForUrl(String? url) {
    if (url == null || url.isEmpty) return null;
    final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
    bool matches(String domain) => host == domain || host.endsWith('.$domain');
    if (matches('hentaiasmr.moe')) {
      return UnifiedSourceKind.hentaiAsmr;
    }
    if (matches('japaneseasmr.com')) {
      return UnifiedSourceKind.japaneseAsmr;
    }
    if (matches('asmr18.fans')) {
      return UnifiedSourceKind.asmr18;
    }
    if (matches('asmrhentai.net')) {
      return UnifiedSourceKind.asmrHentaiNet;
    }
    if (matches('erovoice.us')) {
      return UnifiedSourceKind.eroVoice;
    }
    if (matches('asmr.one')) {
      return UnifiedSourceKind.asmrOne;
    }

    return null;
  }

  String? _defaultDetailUrl(UnifiedSourceKind source, Work work) {
    return switch (source) {
      UnifiedSourceKind.asmrOne =>
        'https://www.asmr.one/work/${work.sourceId ?? work.id}',
      UnifiedSourceKind.hentaiAsmr => work.sourceId == null
          ? null
          : 'https://hentaiasmr.moe/${work.sourceId!.toLowerCase()}.html',
      UnifiedSourceKind.japaneseAsmr => null,
      UnifiedSourceKind.asmr18 => work.sourceId == null
          ? null
          : 'https://asmr18.fans/boys/' +
              work.sourceId!.toLowerCase() +
              '/',
      UnifiedSourceKind.eroVoice => null,
      UnifiedSourceKind.asmrHentaiNet => null,
    };
  }

  UnifiedWorkBundle _normalizeCanonicalWork(UnifiedWorkBundle bundle) {
    if (!bundle.canonicalKey.startsWith('id:')) return bundle;
    final stableId = SourceHtmlParser.stableUnifiedWorkId(
      bundle.canonicalKey.substring(3),
    );
    if (bundle.work.id == stableId) return bundle;
    return UnifiedWorkBundle(
      work: bundle.work.copyWith(id: stableId),
      canonicalKey: bundle.canonicalKey,
      sources: bundle.sources,
    );
  }

  void _store(UnifiedWorkBundle bundle, {Iterable<int> aliases = const []}) {
    _byWorkId[bundle.work.id] = bundle;
    for (final alias in aliases) {
      _byWorkId[alias] = bundle;
    }
    _byCanonicalKey[bundle.canonicalKey] = bundle;
  }

  void clear() {
    _details.clear();
    _catalog = Expando<UnifiedWorkBundle>();
    _byWorkId.clear();
    _byCanonicalKey.clear();
  }
}
