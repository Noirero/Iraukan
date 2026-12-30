import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/work.dart';
import '../sources/catalog_filter.dart';
import '../sources/unified_source_models.dart';
import '../sources/unified_source_provider.dart';
import '../sources/unified_source_registry.dart';
import '../widgets/catalog_controls.dart';
import '../widgets/privacy_blur_cover.dart';
import 'search_screen.dart';
import 'unified_work_detail_screen.dart';

/// Primary search experience for Hiraukan.
///
/// Search is intentionally source-agnostic by default. The previous Kikoeru
/// query-builder remains available as Advanced Search for users who need its
/// tag/circle/VA syntax and server-specific filters.
class UnifiedSearchScreen extends ConsumerStatefulWidget {
  const UnifiedSearchScreen({super.key, this.pickerTitle, this.pickerMessage, this.resultBuilder});

  final String? pickerTitle;
  final String? pickerMessage;
  final Widget Function(Work)? resultBuilder;

  @override
  ConsumerState<UnifiedSearchScreen> createState() =>
      _UnifiedSearchScreenState();
}

class _UnifiedSearchScreenState extends ConsumerState<UnifiedSearchScreen> {
  static const int _pageSize = 40;

  final TextEditingController _controller = TextEditingController();
  final Set<UnifiedSourceKind> _selectedSources = <UnifiedSourceKind>{};

  List<Work> _results = const [];
  List<Work>? _beforePartialPage;
  Map<UnifiedSourceKind, UnifiedSourceHealth> _health = const {};
  bool _loading = false;
  bool _loadingMore = false;
  bool _hasMore = false;
  int _page = 1;
  String _appliedKeyword = '';
  Set<UnifiedSourceKind> _appliedSources = const {};
  int _generation = 0;
  UnifiedSearchStatus? _status;
  UnifiedSearchStatus? _paginationIssue;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _startSearch(String keyword) async {
    final adapters = ref.read(unifiedSourceServiceProvider).adapters;
    final filter = ref.read(catalogFilterProvider);
    setState(() {
      _generation++;
      _appliedKeyword = keyword;
      _appliedSources = Set.unmodifiable({
        for (final adapter in adapters)
          if (filter.allows(adapter.kind) && (_selectedSources.isEmpty ||
              _selectedSources.contains(adapter.kind)))
            adapter.kind,
      });
      _page = 1;
      _hasMore = _loading = _loadingMore = false;
      _status = _paginationIssue = null;
      _results = const [];
      _beforePartialPage = null;
      _health = const {};
    });
    if (keyword.isNotEmpty) await _loadPage(1);
  }

  Future<void> _loadPage(int nextPage) async {
    if (_loading || _loadingMore) return;
    final generation = _generation;
    bool isCurrent() => mounted && generation == _generation;
    final append = nextPage > 1;
    setState(() {
      _loadingMore = append;
      _loading = !append;
    });

    try {
      final page = await ref.read(unifiedSourceServiceProvider).search(
            keyword: _appliedKeyword,
            page: nextPage,
            pageSize: _pageSize,
            enabledSources: _appliedSources,
            filter: ref.read(catalogFilterProvider),
            shouldRegisterResults: isCurrent,
          );
      if (!isCurrent()) return;

      final status = page.status;
      setState(() {
        _health = page.health;
        final retryFirst = !append && _status == UnifiedSearchStatus.partialFailure;
        final complete = status == UnifiedSearchStatus.complete;
        final keep = append || (retryFirst && _page > 1) || !complete;
        // Once the retry succeeds, use its site order rather than the order
        // in which healthy and recovered sources happened to arrive.
        if (append && !complete) _beforePartialPage ??= _results;
        final previous = append && complete ? _beforePartialPage ?? _results : _results;
        _results = keep
            ? UnifiedSourceRegistry.instance.mergeCatalogRows(previous, page.works)
            : page.works;
        if (append) {
          if (status != UnifiedSearchStatus.complete) {
            // Keep the valid results, but don't advance past an incomplete page.
            _paginationIssue = status;
            return;
          }
          _paginationIssue = null;
          _beforePartialPage = null;
        } else {
          _status = _results.isNotEmpty && status == UnifiedSearchStatus.failed
              ? UnifiedSearchStatus.partialFailure
              : status;
          if (retryFirst && _page > 1) return;
          if (keep && status != UnifiedSearchStatus.complete) {
            _hasMore |= page.hasMore;
            return;
          }
          _paginationIssue = null;
        }
        _page = nextPage;
        _hasMore = page.hasMore;
      });
    } catch (_) {
      if (!isCurrent()) return;
      setState(() {
        if (append) {
          _paginationIssue = UnifiedSearchStatus.failed;
        } else {
          _status = _results.isEmpty ? UnifiedSearchStatus.failed : UnifiedSearchStatus.partialFailure;
        }
      });
    } finally {
      if (isCurrent()) {
        setState(() => _loading = _loadingMore = false);
      }
    }
  }

