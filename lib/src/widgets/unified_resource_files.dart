import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import '../models/audio_track.dart';
import '../models/download_task.dart';
import '../models/work.dart';
import '../providers/audio_provider.dart';
import '../screens/ero_voice_browser.dart';
import '../services/download_file_path_service.dart';
import '../services/download_chapters.dart';
import '../services/download_service.dart';
import 'archive_action.dart';
import 'hls_action.dart';
import '../services/ero_voice_file.dart';
import '../services/file_name_translation_service.dart';
import '../services/track_playback_progress_store.dart';
import '../services/translation_service.dart';
import '../sources/ero_voice_source_adapter.dart';
import '../sources/unified_source_models.dart';
import '../utils/file_tree_utils.dart';
import '../utils/file_icon_utils.dart';
import '../utils/local_file_url.dart';
import '../utils/string_utils.dart' show formatBytes;

final unifiedDownloadsProvider = Provider((ref) => DownloadService.instance);

// Metadata-only records retain their position but have no playback URL.
// Re-enable them only for the matching, verified download on this device.
AudioTrack? playableSavedTrack(WidgetRef ref, AudioTrack track) {
  if (track.url.isNotEmpty) return track;
  final id = track.workId;
  if (id == null || track.hash == null) return null;
  final source = UnifiedSourceKind.values.where((kind) => kind.id == track.sourceKey).firstOrNull ??
      UnifiedSourceKind.asmrOne;
  final path = ref.watch(unifiedOfflineProvider((id, source))).valueOrNull?[track.hash];
  if (path == null || !FileIconUtils.isAudioFile({'title': path})) return null;
  return track.copyWith(url: LocalFileUrl.fromPath(path), playbackHeaders: const {});
}

// Share the same on-disk check between detail and History. Queue progress
// from other works must not trigger another scan of every completed file.
final unifiedOfflineProvider = StreamProvider.autoDispose
    .family<Map<String, String>, (int, UnifiedSourceKind)>((ref, key) {
      final (workId, source) = key;
      final queue = ref.watch(unifiedDownloadsProvider);
      return Stream<List<DownloadTask>>.multi((stream) {
            final sub = queue.tasksStream.listen(stream.add);
            stream.onCancel = sub.cancel;
            stream.add(queue.tasks);
          })
          .map(
            (tasks) => tasks
                .where(
                  (t) =>
                      t.workId == workId &&
                      t.status == DownloadStatus.completed &&
                      t.hash?.trim().isNotEmpty == true &&
                      (source == UnifiedSourceKind.asmrOne
                          ? !DownloadService.isExtensionTask(t)
                          : t.hash!.startsWith('${source.id}:')),
                )
                .toList(),
          )
          .distinct(listEquals)
          .asyncMap((tasks) async {
            final paths = <String, String>{};
            for (final task in tasks) {
              try {
                final path = await queue.getDownloadedFilePath(workId, task.hash);
                if (path != null) paths[task.hash!] = path;
              } on FileSystemException {
                // Storage may be unmounted.
              }
            }
            return paths;
          });
    });
final unifiedNameTranslatorProvider = Provider<FileNameTranslator>(
  (ref) => TranslationService().translate,
);

String _text(BuildContext context, String id, String en) =>
    Localizations.localeOf(context).languageCode == 'id' ? id : en;

String resourceHeading(BuildContext context, bool downloadOnly) => downloadOnly
    ? _text(context, 'Resource Files · Khusus unduhan', 'Resource Files · Download only')
    : 'Resource Files';

String unifiedTime(Duration duration) {
  final hours = duration.inHours;
  final minutes = duration.inMinutes.remainder(60).toString().padLeft(2, '0');
  final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
  return hours > 0 ? '$hours:$minutes:$seconds' : '$minutes:$seconds';
}

String _name(Map file) => (file['title'] ?? file['name'] ?? '').toString().trim();
String _type(Map file) => file['type']?.toString().toLowerCase() ?? '';
String _url(Map file) =>
    (file['mediaDownloadUrl'] ?? file['mediaStreamUrl'] ?? file['url'] ?? '').toString().trim();

typedef _Download = ({String hash, String taskHash, String url, String path, String label});

