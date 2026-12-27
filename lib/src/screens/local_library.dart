import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import '../models/local_download_work.dart';
import '../models/local_work_mark.dart';
import '../providers/auth_provider.dart';
import '../providers/library_display_provider.dart';
import '../providers/local_collections_provider.dart';
import '../providers/local_library_provider.dart';
import '../providers/local_work_marks_provider.dart';
import '../sources/unified_source_models.dart';
import '../sources/unified_source_registry.dart';
import '../utils/source_request_headers.dart';
import '../utils/string_utils.dart';
import '../utils/work_cover_prefetch.dart';
import '../widgets/enhanced_work_card.dart';
import '../widgets/floating_feed_toolbar.dart';
import '../widgets/history_work_card.dart';
import '../widgets/privacy_blur_cover.dart';
import '../widgets/review_progress_dialog.dart';
import '../widgets/unified_work_library_actions.dart';
import '../widgets/virtualized_sliver_collection.dart';
import 'downloads_screen.dart';
import 'local_collections_screen.dart';
import 'offline_work_detail_screen.dart';
import 'unified_work_detail_screen.dart';
import 'work_detail_screen.dart';

String _markLabel(BuildContext context, LocalMarkStatus status) {
  if (Localizations.localeOf(context).languageCode == 'id') {
    return switch (status) {
      LocalMarkStatus.marked => 'Ditandai',
      LocalMarkStatus.listening => 'Sedang didengarkan',
      LocalMarkStatus.listened => 'Sudah didengarkan',
      LocalMarkStatus.replay => 'Dengarkan ulang',
      LocalMarkStatus.postponed => 'Ditunda',
    };
  }
  return ReviewProgressDialog.getProgressLabel(status.name, context);
}

class LocalLibrary extends ConsumerStatefulWidget {
  const LocalLibrary({super.key, required this.onBrowse});
  final VoidCallback onBrowse;

  @override
  ConsumerState<LocalLibrary> createState() => _LocalLibraryState();
}

class _LocalLibraryState extends ConsumerState<LocalLibrary> with WidgetsBindingObserver {
  LibraryTab tab = LibraryTab.favorites;
  LibraryOrder order = LibraryOrder.added;
  LocalMarkStatus? status;
  UnifiedSourceKind? source;
  int? rating;
  String? folder;
  String query = '';
  bool searching = false, offline = false, unfinished = false, includeMarks = false;