  void _toggleSource(UnifiedSourceKind source) {
    if (!_selectedSources.add(source)) {
      _selectedSources.remove(source);
    }
    _startSearch(_appliedKeyword);
  }

  void _clearSourceFilters() {
    _selectedSources.clear();
    _startSearch(_appliedKeyword);
  }

  @override
  Widget build(BuildContext context) {
    final copy = _SearchCopy.of(context);
    final filter = ref.watch(catalogFilterProvider);
    ref.listen(catalogFilterProvider, (_, next) => _startSearch(_appliedKeyword));
    ref.listen(unifiedSourceServiceProvider, (_, next) => _startSearch(_appliedKeyword));
    final hidden = _selectedSources.any((source) => !filter.allows(source));
    final availableSources = ref
        .watch(unifiedSourceServiceProvider)
        .adapters
        .map((adapter) => adapter.kind)
        .where(filter.allows)
        .toSet();
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.pickerTitle ?? copy.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        scrolledUnderElevation: 0,
        actions: widget.resultBuilder != null ? null : [
          TextButton.icon(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const SearchScreen(),
              ),
            ),
            icon: const Icon(Icons.tune_rounded, size: 18),
            label: Text(copy.advanced),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, constraints) => Column(
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: constraints.maxHeight * 0.62,
              ),
              child: SingleChildScrollView(
                child: Material(
                  color: scheme.surface,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TextField(
                          controller: _controller,
                          textInputAction: TextInputAction.search,
                          autofocus: widget.resultBuilder != null,
                          onSubmitted: (text) => _startSearch(text.trim()),
                          decoration: InputDecoration(
                            hintText: copy.hint,
                            prefixIcon: const Icon(Icons.search_rounded),
                            suffixIcon: IconButton(
                              tooltip: copy.search,
                              onPressed: () =>
                                  _startSearch(_controller.text.trim()),
                              icon: const Icon(Icons.arrow_forward_rounded),
                            ),
                            filled: true,
                            fillColor: scheme.surfaceContainerHigh,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(18),
                              borderSide: BorderSide.none,
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),
                        CatalogControls(
                          hidden: hidden,
                          count: _appliedKeyword.isEmpty
                              ? null
                              : _results.length,
                        ),
                        Wrap(
                          alignment: WrapAlignment.spaceBetween,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              copy.sources,
                              style: Theme.of(context).textTheme.labelLarge
                                  ?.copyWith(fontWeight: FontWeight.w700),
                            ),
                            if (_selectedSources.isNotEmpty)
                              TextButton(
                                onPressed: _clearSourceFilters,
                                child: Text(copy.allSources),
                              ),
                          ],
                        ),
                        if (availableSources.isNotEmpty)
                          SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: [
                                for (final source in UnifiedSourceKind.values)
                                  if (availableSources.contains(source))
                                    Padding(
                                      padding: const EdgeInsets.only(right: 8),
                                      child: FilterChip(
                                        selected: _selectedSources.contains(
                                          source,
                                        ),
                                        label: Text(source.label),
                                        avatar: _healthDot(source),
                                        onSelected: (_) =>
                                            _toggleSource(source),
                                      ),
                                    ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            Divider(
              height: 1,
              color: scheme.outlineVariant.withValues(alpha: 0.4),
            ),
            Expanded(
              child: hidden && _appliedSources.isEmpty
                  ? const SizedBox.shrink()
                  : _buildBody(copy, availableSources.isEmpty),
            ),
          ],
        ),
      ),
    );
  }

  Widget? _healthDot(UnifiedSourceKind source) {
    final health = _health[source];
    if (health == null || health == UnifiedSourceHealth.unknown) return null;

    final color = switch (health) {
      UnifiedSourceHealth.healthy => Colors.green,
      UnifiedSourceHealth.degraded => Colors.orange,
      UnifiedSourceHealth.broken => Colors.red,
      UnifiedSourceHealth.unknown => Colors.grey,
    };
    return Icon(Icons.circle, size: 9, color: color);
  }

  Widget _buildBody(_SearchCopy copy, bool noActiveSources) {
    if (_loading && _results.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_status == UnifiedSearchStatus.noSources ||
        (_appliedKeyword.isEmpty && noActiveSources)) {
      return Center(child: Text(copy.noSources, textAlign: TextAlign.center));
    }

    if (_status == UnifiedSearchStatus.failed) {
      return _MessageState(
        icon: Icons.cloud_off_rounded,
        title: copy.failed,
        message: copy.failedMessage,
        actionLabel: copy.retry,
        onAction: () => _loadPage(1),
      );
    }

    if (_appliedKeyword.isEmpty) {
      return _MessageState(
        icon: Icons.travel_explore_rounded,
        title: copy.emptyTitle,
        message: widget.pickerMessage ?? copy.emptyMessage,
      );
    }

    final partial = _status == UnifiedSearchStatus.partialFailure ||
        _paginationIssue == UnifiedSearchStatus.partialFailure;
    if (_results.isEmpty && !_hasMore) {
      return _MessageState(
        icon: Icons.search_off_rounded,
        title: partial ? copy.partialFailure : copy.noResults,
        message: partial ? copy.partialEmptyMessage : copy.noResultsMessage,
        actionLabel: partial ? copy.retry : null,
        onAction: partial ? () => _loadPage(1) : null,
      );
    }

    final showEmpty = _results.isEmpty && _paginationIssue == null && !_loadingMore;
    final showNotice = partial || showEmpty;
    final results = ListView.separated(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 120),
      itemCount: _results.length + (_hasMore ? 1 : 0) + (showNotice ? 1 : 0),
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (context, row) {
        if (showNotice && row == 0) {
          return Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (partial) Text(copy.partialFailure),
              if (_status == UnifiedSearchStatus.partialFailure)
                TextButton(onPressed: () => _loadPage(1), child: Text(copy.retry)),
              if (showEmpty) Text(partial ? copy.partialEmptyMessage : copy.noResults),
            ],
          );
        }
        final index = row - (showNotice ? 1 : 0);
        if (index >= _results.length) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Column(
              children: [
                if (_paginationIssue != null &&
                    _paginationIssue != UnifiedSearchStatus.partialFailure)
                  Text(copy.pageFailed),
                if (_loadingMore)
                  const CircularProgressIndicator()
                else
                  FilledButton.tonalIcon(
                    onPressed: () => _loadPage(_page + 1),
                    icon: Icon(_paginationIssue == null
                        ? Icons.expand_more_rounded
                        : Icons.refresh_rounded),
                    label: Text(
                      _paginationIssue == null ? copy.loadMore : copy.retry,
                    ),
                  ),
              ],
            ),
          );
        }
        final work = _results[index];
        return widget.resultBuilder?.call(work) ?? _UnifiedSearchResultTile(work: work);
      },
    );
    return RefreshIndicator(
      onRefresh: () => _loadPage(_paginationIssue != null ? _page + 1 : 1),
      child: results,
    );
  }
}