/// One physical file may serve multiple chapters. Only the download picker
/// groups by hash; playback and progress always use the resolver's queue.
class UnifiedFiles {
  UnifiedFiles(this.resolved, this.work, this.queue, this.host, {this.offline = const {}}) {
    final source = resolved.source.source;
    final ero = source == UnifiedSourceKind.eroVoice;
    // Previous versions hashed the whole URL, including expiry fields.
    // Index matching tasks once, without renaming existing files.
    final savedKeys = <String, String>{};
    if (ero) {
      for (final file in resolved.files.whereType<Map>()) {
        if (file['type'] == 'downloadPage' && file['pageUrl'] is String) {
          final url = file['pageUrl'] as String;
          pageCounts[url] = (pageCounts[url] ?? 0) + 1;
        }
      }
      for (final task in queue.tasks) {
        if (task.workId != work.id || task.fromBrowser ||
            task.hash?.startsWith('ero_voice:') != true) {
          continue;
        }
        final saved = Uri.tryParse(task.downloadUrl);
        if (saved == null || !saved.hasAuthority) continue;
        final key = EroVoiceFile.key(saved);
        if (task.hash == '${source.id}:${work.id}:$key' || !savedKeys.containsKey(key)) {
          savedKeys[key] = task.hash!;
        }
      }
    }
    // HentaiASMR can expose a display label different from the physical file.
    final downloadTree = source == UnifiedSourceKind.hentaiAsmr
        ? [
            for (final file in resolved.files)
              if (file is Map && file['downloadFileName'] != null)
                {...file, 'title': file['downloadFileName']}
              else
                file,
          ]
        : resolved.files;
    final paths = DownloadFilePathService.localRelativePathsByHash(
      DownloadFilePathService.annotateFileTreeWithLocalPaths(downloadTree),
    );
    void visit(List<dynamic> files) {
      for (final file in files.whereType<Map>()) {
        final children = file['children'];
        if (children is List) {
          visit(children);
          continue;
        }
        final url = _url(file);
        if (_type(file) == 'subtitle' && queue.acceptsPublicUrl(url, host: host)) {
          hasSubtitle = true;
          final language = file['language']?.toString().trim();
          if (language != null && language.isNotEmpty) subtitleLanguages.add(language);
        }
        final hash = file['hash']?.toString().trim();
        if (!source.canDownload ||
            source == UnifiedSourceKind.asmrOne ||
            hash == null ||
            hash.isEmpty ||
            _name(file).isEmpty ||
            !paths.containsKey(hash) ||
            !queue.acceptsPublicUrl(url, host: host)) {
          continue;
        }
        // The existing queue downloads a single URL. It cannot package a
        // playlist or persist a provider's private request headers.
        final headers = file['headers'];
        if (headers != null && (headers is! Map || headers.isNotEmpty)) continue;
        final uri = Uri.parse(url);
        if (ero) {
          if (uri.pathSegments.isEmpty) continue;
          final ext = EroVoiceFile.extension(uri.pathSegments.last);
          if (!EroVoiceFile.audio.contains(ext) && !EroVoiceFile.archives.contains(ext)) continue;
        } else if (!RegExp(
          r'\.(mp3|m4a|aac|ogg|opus|wav|flac|wma|m4b|jpg|jpeg|png|webp|txt|srt|vtt|lrc)$',
          caseSensitive: false,
        ).hasMatch(uri.path)) {
          continue;
        }
        final index = resolved.trackIndices[file];
        final segmented = index != null && resolved.tracks[index].isSegmented;
        final path = segmented
            ? DownloadFilePathService.safePathSegment(uri.pathSegments.last)
            : paths[hash]!;
        final key = ero ? EroVoiceFile.key(uri) : sha256.convert(utf8.encode(url)).toString();
        final taskHash = '${source.id}:${work.id}:$key';
        downloads.putIfAbsent(
          hash,
          () => (
            hash: hash,
            taskHash: savedKeys[key] ?? taskHash,
            url: url,
            path: ero
                ? DownloadFilePathService.safePathSegment(
                    '${key.substring(0, 16)}-${uri.pathSegments.last.replaceAll('%', '_')}',
                  )
                : path,
            label: ero ? _name(file) : path,
          ),
        );
      }
    }

    visit(resolved.files);
    for (final media in HlsMedia.from(work, resolved)) {
      hls[media.audio.hash!] = media;
    }
  }