  bool get id => Localizations.localeOf(context).languageCode == 'id';
  String t(String indonesian, String english) => id ? indonesian : english;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) ref.invalidate(libraryDownloadsProvider);
  }

  void _reset() {
    status = null;
    source = null;
    rating = null;
    offline = unfinished = includeMarks = false;
    order = LibraryOrder.added;
  }

  void _filters() {
    final labels = [
      t('Terbaru ditambah', 'Recently added'),
      t('Terakhir diputar', 'Recently played'),
      t('Judul', 'Title'),
      'Rating',
      t('Ukuran unduhan', 'Download size'),
    ];
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheet) => StatefulBuilder(
        builder: (context, update) {
          void change(VoidCallback action) {
            setState(action);
            update(() {});
          }

          Widget options<T>(
            String title,
            List<T> values,
            T current,
            String Function(T) label,
            ValueChanged<T> select,
          ) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: Theme.of(context).textTheme.titleMedium),
              Wrap(
                spacing: 6,
                children: [
                  for (final value in values)
                    ChoiceChip(
                      label: Text(label(value)),
                      selected: current == value,
                      onSelected: (_) => change(() => select(value)),
                    ),
                ],
              ),
              const SizedBox(height: 12),
            ],
          );
          final all = t('Semua', 'All');
          return SafeArea(
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.all(16),
              children: [
                options(
                  t('Urutkan', 'Sort by'),
                  LibraryOrder.values,
                  order,
                  (o) => labels[o.index],
                  (v) => order = v,
                ),
                options<int?>(
                  t('Rating pribadi', 'Personal rating'),
                  [null, 1, 2, 3, 4, 5],
                  rating,
                  (r) => r == null ? all : '$r ★',
                  (v) => rating = v,
                ),
                options<UnifiedSourceKind?>(
                  t('Sumber', 'Source'),
                  [null, ...UnifiedSourceKind.values],
                  source,
                  (s) => s?.label ?? all,
                  (v) => source = v,
                ),
                if (tab == LibraryTab.favorites)
                  SwitchListTile(
                    title: Text(
                      t(
                        'Sertakan Mark dan rating tanpa favorit',
                        'Include marks and ratings outside favorites',
                      ),
                    ),
                    value: includeMarks,
                    onChanged: (v) => change(() => includeMarks = v),
                  ),
                SwitchListTile(
                  title: Text(t('Audio offline saja', 'Offline audio only')),
                  value: offline,
                  onChanged: (v) => change(() => offline = v),
                ),
                SwitchListTile(
                  title: Text(t('Belum selesai', 'Unfinished')),
                  value: unfinished,
                  onChanged: (v) => change(() => unfinished = v),
                ),
                Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 12,
                  children: [
                    TextButton(onPressed: () => change(_reset), child: Text(t('Atur ulang', 'Reset'))),
                    FilledButton(onPressed: () => Navigator.pop(sheet), child: Text(t('Selesai', 'Done'))),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final entries = ref.watch(localLibraryProvider);
    final marks = ref.watch(localWorkMarksProvider);
    final collections = ref.watch(localCollectionsProvider);
    final history = ref.watch(libraryHistoryProvider);
    final downloads = ref.watch(libraryDownloadsProvider);
    final sizes = <UnifiedSourceKind, int>{};
    if (tab == LibraryTab.downloads) {
      for (final d in downloads.valueOrNull ?? <LibraryDownload>[]) {
        if (d.bytes > 0) sizes[d.source] = (sizes[d.source] ?? 0) + d.bytes;
      }
    }
    final layout = ref.watch(libraryLayoutProvider);
    final folders = collections.collections;
    final selected = tab == LibraryTab.collections && folders.any((f) => f.id == folder) ? folder : null;
    final rows = entries.where((e) => e.belongs(tab, folder: selected, includeMarks: includeMarks)).toList();
    final visible =
        rows
            .where(
              (e) => e.matches(
                query: query,
                status: status,
                source: source,
                rating: rating,
                offline: offline,
                unfinished: unfinished,
              ),
            )
            .toList()
          ..sort((a, b) => a.compare(b, order, tab, selected));
    final labels = [
      t('Favorit', 'Favorites'),
      t('Koleksi', 'Collections'),
      t('Riwayat', 'History'),
      t('Unduhan', 'Downloads'),
    ];
    const icons = [Icons.favorite, Icons.folder, Icons.history, Icons.download_done];
    final all = t('Semua', 'All');
    final pads = FloatingToolbarLayout.horizontalPadding(context);
    final loading =
        marks.isLoading ||
        collections.isLoading ||
        (tab == LibraryTab.history && history.isLoading) ||
        (tab == LibraryTab.downloads && downloads.isLoading);
    final error = marks.error != null || collections.error != null || history.hasError || downloads.hasError;
    final tools = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        FloatingFeedToolbar(
          collapseModesWhenNeeded: false,
          modeActions: [
            for (final item in LibraryTab.values)
              FloatingFeedModeAction(
                icon: icons[item.index],
                isSelected: tab == item,
                label:
                    '${labels[item.index]} · ${entries.where((e) => e.belongs(item, includeMarks: includeMarks)).length}',
                onPressed: () => setState(() => tab = item),
              ),
          ],
          toolActions: const [],
        ),
        const SizedBox(height: 8),
        FloatingFeedToolbar(
          modeActions: [
            for (final mark in [null, ...LocalMarkStatus.values])
              FloatingFeedModeAction(
                icon: mark == null ? Icons.all_inclusive : ReviewProgressDialog.getProgressIcon(mark.name),
                label:
                    '${mark == null ? all : _markLabel(context, mark)} · ${mark == null ? rows.length : rows.where((e) => e.mark?.status == mark).length}',
                isSelected: status == mark,
                onPressed: () => setState(() => status = mark),
              ),
          ],
          toolActions: [
            FloatingFeedToolAction(
              icon: layout.icon,
              tooltip:
                  '${t("Tampilan", "Layout")}: ${id ? layout.id : layout.en} → ${id ? layout.next.id : layout.next.en}',
              onPressed: () => ref.read(libraryLayoutProvider.notifier).select(layout.next),
            ),
            FloatingFeedToolAction(
              icon: Icons.search,
              tooltip: t('Cari', 'Search'),
              isSelected: searching,
              onPressed: () => setState(() {
                searching = !searching;
                query = '';
              }),
            ),
            FloatingFeedToolAction(
              icon: Icons.tune,
              tooltip: t('Filter dan urutan', 'Filter and sort'),
              isSelected:
                  offline ||
                  unfinished ||
                  source != null ||
                  rating != null ||
                  includeMarks ||
                  order != LibraryOrder.added,
              onPressed: _filters,
            ),
          ],
        ),
        if (sizes.isNotEmpty)
          Wrap(spacing: 12, children: [
            for (final item in sizes.entries)
              Text('${item.key.label} · ${formatBytes(item.value)}', style: Theme.of(context).textTheme.bodySmall),
          ]),
        if (searching)
          TextField(
            autofocus: true,
            onChanged: (value) => setState(() => query = value),
            decoration: InputDecoration(
              labelText: t('Judul, RJ, circle, pengisi suara, tag', 'Title, RJ, circle, voice actor, tag'),
            ),
          ),
        if (tab == LibraryTab.collections)
          Row(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final f in [null, ...folders])
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: ChoiceChip(
                            label: Text(f == null ? all : '${f.name} · ${f.works.length}'),
                            selected: selected == f?.id,
                            onSelected: (_) => setState(() => folder = f?.id),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              IconButton(
                icon: const Icon(Icons.create_new_folder_outlined),
                tooltip: t('Kelola folder', 'Manage folders'),
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(builder: (_) => const LocalCollectionsScreen()),
                ),
              ),
            ],
          ),
        if (error) Text(t('Sebagian data tidak dapat dimuat.', 'Some data could not be loaded.')),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final count = switch (layout) {
          LibraryLayout.list => 1,
          LibraryLayout.dense => (constraints.maxWidth / 114).round().clamp(2, 9),
          _ => (constraints.maxWidth / 184).round().clamp(2, 6),
        };
        return Column(
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: constraints.maxHeight * .65),
              child: SingleChildScrollView(
                padding: EdgeInsets.symmetric(horizontal: pads),
                child: tools,
              ),
            ),
            Expanded(
              child: VirtualizedSliverCollection<LibraryEntry>(
                key: ValueKey((tab, selected, layout)),
                items: visible,
                itemId: (e) => e.key,
                padding: EdgeInsets.fromLTRB(pads, 12, pads, 128),
                showEndIndicator: false,
                isInitialLoading: loading && visible.isEmpty,
                layout: VirtualizedCollectionLayout.masonry,
                masonryCrossAxisCount: count,
                masonryMainAxisSpacing: 12,
                masonryCrossAxisSpacing: 10,
                emptyBuilder: (_) => Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(t('Tidak ada karya', 'No works found')),
                      FilledButton.tonalIcon(
                        onPressed: widget.onBrowse,
                        icon: const Icon(Icons.explore_outlined),
                        label: Text(t('Jelajah', 'Browse')),
                      ),
                    ],
                  ),
                ),
                itemBuilder: (_, entry, index) => _LibraryCard(
                  entry,
                  layout,
                  count,
                  selected ?? (tab == LibraryTab.collections ? entry.folders.keys.singleOrNull : null),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _LibraryCard extends ConsumerWidget {
  const _LibraryCard(this.entry, this.layout, this.count, this.folder);
  final LibraryEntry entry;
  final LibraryLayout layout;
  final int count;
  final String? folder;

  void _open(BuildContext context, {bool download = false}) {
    final audio = entry.audio;
    final work = entry.work;
    final children = audio?.task.workMetadata?['children'];
    if (!download && audio != null) {
      Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => OfflineWorkDetailScreen(
            work: audio.work,
            source: audio.source,
            localCoverPath: audio.cover,
            localWorkDirPath: audio.directory,
            fileTree: children is List ? children : const [],
          ),
        ),
      );
      return;
    }
    if (work is LocalDownloadWork) {
      Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const DownloadsScreen()));
      return;
    }
    final origin = UnifiedSourceRegistry.sourceForUrl(work.sourceUrl);
    final source = download
        ? origin?.canDownload == true
              ? origin
              : entry.sources.where((s) => s.canDownload).firstOrNull
        : null;
    if (source == UnifiedSourceKind.asmrOne && work.id > 0) {
      Navigator.push(
        context,
        MaterialPageRoute<void>(builder: (_) => WorkDetailScreen(work: work, chooseDownloads: true)),
      );
      return;
    }
    UnifiedSourceRegistry.instance.ensureFromWork(work, origin: source);
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => UnifiedWorkDetailScreen(work: work, historySource: source, chooseDownloads: download),
      ),
    );
  }

  Future<void> _actions(BuildContext context, WidgetRef ref, bool id) async {
    final work = entry.work;
    final notifier = ref.read(localWorkMarksProvider.notifier);
    final messenger = ScaffoldMessenger.of(context);
    final collections = ref.read(localCollectionsProvider.notifier);
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (sheet) => Consumer(
        builder: (context, sheetRef, _) {
          sheetRef.watch(localWorkMarksProvider);
          final current = notifier.markFor(work);
          final targets = sheetRef
              .watch(localCollectionsProvider)
              .collections
              .where((f) => f.id != folder && !collections.contains(f.id, work));
          return SafeArea(
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.all(16),
              children: [
                UnifiedWorkLibraryActions(work: work, explicitRemoval: true),
                const SizedBox(height: 12),
                Text(S.of(context).markButton, style: Theme.of(context).textTheme.titleMedium),
                Wrap(
                  spacing: 6,
                  children: [
                    for (final status in LocalMarkStatus.values)
                      ChoiceChip(
                        label: Text(_markLabel(context, status)),
                        selected: current?.status == status,
                        onSelected: (v) async {
                          Navigator.pop(sheet);
                          try {
                            await notifier.setStatus(work, v ? status : null);
                          } catch (_) {
                            if (messenger.mounted) _failure(messenger, id);
                          }
                        },
                      ),
                  ],
                ),
                if (folder != null && targets.isNotEmpty)
                  ExpansionTile(
                    leading: const Icon(Icons.drive_file_move_outline),
                    title: Text(id ? 'Pindahkan ke' : 'Move to'),
                    children: [
                      for (final target in targets)
                        ListTile(
                          title: Text(target.name),
                          onTap: () async {
                            Navigator.pop(sheet);
                            try {
                              await collections.moveWork(folder!, target.id, work);
                            } catch (_) {
                              if (messenger.mounted) _failure(messenger, id);
                            }
                          },
                        ),
                    ],
                  ),
                if (work is! LocalDownloadWork && entry.sources.any((s) => s.canDownload))
                  ListTile(
                    leading: const Icon(Icons.download_outlined),
                    title: Text(id ? 'Unduh file' : 'Download files'),
                    onTap: () {
                      Navigator.pop(sheet);
                      _open(context, download: true);
                    },
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  void _failure(ScaffoldMessengerState messenger, bool id) => messenger.showSnackBar(
    SnackBar(content: Text(id ? 'Gagal menyimpan perubahan' : 'Could not save changes')),
  );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final id = Localizations.localeOf(context).languageCode == 'id';
    final work = entry.work;
    final scheme = Theme.of(context).colorScheme;
    final tags = work.tags ?? const [];
    final compact = ref.watch(libraryTagsProvider) == LibraryTags.compact;
    final coverOnly = layout == LibraryLayout.cover;
    final missing = entry.downloads.isEmpty && ref.watch(libraryDownloadsProvider).asData != null;
    final notDownloaded = id ? 'Belum diunduh' : 'Not downloaded';
    final mark = entry.mark;
    final local = entry.downloads.map((d) => d.cover).nonNulls.firstOrNull;
    final width = resolveWorkCoverCacheWidth(
      context,
      crossAxisCount: count,
      isListCard: layout == LibraryLayout.list,
    );
    final auth = ref.watch(authProvider.select((a) => (a.host ?? '', a.token ?? '')));
    final url = work.images?.firstOrNull;
    final fallback = ColoredBox(
      color: scheme.surfaceContainerHighest,
      child: Icon(Icons.audiotrack, color: scheme.onSurfaceVariant),
    );
    Widget network() {
      final uri = Uri.tryParse(url ?? '');
      final remote =
          url != null &&
          uri != null &&
          uri.host.isNotEmpty &&
          uri.userInfo.isEmpty &&
          (uri.scheme == 'http' || uri.scheme == 'https');
      if (!remote && (auth.$1.isEmpty || !entry.sources.contains(UnifiedSourceKind.asmrOne))) return fallback;
      return CachedNetworkImage(
        imageUrl: remote ? url : work.getCoverImageUrl(auth.$1, token: auth.$2),
        httpHeaders: remote ? sourceImageHeadersFor(url) : null,
        memCacheWidth: width,
        fit: BoxFit.cover,
        errorWidget: (_, _, _) => fallback,
      );
    }

    Widget pill(String label, {bool accent = false}) => Container(
      decoration: ShapeDecoration(
        shape: const StadiumBorder(),
        color: accent ? scheme.primaryContainer : scheme.surfaceContainerHighest,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      child: Text(
        label,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(
          context,
        ).textTheme.labelSmall?.copyWith(color: accent ? scheme.onPrimaryContainer : scheme.onSurfaceVariant),
      ),
    );
    final metadata = [
      if (work.rateAverage != null && work.rateAverage! > 0) '★ ${work.rateAverage}',
      if (work.price != null) S.of(context).priceInYen(work.price!),
    ];
    return WorkCardSurface(
      list: layout == LibraryLayout.list,
      onTap: () => _open(context),
      onLongPress: () => _actions(context, ref, id),
      cover: Semantics(
        label: coverOnly ? '${work.displayId} · ${work.title}' : null,
        child: Stack(
          fit: StackFit.expand,
          children: [
            PrivacyBlurCover(
              child: RepaintBoundary(
                child: local == null
                    ? network()
                    : Image.file(
                        File(local),
                        cacheWidth: width,
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => network(),
                      ),
              ),
            ),
            if (coverOnly && missing)
              Positioned(
                left: 6,
                right: 6,
                bottom: 6,
                child: Align(alignment: Alignment.bottomLeft, child: pill(notDownloaded)),
              ),
            if (!coverOnly && work is! LocalDownloadWork && (work.sourceId != null || work.id > 0))
              Positioned(
                top: 6,
                left: 6,
                right: 6,
                child: Align(alignment: Alignment.topLeft, child: pill(work.displayId, accent: true)),
              ),
          ],
        ),
      ),
      details: coverOnly
          ? null
          : Padding(
              padding: const EdgeInsets.all(8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    work.title,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.bold),
                  ),
                  if (work.circleTitle.isNotEmpty)
                    Text(work.circleTitle, style: Theme.of(context).textTheme.bodySmall),
                  if (metadata.isNotEmpty)
                    Text(metadata.join(' · '), style: TextStyle(color: scheme.primary)),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 4,
                    runSpacing: 4,
                    children: [
                      for (final s in entry.sources) pill(s.label, accent: true),
                      if (entry.sources.isEmpty) pill(id ? 'Sumber tak diketahui' : 'Unknown source'),
                      if (mark?.status != null) pill(_markLabel(context, mark!.status!), accent: true),
                      if (mark?.rating != null) pill('★ ${mark!.rating}/5', accent: true),
                      if (entry.audio != null)
                        pill('Offline', accent: true)
                      else if (entry.downloads.isNotEmpty)
                        pill(id ? 'Tanpa audio offline' : 'No offline audio')
                      else if (missing)
                        pill(notDownloaded),
                      if (entry.bytes > 0) pill(formatBytes(entry.bytes)),
                      for (final tag in tags.take(compact ? 2 : tags.length)) pill(tag.name),
                      if (compact && tags.length > 2) pill('+${tags.length - 2}'),
                    ],
                  ),
                  if (entry.canResume) ...[
                    Text(formatDuration(Duration(milliseconds: entry.history!.lastPositionMs))),
                    if (!entry.finished)
                      HistoryWorkCard(
                        record: entry.history!,
                        resumeLabel: id ? 'Lanjutkan mendengarkan' : 'Continue listening',
                      ),
                  ],
                ],
              ),
            ),
    );
  }
}
