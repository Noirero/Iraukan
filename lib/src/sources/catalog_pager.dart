import 'package:dio/dio.dart';

import '../services/log_service.dart';
import 'catalog_filter.dart';
import 'source_html_parser.dart';
import 'unified_source_models.dart';

/// The same adapter can back both a single-source and a combined Home feed.
/// Navigating or refreshing one must not advance or reset the other.
mixin PagedCatalog {
  final _feeds = <String, CatalogPager>{};

  CatalogPager pagerFor(String feed) => _feeds.putIfAbsent(feed, CatalogPager.new);

  // Keep diagnostics useful on the device's route without recording URLs,
  // response bodies, request headers or exception text.
  void reportCatalogFailure(UnifiedSourceKind source, int page, Object error, {bool reader = false}) {
    final status = error is DioException ? error.response?.statusCode : null;
    final reason = status != null
        ? 'HTTP $status'
        : error is DioException ? error.type.name : error.runtimeType;
    LogService.instance.warning(
      '${source.label} ${reader ? 'reader' : 'direct'} page $page: $reason',
      tag: 'Catalog',
    );
  }

  Future<SourceSearchPage> browse({
    required int page,
    required int pageSize,
    required String feed,
    CatalogFilter filter = CatalogFilter.all,
  });
}

/// A provider page is not an app page: it can have fewer usable rows, overlap
/// its predecessor, or contain multiple categories. Keep the unread tail and
/// first occurrences for navigation. Page one always starts a new traversal.
class CatalogPager {
  _Traversal? _current;

  Future<SourceSearchPage> read({
    required int page,
    required int pageSize,
    required int maxRounds,
    required Future<SourceSearchPage> Function(int) load,
    CatalogFilter filter = CatalogFilter.all,
    bool allowFullOverlap = false,
    bool keepPartialOnError = false,
  }) async {
    if (page <= 1 || _current == null) _current = _Traversal(load);
    final cursor = _current!;
    final end = page * pageSize;
    var interrupted = false;
    for (var round = 0; cursor.more && cursor.rows.length < end; round++) {
      if (round >= maxRounds) {
        throw StateError('Catalog page exceeds the request budget');
      }
      final next = cursor.next;
      final SourceSearchPage batch;
      try {
        batch = await cursor.load(next);
      } on Exception {
        if (!keepPartialOnError ||
            cursor != _current ||
            cursor.next != next ||
            cursor.rows.length <= end - pageSize) {
          rethrow;
        }
        // Keep the next site page reachable on retry, even beyond page one.
        interrupted = true;
        break;
      }
      if (cursor != _current || cursor.next != next) {
        throw StateError('Catalog request superseded');
      }
      final before = cursor.rows.length;
      // A failed category must not permanently advance the other categories
      // or cache a short page as if it were complete.
      final rows = batch.isPartial ? [...cursor.rows] : cursor.rows;
      final seen = batch.isPartial ? {...cursor.seen} : cursor.seen;
      final first = <String, SourceWorkCandidate>{};
      for (final candidate in batch.items) {
        final key =
            SourceHtmlParser.canonicalMatchKey(candidate.ref.canonicalId ?? candidate.work.sourceId) ??
            candidate.ref.localId;
        if (seen.contains(key)) continue;
        final prior = first[key];
        if (prior != null) {
          // Keep one slot per identity. When filtering, use the first rated
          // card at its actual position, with adult evidence taking priority.
          if (filter == CatalogFilter.all || _ratingRank(prior) >= _ratingRank(candidate)) continue;
          first.remove(key);
        }
        first[key] = candidate;
      }
      seen.addAll(first.keys);
      rows.addAll(first.values);
      if (batch.isPartial) {
        if (rows.length <= end - pageSize) throw StateError('Incomplete catalog page');
        return SourceSearchPage(
          items: rows.skip(end - pageSize).take(pageSize).toList(growable: false),
          totalCount: rows.length,
          hasMore: rows.length > end,
          isPartial: true,
        );
      }
      if (!allowFullOverlap && cursor.rows.length == before && batch.hasMore) {
        throw StateError('Catalog did not advance');
      }
      cursor.next++;
      cursor.more = batch.hasMore;
      cursor.snapshot |= batch.isSnapshot;
    }
    final rows = cursor.rows;
    return SourceSearchPage(
      items: rows.skip(end - pageSize).take(pageSize).toList(growable: false),
      // Only advertise pages we can reach, not an extrapolated archive size.
      totalCount: rows.length + (cursor.more ? 1 : 0),
      hasMore: !interrupted && (cursor.more || rows.length > end),
      isSnapshot: cursor.snapshot,
      isPartial: interrupted,
    );
  }

  int _ratingRank(SourceWorkCandidate item) {
    if (CatalogFilter.nsfw.accepts(item.work)) return 2;
    return CatalogFilter.sfw.accepts(item.work) ? 1 : 0;
  }
}

class _Traversal {
  _Traversal(this.load);
  final Future<SourceSearchPage> Function(int) load;
  final rows = <SourceWorkCandidate>[];
  final seen = <String>{};
  int next = 1;
  bool more = true;
  bool snapshot = false;
}