  final Work work;
  final ResolvedSourceTracks resolved;
  final DownloadService queue;
  final String? host;
  final Map<String, String> offline;
  final downloads = <String, _Download>{};
  final hls = <String, HlsMedia>{};
  final pageCounts = <String, int>{};
  bool get hasPages => pageCounts.isNotEmpty;
  String? taskHash(String? hash) =>
      resolved.source.source == UnifiedSourceKind.asmrOne || offline.containsKey(hash)
          ? hash : hls[hash]?.hash ?? downloads[hash]?.taskHash;
  bool hasSubtitle = false;
  final subtitleLanguages = <String>{};

  // Rebuild from completed tasks even when the provider's track cache is gone.
  ResolvedSourceTracks localAudio() {
    final rows = [...resolved.files];
    final source = resolved.source;
    if (source.source.canPlay && source.source != UnifiedSourceKind.asmrOne) {
      final local = <AudioTrack>[];
      for (final task in queue.tasks) {
        final path = offline[task.hash];
        if (path == null || task.workId != work.id || task.chapters?['source'] != source.source.id ||
            task.chapters?['work'] != source.localId) {
          continue;
        }
        final parts = localChapters(task, path, detailUrl: source.detailUrl);
        if (parts.isEmpty) continue;
        local.addAll(parts);
        if (!task.isHls) break;
      }
      if (local.isNotEmpty) {
        final files = [
          for (final part in local)
            {'type': 'audio', 'title': part.title, 'hash': part.hash, 'localOnly': true},
        ];
        return ResolvedSourceTracks(
          source: source, files: files, tracks: local, usedFallback: false,
          trackIndices: Map<Map, int>.identity()..addEntries(files.indexed.map((e) => MapEntry(e.$2, e.$1))),
        );
      }
      return resolved;
    }
    final native = source.source == UnifiedSourceKind.asmrOne;
    final keys = {for (final item in downloads.values) item.hash: item.taskHash};
    final listed = keys.values.toSet();
    final folders = <String, List<dynamic>>{};
    final leaves = rows.whereType<Map>().toList();
    for (final task in queue.tasks) {
      final key = task.hash;
      if (task.workId != work.id ||
          key == null ||
          !offline.containsKey(key) ||
          listed.contains(key)) {
        continue;
      }
      final resource = task.resourcePath;
      final parts = source.source == UnifiedSourceKind.eroVoice && key.startsWith('ero_voice:import:') &&
          resource != null && EroVoiceFile.resource(resource) ? resource.split('/') : null;
      final name = parts != null ? parts.last : task.fromBrowser || key.startsWith('ero_voice:import:')
          ? task.fileName.split('/').last.replaceFirst(RegExp(r'^[0-9a-f]{16}-'), '')
          : native
          ? task.fileName
          : Uri.tryParse(task.downloadUrl)?.pathSegments.lastOrNull ?? task.fileName.split('/').last;
      if (native && !FileTreeUtils.isAudio({'title': name})) continue;
      var parent = rows;
      if (parts != null) {
        var prefix = '';
        for (final segment in parts.take(parts.length - 1)) {
          prefix = '$prefix/$segment';
          parent = folders.putIfAbsent(prefix, () {
            final children = <dynamic>[];
            parent.add({'title': segment, 'type': 'folder', 'children': children, 'localOnly': true});
            return children;
          });
        }
      }
      final ext = EroVoiceFile.extension(name);
      final leaf = {
        'title': name,
        'hash': key,
        'type': native || EroVoiceFile.audio.contains(ext) ? 'audio'
            : EroVoiceFile.images.contains(ext) ? 'image' : EroVoiceFile.texts.contains(ext) ? 'text' : 'archive',
        'localOnly': true,
      };
      parent.add(leaf);
      leaves.add(leaf);
      keys[key] = key;
    }
    final tracks = <AudioTrack>[];
    final indices = Map<Map, int>.identity();
    for (final file in leaves) {
      final key = keys[file['hash']];
      final path = offline[key];
      if (key == null ||
          path == null ||
          _type(file) != 'audio' ||
          (!native && !EroVoiceFile.audio.contains(EroVoiceFile.extension(path)))) {
        continue;
      }
      indices[file] = tracks.length;
      tracks.add(
        AudioTrack(
          id: key,
          hash: key,
          title: _name(file),
          url: LocalFileUrl.fromPath(path),
          workId: work.id,
          sourceKey: source.source.id,
          sourceWorkId: source.localId,
          sourceTrackId: key,
          sourcePath: source.detailUrl,
        ),
      );
    }
    return ResolvedSourceTracks(
      source: source,
      files: rows,
      tracks: tracks,
      trackIndices: indices,
      usedFallback: false,
    );
  }