class _UnifiedSearchResultTile extends StatelessWidget {
  const _UnifiedSearchResultTile({required this.work});

  final Work work;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final bundle = UnifiedSourceRegistry.instance.catalogBundle(work) ??
        UnifiedSourceRegistry.instance.ensureFromWork(work);
    final sourceLabels = (bundle?.sources ?? const <UnifiedSourceRef>[])
        .map((source) => source.source.label)
        .toSet()
        .join(' · ');
    final cover = bundle?.coverUrl ??
        (work.images?.isNotEmpty == true ? work.images!.first : null);

    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      color: scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(
          color: scheme.outlineVariant.withValues(alpha: 0.32),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => UnifiedWorkDetailScreen(work: work),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: SizedBox(
                  width: 72,
                  height: 72,
                  child: PrivacyBlurCover(
                    child: _Cover(url: cover),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      work.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w800,
                        height: 1.2,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      [
                        if (work.name?.trim().isNotEmpty == true) work.name!,
                        work.displayId,
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 7),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        _SmallBadge(
                          icon: Icons.language_rounded,
                          label: sourceLabels.isEmpty ? 'Hiraukan' : sourceLabels,
                        ),
                        if (work.hasSubtitle == true)
                          const _SmallBadge(
                            icon: Icons.subtitles_outlined,
                            label: 'CC',
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 4),
              Icon(Icons.chevron_right_rounded, color: scheme.onSurfaceVariant),
            ],
          ),
        ),
      ),
    );
  }
}

class _Cover extends StatelessWidget {
  const _Cover({required this.url});

