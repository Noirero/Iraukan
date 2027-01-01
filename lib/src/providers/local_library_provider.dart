import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/download_task.dart';
import '../models/history_record.dart';
import '../models/local_collection.dart';
import '../models/local_download_work.dart';
import '../models/local_work_mark.dart';
import '../models/work.dart';
import '../services/download_file_path_service.dart';
import '../services/download_service.dart';
import '../services/history_database.dart';
import '../services/local_work_mark_service.dart';
import '../sources/source_html_parser.dart';
import '../sources/unified_source_models.dart';
import '../sources/unified_source_preferences.dart';
import '../sources/unified_source_registry.dart';
import '../utils/file_icon_utils.dart';
import '../widgets/unified_resource_files.dart';
import 'history_provider.dart';
import 'local_collections_provider.dart';
import 'local_work_marks_provider.dart';

enum LibraryTab { favorites, collections, history, downloads }

enum LibraryOrder { added, played, title, rating, size }

// The online history controller holds only the current page.
final libraryHistoryProvider = FutureProvider.autoDispose((ref) async {
  final history = ref.watch(
    historyProvider.select((s) => (records: s.records, totalCount: s.totalCount, error: s.error)),
  );
  if (history.error != null) throw StateError('History unavailable');
  if (history.records.length == history.totalCount) return history.records;
  return HistoryDatabase.instance.getAllHistory();
});

class LibraryDownload {
  LibraryDownload(Work snapshot, this.task, this.source)
    : work = source != UnifiedSourceKind.asmrOne && snapshot.sourceUrl == null && snapshot.sourceId == null
          ? LocalDownloadWork(id: snapshot.id, title: snapshot.title, source: source)
          : snapshot;
  final Work work;
  final DownloadTask task;
  final UnifiedSourceKind source;
  int bytes = 0;
  String? cover;
  String? directory;
  bool offline = false;
  late DateTime added = task.completedAt ?? task.createdAt;
}

// Ignore byte progress; only changes to completed files require verification.
final libraryDownloadsProvider = StreamProvider.autoDispose((ref) {
  final queue = ref.watch(unifiedDownloadsProvider);
  return Stream<List<DownloadTask>>.multi((stream) {
        final subscription = queue.tasksStream.listen(stream.add);
        stream.onCancel = subscription.cancel;
        stream.add(queue.tasks);
      })
      .map((tasks) => (queue.diskRevision, tasks.where((t) => t.status == DownloadStatus.completed).toList()))
      .distinct((a, b) => a.$1 == b.$1 && listEquals(a.$2, b.$2))
      .asyncMap((snapshot) => libraryDownloads(queue, snapshot.$2));
});