  bool get canChoose => _choices.isNotEmpty;
  List<_Download> get _choices {
    final unavailable = offline.keys.toSet();
    final occupied = <String, String?>{};
    for (final task in queue.tasks) {
      if (task.workId != work.id) continue;
      occupied[task.fileName] = task.hash;
      if (task.status == DownloadStatus.paused ||
          task.status == DownloadStatus.downloading ||
          task.status == DownloadStatus.pending) {
        if (task.hash != null) unavailable.add(task.hash!);
      }
    }
    return downloads.values.where((item) {
      final path = '${resolved.source.source.label}/${item.path}';
      return !unavailable.contains(item.taskHash) &&
          (!occupied.containsKey(path) || occupied[path] == item.taskHash);
    }).toList();
  }

  Future<void> choose(BuildContext context, bool Function() current) async {
    final choices = _choices;
    if (choices.isEmpty) return;
    final selected = choices.map((item) => item.hash).toSet();
    final s = S.of(context);
    final confirm = _text(context, 'Unduh', 'Download');
    final accepted = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheet) => StatefulBuilder(
        builder: (context, update) => SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .75),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CheckboxListTile(
                  title: Text(s.selectAll),
                  tristate: true,
                  value: selected.isEmpty
                      ? false
                      : selected.length == choices.length
                      ? true
                      : null,
                  onChanged: (_) => update(() {
                    if (selected.length == choices.length) {
                      selected.clear();
                    } else {
                      selected.addAll(choices.map((item) => item.hash));
                    }
                  }),
                ),
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      for (final item in choices)
                        CheckboxListTile(
                          title: Text(item.label),
                          value: selected.contains(item.hash),
                          onChanged: (checked) => update(() {
                            if (checked == true) {
                              selected.add(item.hash);
                            } else {
                              selected.remove(item.hash);
                            }
                          }),
                        ),
                    ],
                  ),
                ),
                Wrap(
                  spacing: 12,
                  children: [
                    TextButton(onPressed: () => Navigator.pop(sheet), child: Text(s.cancel)),
                    FilledButton(
                      onPressed: selected.isEmpty ? null : () => Navigator.pop(sheet, true),
                      child: Text('$confirm (${selected.length})'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (!context.mounted || !current() || accepted != true) return;
    await enqueue(context, selected, current);
  }

  Future<void> enqueue(
    BuildContext context,
    Iterable<String> hashes,
    bool Function() current, {
    bool resume = false,
  }) async {
    var failed = 0;
    for (final hash in hashes) {
      if (!current()) return;
      final item = downloads[hash]!;
      if (!queue.acceptsPublicUrl(item.url, host: host)) {
        failed++;
        continue;
      }
      try {
        final tasks = queue.tasks;
        final existing = tasks
            .where((t) => t.workId == work.id && t.hash == item.taskHash)
            .firstOrNull;
        final ero = resolved.source.source == UnifiedSourceKind.eroVoice;
        if (existing?.status == DownloadStatus.paused) {
          if (!resume) continue;
          if (!ero) {
            await queue.resumeTasks([existing!.id]);
            continue;
          }
        }
        if (existing?.status == DownloadStatus.pending ||
            existing?.status == DownloadStatus.downloading) {
          continue;
        }
        final path = ero && existing != null
            ? existing.fileName
            : '${resolved.source.source.label}/${item.path}';
        if (tasks.any(
          (t) => t.workId == work.id && t.hash != item.taskHash && t.fileName == path,
        )) {
          failed++;
          continue;
        }
        final result = await queue.addTask(
          workId: work.id,
          workTitle: work.title,
          fileName: path,
          downloadUrl: item.url,
          hash: item.taskHash,
          chapters: downloadChapters(resolved.tracks, item.hash),
        );
        if (result == EnqueueResult.unavailable) failed++;
        if (resume && result == EnqueueResult.paused && existing != null && current()) {
          await queue.resumeTasks([existing.id]);
        }
      } catch (_) {
        failed++;
      }
    }
    if (context.mounted && current() && failed > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _text(
              context,
              '$failed file gagal masuk antrean. Coba lagi.',
              'Could not queue $failed files. Try again.',
            ),
          ),
        ),
      );
    }
  }
}