  final String? url;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final parsed = url == null ? null : Uri.tryParse(url!);
    if (parsed == null || !(parsed.isScheme('http') || parsed.isScheme('https'))) {
      return ColoredBox(
        color: scheme.surfaceContainerHighest,
        child: Icon(Icons.graphic_eq_rounded, color: scheme.primary, size: 30),
      );
    }

    return Image.network(
      url!,
      fit: BoxFit.cover,
      errorBuilder: (_, __, ___) => ColoredBox(
        color: scheme.surfaceContainerHighest,
        child: Icon(Icons.graphic_eq_rounded, color: scheme.primary, size: 30),
      ),
    );
  }
}

class _SmallBadge extends StatelessWidget {
  const _SmallBadge({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
      decoration: BoxDecoration(
        color: scheme.primary.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: scheme.primary),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              label,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: scheme.primary,
                    fontWeight: FontWeight.w700,
                  ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MessageState extends StatelessWidget {
  const _MessageState({
    required this.icon,
    required this.title,
    required this.message,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final String title;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: SingleChildScrollView(child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 52, color: scheme.primary),
              const SizedBox(height: 14),
              Text(
                title,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
              ),
              const SizedBox(height: 7),
              Text(
                message,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                      height: 1.4,
                    ),
              ),
              if (onAction != null && actionLabel != null) ...[
                const SizedBox(height: 16),
                FilledButton.tonal(
                  onPressed: onAction,
                  child: Text(actionLabel!),
                ),
              ],
            ],
          ),
        ),
      )),
    );
  }
}

class _SearchCopy {
  const _SearchCopy({
    required this.title,
    required this.advanced,
    required this.hint,
    required this.search,
    required this.sources,
    required this.allSources,
    required this.noSources,
    required this.failed,
    required this.failedMessage,
    required this.partialFailure,
    required this.partialEmptyMessage,
    required this.pageFailed,
    required this.retry,
    required this.emptyTitle,
    required this.emptyMessage,
    required this.noResults,
    required this.noResultsMessage,
    required this.loadMore,
  });

  final String title;
  final String advanced;
  final String hint;
  final String search;
  final String sources;
  final String allSources;
  final String noSources;
  final String failed;
  final String failedMessage;
  final String partialFailure;
  final String partialEmptyMessage;
  final String pageFailed;
  final String retry;
  final String emptyTitle;
  final String emptyMessage;
  final String noResults;
  final String noResultsMessage;
  final String loadMore;

  static _SearchCopy of(BuildContext context) {
    if (Localizations.localeOf(context).languageCode == 'id') {
      return const _SearchCopy(
        title: 'Pencarian',
        advanced: 'Lanjutan',
        hint: 'Cari karya, circle, VA, tag, atau RJ…',
        search: 'Cari',
        sources: 'Sumber',
        allSources: 'Semua sumber',
        noSources: 'Belum ada sumber audio yang aktif.',
        failed: 'Pencarian gagal',
        failedMessage: 'Sumber tidak dapat dimuat. Coba lagi.',
        partialFailure: 'Sebagian sumber gagal',
        partialEmptyMessage:
            'Sumber yang berhasil dimuat tidak menemukan karya pada halaman ini.',
        pageFailed: 'Tidak dapat memuat hasil berikutnya',
        retry: 'Coba lagi',
        emptyTitle: 'Cari di semua sumber Hiraukan',
        emptyMessage:
            'Secara default Hiraukan mencari di semua sumber audio yang aktif dan menggabungkan hasilnya.',
        noResults: 'Tidak ada hasil',
        noResultsMessage: 'Coba kata kunci lain atau ubah filter sumber.',
        loadMore: 'Muat lebih banyak',
      );
    }

    return const _SearchCopy(
      title: 'Search',
      advanced: 'Advanced',
      hint: 'Search works, circles, voice actors, tags, or RJ…',
      search: 'Search',
      sources: 'Sources',
      allSources: 'All sources',
      noSources: 'No audio sources are enabled yet.',
      failed: 'Search failed',
      failedMessage: 'Could not load the sources. Try again.',
      partialFailure: 'Some sources failed',
      partialEmptyMessage:
          'The sources that responded found no works on this page.',
      pageFailed: 'Could not load more results',
      retry: 'Retry',
      emptyTitle: 'Search across Hiraukan',
      emptyMessage:
          'Hiraukan searches every enabled audio source by default and merges the results into one view.',
      noResults: 'No results',
      noResultsMessage: 'Try another keyword or change the source filters.',
      loadMore: 'Load more',
    );
  }
}