Future<List<LibraryDownload>> libraryDownloads(DownloadService queue, List<DownloadTask> tasks) async {
  final groups = <(int, UnifiedSourceKind), LibraryDownload>{};
  final bundles = UnifiedSourcePreferences.libraryBundles();
  final fileCheck = queue.libraryFileChecks();
  final checks = <(int, String), Future<bool> Function(String)>{};
  for (final task in tasks) {
    if (task.status != DownloadStatus.completed) continue;
    final source =
        UnifiedSourceKind.values.where((s) => task.hash?.startsWith('${s.id}:') == true).firstOrNull ??
        UnifiedSourceKind.asmrOne;
    final entry = groups.putIfAbsent((task.workId, source), () {
      var work = Work(id: task.workId, title: task.workTitle);
      final bundle = bundles[task.workId];
      final ref = bundle?.sources.where((s) => s.source == source).firstOrNull;
      if (ref != null && UnifiedSourceRegistry.sourceForUrl(ref.detailUrl) == source) {
        final code = SourceHtmlParser.canonicalMatchKey(ref.canonicalId);
        work = work.copyWith(
          sourceUrl: ref.detailUrl,
          name: ref.circle,
          sourceId:
              code != null &&
                  bundle!.canonicalKey == 'id:$code' &&
                  SourceHtmlParser.stableUnifiedWorkId(code) == task.workId
              ? ref.canonicalId
              : null,
          images: [if (ref.coverUrl != null) ref.coverUrl!],
        );
      }
      if (task.workMetadata != null) {
        try {
          final stored = Work.fromJson(jsonDecode(jsonEncode(task.workMetadata)));
          if (stored.id == work.id &&
              (UnifiedSourceRegistry.sourceForUrl(stored.sourceUrl) ?? UnifiedSourceKind.asmrOne) == source) {
            work = stored;
          }
        } on Object {
          // A legacy or partial snapshot can still show the task title.
        }
      }
      return LibraryDownload(work, task, source);
    });
    final added = task.completedAt ?? task.createdAt;
    if (added.isAfter(entry.added)) entry.added = added;
    try {
      if (entry.directory == null) {
        final dir = await queue.getWorkDirectory(task.workId, metadata: task.workMetadata);
        entry.directory = dir.path;
        entry.cover = queue.localCoverPathForMetadata(dir, task.workMetadata);
      }
      final root = entry.directory!;
      final check = checks.putIfAbsent((task.workId, root), () => fileCheck(task.workId, root));
      final path = DownloadFilePathService.localPathForRelativePath(
        rootPath: root,
        relativePath: task.fileName,
      );
      if (path.endsWith('.downloading') || !await check(path)) continue;
      entry.bytes += task.totalBytes ?? task.downloadedBytes;
      if (FileIconUtils.isAudioFile({'title': task.fileName})) entry.offline = true;
    } on FileSystemException {
      // Unmounted storage must not advertise offline audio.
    }
  }
  return groups.values.toList();
}

class LibraryEntry {
  LibraryEntry(this.work, this.key);
  final Work work;
  final String key;
  final sources = <UnifiedSourceKind>{};
  final folders = <String, int>{};
  final aliases = <Work>[];
  final downloads = <LibraryDownload>[];
  LocalWorkMark? mark;
  HistoryRecord? history;
  int get bytes => downloads.fold(0, (sum, d) => sum + d.bytes);
  LibraryDownload? get audio => downloads.where((d) => d.offline).firstOrNull;
  bool get canResume =>
      history?.lastTrack != null &&
      history!.lastPositionMs > 0 &&
      (history!.lastTrack!.workId == null || history!.lastTrack!.workId == history!.work.id);
  bool get finished =>
      mark?.status == LocalMarkStatus.listened ||
      (history != null &&
          history!.playlistTotal > 0 &&
          history!.playlistIndex + 1 == history!.playlistTotal &&
          (history!.lastTrack?.duration ?? Duration.zero) > Duration.zero &&
          history!.lastPositionMs >= history!.lastTrack!.duration!.inMilliseconds);

  bool belongs(LibraryTab tab, {String? folder, bool includeMarks = false}) => switch (tab) {
    LibraryTab.favorites => includeMarks ? mark != null : mark?.isFavorite == true,
    LibraryTab.collections => folder == null ? folders.isNotEmpty : folders.containsKey(folder),
    LibraryTab.history => history != null,
    LibraryTab.downloads => downloads.isNotEmpty,
  };

  bool matches({
    String query = '',
    LocalMarkStatus? status,
    int? rating,
    UnifiedSourceKind? source,
    bool offline = false,
    bool unfinished = false,
  }) {
    if (status != null && mark?.status != status ||
        rating != null && mark?.rating != rating ||
        source != null && !sources.contains(source) ||
        offline && audio == null ||
        unfinished && finished) {
      return false;
    }
    final term = query.trim().toLowerCase();
    return term.isEmpty ||
        aliases.any(
          (w) => [
            w.title,
            w.displayId,
            w.circleTitle,
            ...?w.vas?.map((v) => v.name),
            ...?w.tags?.map((t) => t.name),
          ].any((s) => s.toLowerCase().contains(term)),
        );
  }

  int _added(LibraryTab tab, String? folder) => switch (tab) {
    LibraryTab.favorites => (mark?.favoritedAt ?? mark?.updatedAt)?.millisecondsSinceEpoch ?? 0,
    LibraryTab.history => history?.lastPlayedTime.millisecondsSinceEpoch ?? 0,
    LibraryTab.collections => folders[folder] ?? folders.values.reduce((a, b) => a > b ? a : b),
    LibraryTab.downloads =>
      downloads.map((d) => d.added.millisecondsSinceEpoch).reduce((a, b) => a > b ? a : b),
  };