class UnifiedResourceFiles extends ConsumerStatefulWidget {
  const UnifiedResourceFiles({
    super.key,
    required this.files,
    required this.progress,
    required this.onPlay,
    required this.onPlayAll,
    this.retryDownload,
  });
  final UnifiedFiles files;
  final Map<String, TrackPlaybackProgress> progress;
  final ValueChanged<int> onPlay;
  final VoidCallback onPlayAll;
  final void Function(String, bool)? retryDownload;

  @override
  ConsumerState<UnifiedResourceFiles> createState() => _UnifiedResourceFilesState();
}

class _UnifiedResourceFilesState extends ConsumerState<UnifiedResourceFiles> {
  Map<String, String> _translated = const {};
  bool _showTranslation = false;
  bool _translating = false;
  bool _failed = false;
  UnifiedFiles get files => widget.files;
  String _textFor(String id, String en) => _text(context, id, en);

  Future<void> _translate() async {
    if (_translated.isNotEmpty) {
      setState(() => _showTranslation = !_showTranslation);
      return;
    }
    setState(() {
      _translating = true;
      _failed = false;
    });
    try {
      final translate = ref.read(unifiedNameTranslatorProvider);
      var failed = false;
      final result = await FileNameTranslationService(
        translate: (text, {sourceLang}) async {
          if (!mounted) throw StateError('Closed');
          final translated = await translate(text, sourceLang: sourceLang);
          if (translated.split('\n').length != text.split('\n').length) failed = true;
          return translated;
        },
      ).translateFileTree(fileTree: files.resolved.files, onChunkError: (_, __) => failed = true);
      if (!mounted) return;
      if (failed ||
          result.names.any((n) => result.translations[n]?.trim().isNotEmpty != true) ||
          !result.names.any((n) => result.translations[n] != n)) {
        _failed = true;
      } else {
        _translated = result.translations;
        _showTranslation = true;
      }
    } catch (_) {
      _failed = true;
    } finally {
      if (mounted) setState(() => _translating = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final resolved = files.resolved;
    final tracks = resolved.tracks;
    final only = resolved.source.source.isDownloadOnly;
    final s = S.of(context);
    final active = ref.watch(currentTrackProvider).valueOrNull;
    final store = TrackPlaybackProgressStore.instance;
    final playingIndex = active == null
        ? -1
        : tracks.indexWhere((track) => store.identityFor(track) == store.identityFor(active));
    final seconds = playingIndex < 0
        ? null
        : ref.watch(positionProvider.select((value) => value.valueOrNull?.inSeconds));
    final duration = playingIndex < 0 ? null : ref.watch(durationProvider).valueOrNull;
    final translate = _showTranslation
        ? _textFor('Tampilkan nama asli', 'Show original names')
        : _textFor('Terjemahkan nama folder dan file', 'Translate folder and file names');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(resourceHeading(context, only), style: Theme.of(context).textTheme.titleMedium),
            if (resolved.files.whereType<Map>().any((f) => f['type'] != 'downloadPage'))
              Tooltip(
                message: translate,
                child: TextButton.icon(
                  onPressed: _translating ? null : _translate,
                  icon: const Icon(Icons.translate),
                  label: Text(
                    _showTranslation
                        ? _textFor('Asli', 'Original')
                        : _failed
                        ? s.retry
                        : 'Trans',
                  ),
                ),
              ),
          ],
        ),
        if (_translating) const LinearProgressIndicator(),
        if (only && files.hasPages)
          Text(_textFor(
            'Waspadai tombol unduh palsu.',
            'Watch for fake download buttons.',
          )),
        if (_failed)
          Text(_textFor('Nama belum dapat diterjemahkan.', 'Names could not be translated.')),
        if (!only && tracks.isNotEmpty)
          FilledButton.tonalIcon(
            onPressed: widget.onPlayAll,
            icon: const Icon(Icons.play_arrow),
            label: Text('${_textFor("Putar semua", "Play All")} (${tracks.length})'),
          ),
        if (Platform.isAndroid)
          for (final media in files.hls.values)
            HlsAction(key: ValueKey((media.hash, media.revision)), media: media,
                queue: files.queue, available: files.offline.containsKey(media.hash)),
        if (!only && files.downloads.isEmpty && (!Platform.isAndroid || files.hls.isEmpty) && resolved.files.isNotEmpty &&
            resolved.files.any((file) => file is! Map || file['localOnly'] != true))
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              _textFor(
                'Unduhan di aplikasi tidak tersedia untuk file ini.',
                'In-app downloads are unavailable for these files.',
              ),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        StreamBuilder<List<DownloadTask>>(
          stream: files.queue.tasksStream,
          initialData: files.queue.tasks,
          builder: (context, snapshot) {
            final tasks = {
              for (final t in snapshot.data ?? <DownloadTask>[])
                if (t.workId == files.work.id && t.hash != null) t.hash!: t,
            };
            Widget node(Map file) {
              final children = file['children'];
              final index = resolved.trackIndices[file];
              final original = _name(file);
              if (only && file['type'] == 'downloadPage') {
                final origin = files;
                final url = file['pageUrl']?.toString() ?? '';
                if (!EroVoiceSourceAdapter.downloadPage(url)) return const SizedBox.shrink();
                final shared = (files.pageCounts[url] ?? 0) > 1;
                final theme = Theme.of(context);
                final subtitle = '${_textFor("Halaman iklan", "Ad page")} · ${Uri.parse(url).host}';
                final sharedLabel = _textFor('Tautan yang sama', 'Shared link');
                void openHost() => Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => EroVoiceBrowser(work: origin.work, queue: origin.queue, url: url),
                ));
                return Card.outlined(
                  clipBehavior: Clip.antiAlias,
                  child: Semantics(
                    button: true,
                    excludeSemantics: true,
                    onTap: openHost,
                    label: [original, subtitle, if (shared) sharedLabel].join(', '),
                    child: InkWell(
                      onTap: openHost,
                      child: Padding(padding: const EdgeInsets.all(16), child: Row(children: [
                        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(original, style: theme.textTheme.titleLarge),
                          Text(subtitle, style: theme.textTheme.bodySmall),
                          if (shared) Text(sharedLabel,
                              style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.primary)),
                        ])),
                        const SizedBox(width: 8),
                        Icon(Icons.arrow_outward, color: theme.colorScheme.primary),
                      ])),
                    ),
                  ),
                );
              }
              final name = _showTranslation ? _translated[original] ?? original : original;
              if (children is List || _type(file) == 'folder') {
                return ExpansionTile(
                  key: ObjectKey(file),
                  tilePadding: EdgeInsets.zero,
                  childrenPadding: file['localOnly'] == true ? const EdgeInsetsDirectional.only(start: 4) : null,
                  leading: const Icon(Icons.folder_outlined),
                  title: Text(
                    name.isEmpty ? _textFor('Folder tanpa nama', 'Unnamed folder') : name,
                  ),
                  children: [
                    if (children is List && children.whereType<Map>().isNotEmpty)
                      ...children.whereType<Map>().map(node)
                    else
                      Text(_textFor('Folder kosong', 'Empty folder')),
                  ],
                );
              }
              final track = index == null ? null : tracks[index];
              final chapter = track != null && track.isSegmented &&
                  (track.segmentStart > Duration.zero ||
                      (tracks.length > 1 && tracks[1].hash == track.hash && tracks[1].segmentStart > Duration.zero));
              final playing = index == playingIndex;
              final saved = track == null ? null : widget.progress[store.identityFor(track)];
              final elapsed = playing && seconds != null
                  ? Duration(seconds: seconds)
                  : saved?.position;
              final total =
                  track?.segmentDuration ?? (playing ? duration : null) ?? saved?.duration;
              final fraction = elapsed == null || total == null || total.inMilliseconds <= 0
                  ? 0.0
                  : (elapsed.inMilliseconds / total.inMilliseconds).clamp(0.0, 1.0);
              final hash = file['hash']?.toString().trim();
              final item = files.downloads[hash];
              final task = tasks[file['localOnly'] == true ? hash : files.taskHash(hash)];
              final preview =
                  (FileTreeUtils.isImage(file) ||
                      FileTreeUtils.isText(file) ||
                      _type(file) == 'subtitle') &&
                  (files.queue.acceptsPublicUrl(_url(file), host: files.host) ||
                      task?.status == DownloadStatus.completed);
              final title = name.isEmpty
                  ? track?.title ?? _textFor('File tanpa nama', 'Unnamed file')
                  : name;
              final action = only && track != null
                  ? '${_textFor("Putar file lokal", "Play local file")} $title'
                  : track != null
                  ? '${_textFor("Putar", "Play")} $title'
                  : '${s.view} $title';
              return Card(
                elevation: 0,
                color: playing ? Theme.of(context).colorScheme.primaryContainer : null,
                child: Padding(
                  padding: const EdgeInsets.all(10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: chapter
                                ? InkWell(
                                    onTap: () => widget.onPlay(index!),
                                    excludeFromSemantics: true,
                                    child: Text(title, style: Theme.of(context).textTheme.bodyLarge),
                                  )
                                : Text(title, style: Theme.of(context).textTheme.bodyLarge),
                          ),
                          if (track != null || preview)
                            IconButton(
                              tooltip: action,
                              onPressed: index != null
                                  ? () => widget.onPlay(index)
                                  : () => _preview(file, task),
                              icon: Icon(
                                track != null ? Icons.play_arrow : Icons.visibility_outlined,
                              ),
                            ),
                        ],
                      ),
                      if (only) ...[
                        Text(
                          [
                            EroVoiceFile.extension(original).toUpperCase(),
                            if (file['sizeLabel'] != null)
                              file['sizeLabel'].toString()
                            else if (file['size'] is int)
                              formatBytes(file['size'] as int)
                            else if ((task?.totalBytes ?? 0) > 0)
                              formatBytes(task!.totalBytes!),
                          ].join(' · '),
                        ),
                        if (task != null && task.canExtract)
                          ArchiveAction(files.queue, task)
                        else if (RegExp(r'\.(zip|rar)$', caseSensitive: false).hasMatch(original))
                          Text(archiveNotice(context))
                        else if (_type(file) == 'archive')
                          Text(
                            _textFor(
                              'Arsip perlu diekstrak sebelum diputar.',
                              'Extract the archive before playing its contents.',
                            ),
                          ),
                      ],
                      if (track != null) ...[
                        Wrap(
                          spacing: 12,
                          children: [
                            if (chapter) Text('${_textFor("Mulai", "Starts")} ${unifiedTime(track.segmentStart)}'),
                            if (total != null && total > Duration.zero) Text(unifiedTime(total)),
                            if (playing)
                              Text(_textFor('Sedang diputar', 'Playing'))
                            else if (saved?.completed == true)
                              Text(_textFor('Selesai', 'Finished'))
                            else if (fraction > 0)
                              Text(
                                '${_textFor("Terakhir", "Last played")} ${(fraction * 100).round()}%',
                              )
                            else if (elapsed != null && elapsed > Duration.zero)
                              Text(unifiedTime(elapsed))
                            else
                              Text(_textFor('Belum diputar', 'Not played')),
                          ],
                        ),
                        if (fraction > 0)
                          Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: LinearProgressIndicator(value: fraction),
                          ),
                      ] else if (!preview && item == null && file['localOnly'] != true)
                        Text(
                          _textFor(
                            'File belum dapat dibuka. Periksa halaman sumber.',
                            'Cannot open this file. Check the source page.',
                          ),
                        ),
                      if (item != null || task != null)
                        _status(item, task)
                      else if (files.downloads.isNotEmpty)
                        Text(_textFor('Unduhan tidak tersedia', 'Download unavailable')),
                    ],
                  ),
                ),
              );
            }

            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: resolved.files.whereType<Map>().map(node).toList(),
            );
          },
        ),
      ],
    );
  }

  Widget _status(_Download? item, DownloadTask? task) {
    final s = S.of(context);
    final missing = _textFor('Belum diunduh', 'Not downloaded');
    final only = files.resolved.source.source == UnifiedSourceKind.eroVoice;
    if (task?.status == DownloadStatus.completed && files.offline.containsKey(task?.hash)) {
      return Text(_textFor('Tersedia offline', 'Available offline'));
    }
    if (only && (task == null || task.status == DownloadStatus.completed)) {
      return Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(missing),
          if (item != null)
            IconButton(
              tooltip: '${_textFor("Unduh", "Download")} ${item.label}',
              icon: const Icon(Icons.download_outlined),
              onPressed: () => files.enqueue(context, [item.hash], () => mounted),
            ),
        ],
      );
    }
    switch (task?.status) {
      case DownloadStatus.completed:
        return Text(missing);
      case DownloadStatus.downloading:
        final percent = (task!.totalBytes ?? 0) > 0
            ? '${task.isHls ? task.hlsPercent : (task.progress.clamp(0, 1) * 100).round()}%'
            : '${task.downloadedBytes} B';
        return Text('${s.downloadStatusDownloading} · $percent');
      case DownloadStatus.pending:
        return Text(s.downloadStatusPending);
      case DownloadStatus.paused:
      case DownloadStatus.failed:
        final failed = task!.status == DownloadStatus.failed;
        return Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(failed ? s.downloadStatusFailed : s.downloadStatusPaused),
            if (item != null)
              TextButton.icon(
                onPressed: only && widget.retryDownload != null
                    ? () => widget.retryDownload!(item.hash, !failed)
                    : () => files.enqueue(context, [item.hash], () => mounted, resume: !failed),
                icon: const Icon(Icons.refresh),
                label: Text(
                  failed
                      ? _textFor('Coba unduh lagi', 'Retry download')
                      : _textFor('Lanjutkan unduhan', 'Resume download'),
                ),
              ),
          ],
        );
      case null:
        return Text(missing);
    }
  }

  Future<void> _preview(Map file, DownloadTask? task) async {
    final image = FileTreeUtils.isImage(file);
    final client = Dio(
      BaseOptions(
        followRedirects: false,
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 20),
      ),
    );
    try {
      final path = task?.status == DownloadStatus.completed
          ? await files.queue.getDownloadedFilePath(task!.workId, task.hash)
          : null;
      final Stream<List<int>> stream;
      if (path != null) {
        stream = File(path).openRead();
      } else {
        final url = _url(file);
        if (!files.queue.acceptsPublicUrl(url, host: files.host)) throw const FormatException();
        final response = await client.get<ResponseBody>(
          url,
          options: Options(responseType: ResponseType.stream),
        );
        stream = response.data!.stream;
      }
      final bytes = BytesBuilder();
      await for (final block in stream) {
        if (!mounted) return;
        if (bytes.length + block.length > (image ? 16 : 2) * 1024 * 1024) {
          throw const FormatException();
        }
        bytes.add(block);
      }
      if (!mounted || bytes.isEmpty) throw const FormatException();
      final picture = image ? MemoryImage(bytes.takeBytes()) : null;
      final content = image
          ? InteractiveViewer(
              child: Image(
                image: file['localOnly'] == true
                    ? ResizeImage(picture!, width: 1600, height: 1600, policy: ResizeImagePolicy.fit)
                    : picture!,
                fit: BoxFit.contain,
                errorBuilder: (_, __, ___) => const Icon(Icons.broken_image_outlined),
              ),
            )
          : SingleChildScrollView(child: SelectableText(utf8.decode(bytes.takeBytes())));
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(_name(file)),
          content: SizedBox(width: 480, child: content),
          actions: [CloseButton(onPressed: () => Navigator.pop(context))],
        ),
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(_textFor('Pratinjau gagal. Coba lagi.', 'Preview failed. Try again.')),
          ),
        );
      }
    } finally {
      client.close(force: true);
    }
  }
}
