import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import '../models/download_task.dart';
import '../models/work.dart';
import '../providers/audio_provider.dart';
import '../services/download_file_path_service.dart';
import '../services/download_service.dart';
import '../services/file_name_translation_service.dart';
import '../services/track_playback_progress_store.dart';
import '../services/translation_service.dart';
import '../sources/unified_source_models.dart';
import '../utils/file_tree_utils.dart';

final unifiedDownloadsProvider = Provider((ref) => DownloadService.instance);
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

typedef _Download = ({String hash, String taskHash, String url, String path});

/// One physical file may serve multiple chapters. Only the download picker
/// groups by hash; playback and progress always use the resolver's queue.
class UnifiedFiles {
  UnifiedFiles(this.resolved, this.work, this.queue, this.host) {
    final source = resolved.source.source;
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
        if (!RegExp(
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
        // Some adapter hashes are list positions or contain the page URL.
        // Keep them for playback, but identify the queued file by its own URL.
        downloads.putIfAbsent(
          hash,
          () => (
            hash: hash,
            taskHash: '${source.id}:${work.id}:${sha256.convert(utf8.encode(url))}',
            url: url,
            path: path,
          ),
        );
      }
    }

    visit(resolved.files);
  }

  final Work work;
  final ResolvedSourceTracks resolved;
  final DownloadService queue;
  final String? host;
  final downloads = <String, _Download>{};
  String? taskHash(String? hash) =>
      resolved.source.source == UnifiedSourceKind.asmrOne ? hash : downloads[hash]?.taskHash;
  bool hasSubtitle = false;
  final subtitleLanguages = <String>{};

  Future<void> choose(BuildContext context, bool Function() current) async {
    final selected = downloads.keys.toSet();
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
                      : selected.length == downloads.length
                      ? true
                      : null,
                  onChanged: (_) => update(() {
                    if (selected.length == downloads.length) {
                      selected.clear();
                    } else {
                      selected.addAll(downloads.keys);
                    }
                  }),
                ),
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      for (final item in downloads.values)
                        CheckboxListTile(
                          title: Text(item.path),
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
    bool Function() current,
  ) async {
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
        if (existing?.status == DownloadStatus.paused) {
          await queue.resumeTasks([existing!.id]);
          continue;
        }
        final path = '${resolved.source.source.label}/${item.path}';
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
        );
        if (result == EnqueueResult.unavailable) failed++;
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
  });
  final UnifiedFiles files;
  final Map<String, TrackPlaybackProgress> progress;
  final ValueChanged<int> onPlay;
  final VoidCallback onPlayAll;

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
  final _paths = <DownloadTask, Future<String?>>{};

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
            if (resolved.files.isNotEmpty)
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
        if (_failed)
          Text(_textFor('Nama belum dapat diterjemahkan.', 'Names could not be translated.')),
        if (tracks.isNotEmpty)
          FilledButton.tonalIcon(
            onPressed: widget.onPlayAll,
            icon: const Icon(Icons.play_arrow),
            label: Text('${_textFor("Putar semua", "Play All")} (${tracks.length})'),
          ),
        if (files.downloads.isEmpty && resolved.files.isNotEmpty)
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
            _paths.removeWhere((t, _) => tasks[t.hash] != t);
            Widget node(Map file) {
              final children = file['children'];
              final index = resolved.trackIndices[file];
              final original = _name(file);
              final name = _showTranslation ? _translated[original] ?? original : original;
              if (children is List || _type(file) == 'folder') {
                return ExpansionTile(
                  key: ObjectKey(file),
                  tilePadding: EdgeInsets.zero,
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
              final task = tasks[files.taskHash(hash)];
              final preview =
                  (FileTreeUtils.isImage(file) ||
                      FileTreeUtils.isText(file) ||
                      _type(file) == 'subtitle') &&
                  (files.queue.acceptsPublicUrl(_url(file), host: files.host) ||
                      task?.status == DownloadStatus.completed);
              final title = name.isEmpty
                  ? track?.title ?? _textFor('File tanpa nama', 'Unnamed file')
                  : name;
              final action = track != null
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
                            child: Text(title, style: Theme.of(context).textTheme.bodyLarge),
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
                      if (track != null) ...[
                        Wrap(
                          spacing: 12,
                          children: [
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
                      ] else if (!preview && item == null)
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
    switch (task?.status) {
      case DownloadStatus.completed:
        return FutureBuilder<String?>(
          future: _paths.putIfAbsent(
            task!,
            () => files.queue.getDownloadedFilePath(task.workId, task.hash),
          ),
          builder: (context, path) => Text(
            path.connectionState != ConnectionState.done
                ? s.loading
                : path.hasData
                ? _textFor('Tersedia offline', 'Available offline')
                : missing,
          ),
        );
      case DownloadStatus.downloading:
        final percent = (task!.totalBytes ?? 0) > 0
            ? '${(task.progress.clamp(0, 1) * 100).round()}%'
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
                onPressed: () => files.enqueue(context, [item.hash], () => mounted),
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
      final content = image
          ? InteractiveViewer(
              child: Image.memory(
                bytes.takeBytes(),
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