  int compare(LibraryEntry other, LibraryOrder order, LibraryTab tab, String? folder) {
    final result = switch (order) {
      LibraryOrder.added => other._added(tab, folder).compareTo(_added(tab, folder)),
      LibraryOrder.played => (other.history?.lastPlayedTime.millisecondsSinceEpoch ?? 0).compareTo(
        history?.lastPlayedTime.millisecondsSinceEpoch ?? 0,
      ),
      LibraryOrder.title => work.title.toLowerCase().compareTo(other.work.title.toLowerCase()),
      LibraryOrder.rating => (other.mark?.rating ?? other.work.rateAverage ?? 0).compareTo(
        mark?.rating ?? work.rateAverage ?? 0,
      ),
      LibraryOrder.size => other.bytes.compareTo(bytes),
    };
    return result != 0 ? result : key.compareTo(other.key);
  }
}

List<LibraryEntry> libraryEntries(
  List<LocalWorkMark> marks,
  List<LocalCollection> folders,
  List<HistoryRecord> history,
  List<LibraryDownload> downloads, {
  Map<int, UnifiedWorkBundle> bundles = const {},
}) {
  final entries = <String, LibraryEntry>{};
  final known = <(int, UnifiedSourceKind), Set<String>>{};
  LibraryEntry add(Work work, [UnifiedSourceKind? origin]) {
    if (work is LocalDownloadWork) origin = work.source;
    var key = LocalWorkMarkService.instance.identityFor(work);
    final host = Uri.tryParse(work.sourceUrl ?? '')?.host;
    final source =
        origin ??
        UnifiedSourceRegistry.sourceForUrl(work.sourceUrl) ??
        (work.id > 0 && ((work.sourceUrl ?? '').isEmpty || host == 'www.dlsite.com' || host == 'dlsite.com')
            ? UnifiedSourceKind.asmrOne
            : null);
    if (source != null && key.startsWith('source:')) {
      known.putIfAbsent((work.id, source), () => {}).add(key);
    }
    if (!key.startsWith('source:') && source != null) {
      key = 'id:${source.id}:${work.id}';
    }
    final entry = entries.putIfAbsent(key, () => LibraryEntry(work, key));
    entry.aliases.add(work);
    final bundle = bundles[work.id];
    if (bundle != null &&
        key.startsWith('source:') &&
        bundle.canonicalKey == 'id:${SourceHtmlParser.canonicalMatchKey(work.sourceId)}') {
      entry.sources.addAll(bundle.sources.map((s) => s.source));
    }
    if (source != null) {
      entry.sources.add(source);
    }
    return entry;
  }

  for (final mark in marks) {
    add(mark.work).mark = mark;
  }
  for (final folder in folders) {
    for (final (index, work) in folder.works.indexed) {
      add(work).folders[folder.id] = folder.updatedAt.millisecondsSinceEpoch - index;
    }
  }
  for (final record in history) {
    final source = UnifiedSourceKind.values.where((s) => s.id == record.lastTrack?.sourceKey).firstOrNull;
    add(record.work, source).history ??= record;
  }
  for (final download in downloads) {
    // A queue row may only carry the provider and stable work id. Never
    // infer an RJ from its number or attach ambiguous bytes across sources.
    final work = download.work;
    final verified = known[(work.id, download.source)]?.singleOrNull;
    final entry = verified != null && work.sourceId == null ? entries[verified]! : add(work, download.source);
    entry.downloads.add(download);
  }
  return entries.values.toList();
}

final localLibraryProvider = Provider.autoDispose(
  (ref) => libraryEntries(
    ref.watch(localWorkMarksProvider).marks,
    ref.watch(localCollectionsProvider).collections,
    ref.watch(libraryHistoryProvider).valueOrNull ?? [],
    ref.watch(libraryDownloadsProvider).valueOrNull ?? [],
    bundles: UnifiedSourcePreferences.libraryBundles(),
  ),
);
