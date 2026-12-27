import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import '../models/download_task.dart';
import '../models/work.dart';
import 'ero_voice_browser.dart';
import '../services/download_service.dart';
import '../services/browser_transfer.dart' show downloadTools;
import '../widgets/hls_action.dart';
import '../utils/string_utils.dart';
import '../utils/ui_tokens.dart';
import '../widgets/virtualized_sliver_collection.dart';
import '../widgets/confirmation_dialog.dart';
import '../widgets/archive_action.dart';

Future<void> showHlsSettings(BuildContext context) async {
  final hls = DownloadService.instance.hls;
  final id = Localizations.localeOf(context).languageCode == 'id';
  var wifi = hls.wifiOnly, night = hls.night;
  var limit = hls.speed;
  var mode = hls.mode;
  final save = await showModalBottomSheet<bool>(context: context, showDragHandle: true,
      isScrollControlled: true, useSafeArea: true,
      builder: (sheet) => StatefulBuilder(builder: (ctx, update) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          ListTile(title: Text(id ? 'Unduhan HLS' : 'HLS downloads'),
              subtitle: Text(id ? 'Satu karya diunduh dalam satu waktu.' : 'One active download at a time.')),
          HlsSpeedOptions(value: mode, onChanged: (v) => update(() => mode = v)),
          SwitchListTile(title: Text(id ? 'Hanya Wi-Fi' : 'Wi-Fi only'), value: wifi,
              onChanged: (v) => update(() => wifi = v)),
          SwitchListTile(title: Text(id ? 'Hanya malam · 00.00–06.00' : 'Overnight only · 00:00–06:00'),
              subtitle: Text(id ? 'Aplikasi harus tetap berjalan.' : 'Keep the app running.'),
              value: night, onChanged: (v) => update(() => night = v)),
          ListTile(title: Text(id ? 'Batas kecepatan' : 'Speed limit'),
            subtitle: Wrap(spacing: 8, children: [
              for (final kb in [0, 128, 512, 1024]) ChoiceChip(
                  label: Text(kb == 0 ? (id ? 'Tanpa batas' : 'Unlimited') : '$kb KiB/s'),
                  selected: limit == kb * 1024, onSelected: (_) => update(() => limit = kb * 1024)),
            ])),
          TextButton(onPressed: () => Navigator.pop(sheet, true), child: Text(id ? 'Simpan' : 'Save')),
        ]),
      )));
  if (save == true) await hls.settings(wifi, night, limit, mode);
}

class DownloadsScreen extends ConsumerStatefulWidget {
  const DownloadsScreen({super.key});

  @override
  ConsumerState<DownloadsScreen> createState() => _DownloadsScreenState();
}

class _DownloadsScreenState extends ConsumerState<DownloadsScreen> {
  bool _isSelectionMode = false;
  final Set<String> _selectedTaskIds = {}; // 选中的任务ID
  final Set<int> _selectedWorkIds = {}; // 选中的作品ID

  void _toggleSelectionMode() {
    setState(() {
      _isSelectionMode = !_isSelectionMode;
      if (!_isSelectionMode) {
        _selectedTaskIds.clear();
        _selectedWorkIds.clear();
      }
    });
  }

  void _toggleTaskSelection(String taskId) {
    setState(() {
      if (_selectedTaskIds.contains(taskId)) {
        _selectedTaskIds.remove(taskId);
      } else {
        _selectedTaskIds.add(taskId);
      }
    });
  }

  void _toggleWorkSelection(int workId, List<DownloadTask> workTasks) {
    setState(() {
      if (_selectedWorkIds.contains(workId)) {
        // 取消选择整个作品
        _selectedWorkIds.remove(workId);
        for (final task in workTasks) {
          _selectedTaskIds.remove(task.id);
        }
      } else {
        // 选择整个作品
        _selectedWorkIds.add(workId);
        for (final task in workTasks) {
          _selectedTaskIds.add(task.id);
        }
      }
    });
  }

  void _selectAll(List<DownloadTask> tasks) {
    setState(() {
      _selectedTaskIds.clear();
      _selectedWorkIds.clear();
      for (final task in tasks) {
        _selectedTaskIds.add(task.id);
      }
      // 找出所有完整选中的作品
      final Map<int, List<DownloadTask>> groupedTasks = {};
      for (final task in tasks) {
        groupedTasks.putIfAbsent(task.workId, () => []).add(task);
      }
      for (final entry in groupedTasks.entries) {
        _selectedWorkIds.add(entry.key);
      }
    });
  }

  void _deselectAll() {
    setState(() {
      _selectedTaskIds.clear();
      _selectedWorkIds.clear();
    });
  }

  Future<void> _pauseSelected() async {
    final taskIds = List<String>.from(_selectedTaskIds);
    if (taskIds.isEmpty) return;
    await DownloadService.instance.pauseTasks(taskIds);
  }

  Future<void> _resumeSelected() async {
    final taskIds = List<String>.from(_selectedTaskIds);
    if (taskIds.isEmpty) return;
    await DownloadService.instance.resumeTasks(taskIds);
  }

  Future<void> _export(DownloadTask task, bool id) async {
    final messenger = ScaffoldMessenger.of(context);
    bool? saved;
    try {
      final path = await DownloadService.instance.getDownloadedFilePath(task.workId, task.hash);
      saved = path == null ? false : await downloadTools.invokeMethod<bool>('exportAudio', path);
    } catch (_) {
      saved = false;
    }
    if (mounted && saved != null) {
      messenger.showSnackBar(SnackBar(content: Text(saved
          ? (id ? 'Audio diekspor.' : 'Audio exported.') : (id ? 'Ekspor gagal.' : 'Export failed.'))));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        scrolledUnderElevation: 0,
        title: _isSelectionMode
            ? Text(S.of(context).selectedCount(_selectedTaskIds.length))
            : Text(
                S.of(context).downloadTasks,
                style: UiTextStyles.pageTitle,
              ),
        leading: _isSelectionMode
            ? IconButton(
                icon: const Icon(Icons.close),
                tooltip: S.of(context).close,
                onPressed: _toggleSelectionMode,
              )
            : null,
        actions: _isSelectionMode
            ? [
                IconButton(
                  icon: const Icon(Icons.select_all),
                  onPressed: () {
                    final tasks = DownloadService.instance.tasks;
                    final currentTasks = tasks.where(
                      (t) =>
                          t.status == DownloadStatus.downloading ||
                          t.status == DownloadStatus.paused ||
                          t.status == DownloadStatus.pending ||
                          t.status == DownloadStatus.failed,
                    );
                    _selectAll(currentTasks.toList());
                  },
                  tooltip: S.of(context).selectAll,
                ),
                IconButton(
                  icon: const Icon(Icons.deselect),
                  onPressed: _deselectAll,
                  tooltip: S.of(context).deselectAll,
                ),
                IconButton(
                  icon: const Icon(Icons.pause),
                  onPressed: _selectedTaskIds.isEmpty
                      ? null
                      : () {
                          _pauseSelected();
                        },
                  tooltip: S.of(context).pause,
                ),
                IconButton(
                  icon: const Icon(Icons.play_arrow),
                  onPressed: _selectedTaskIds.isEmpty
                      ? null
                      : () {
                          _resumeSelected();
                        },
                  tooltip: S.of(context).resume,
                ),
                IconButton(
                  icon: const Icon(Icons.delete),
                  onPressed: _selectedTaskIds.isEmpty
                      ? null
                      : () => _confirmBatchDelete(),
                  tooltip: S.of(context).delete,
                ),
              ]
            : [
                IconButton(
                  icon: const Icon(Icons.checklist),
                  onPressed: _toggleSelectionMode,
                  tooltip: S.of(context).select,
                ),
              ],
      ),
      body: Column(children: [
        if (!_isSelectionMode)
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: TextButton.icon(
              onPressed: () => showHlsSettings(context),
              icon: const Icon(Icons.tune),
              label: Text(Localizations.localeOf(context).languageCode == 'id'
                  ? 'Unduhan HLS' : 'HLS downloads'),
            ),
          ),
        Expanded(child: _tasks()),
      ]),
    );
  }

  Widget _tasks() => StreamBuilder<List<DownloadTask>>(
        stream: DownloadService.instance.tasksStream,
        initialData: DownloadService.instance.tasks,
        builder: (context, snapshot) {
          final tasks = snapshot.data ?? [];

          final downloadingTasks = tasks
              .where(
                (t) =>
                    t.status == DownloadStatus.downloading ||
                    t.status == DownloadStatus.paused ||
                    t.status == DownloadStatus.pending ||
                    t.status == DownloadStatus.failed || t.canExtract || t.fromBrowser || t.isHls,
              )
              .toList();

          return _buildDownloadingList(downloadingTasks);
        },
      );

  Widget _buildDownloadingList(List<DownloadTask> tasks) {
    if (tasks.isEmpty) {
      return Center(
        child: SingleChildScrollView(child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.download_outlined, size: 64, color: Theme.of(context).colorScheme.onSurfaceVariant),
            const SizedBox(height: 16),
            Text(
              S.of(context).noDownloadTasks,
              style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
          ],
        )),
      );
    }

    // 按作品分组
    final Map<int, List<DownloadTask>> groupedTasks = {};
    for (final task in tasks) {
      groupedTasks.putIfAbsent(task.workId, () => []).add(task);
    }

    final groups = groupedTasks.entries.toList(growable: false);

    return VirtualizedSliverCollection<MapEntry<int, List<DownloadTask>>>(
      items: groups,
      itemId: (entry) => entry.key,
      pageStorageKey: const PageStorageKey('active-downloads-feed'),
      showEndIndicator: false,
      itemBuilder: (context, entry, index) {
        final workId = entry.key;
        final workTasks = entry.value;
        final firstTask = workTasks.first;

        final isWorkSelected = _selectedWorkIds.contains(workId);

        return Card(
          key: ValueKey(workId),
          margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: ExpansionTile(
            key: PageStorageKey('download-work-$workId'),
            leading: _isSelectionMode
                ? Checkbox(
                    value: isWorkSelected,
                    onChanged: (_) => _toggleWorkSelection(workId, workTasks),
                  )
                : const Icon(Icons.folder),
            title: Text(
              firstTask.fromBrowser && firstTask.workId > 0
                  ? 'RJ${firstTask.workId.toString().padLeft(8, '0')} · ${firstTask.workTitle}'
                  : firstTask.workTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              S.of(context).nFiles(workTasks.length),
              style: const TextStyle(fontSize: 12),
            ),
            trailing: _isSelectionMode ? null : const Icon(Icons.expand_more),
            children: workTasks.map((task) => _buildTaskTile(task)).toList(),
          ),
        );
      },
    );
  }

  Widget _buildTaskTile(DownloadTask task) {
    final isSelected = _selectedTaskIds.contains(task.id);
    final id = Localizations.localeOf(context).languageCode == 'id';
    final page = DownloadService.instance.browserPage(task);
    final rate = task.bytesPerSecond ?? 0;
    final remaining = (task.totalBytes ?? 0) - task.downloadedBytes;

    return ListTile(
      key: ValueKey(task.id),
      leading: _isSelectionMode
          ? Checkbox(
              value: isSelected,
              onChanged: (_) => _toggleTaskSelection(task.id),
            )
          : task.isHls ? const Icon(Icons.audio_file_outlined) : _buildStatusIcon(task.status),
      title: Text(task.resourcePath ??
          (task.fromBrowser ? task.fileName.replaceFirst(RegExp(r'^EroVoice/[a-f0-9]{16}-'), '') : task.fileName),
          maxLines: task.fromBrowser || task.resourcePath != null ? 3 : 1, overflow: TextOverflow.ellipsis),
      onTap: _isSelectionMode ? () => _toggleTaskSelection(task.id) : null,
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (task.totalBytes != null && task.totalBytes! > 0) ...[
            const SizedBox(height: 4),
            LinearProgressIndicator(
              value: task.progress,
              backgroundColor: Theme.of(context).colorScheme.surfaceContainerHighest,
            ),
            const SizedBox(height: 4),
            Text(
              '${formatBytes(task.downloadedBytes)} / ${formatBytes(task.totalBytes!)}'
              '${task.isHls ? "" : " (${(task.progress * 100).toStringAsFixed(1)}%)"}',
              style: const TextStyle(fontSize: 11),
            ),
          ],
          if (task.totalBytes == null && task.fromBrowser) Text(formatBytes(task.downloadedBytes)),
          if (task.fromBrowser && rate > 0)
            Text('${formatBytes(rate)}/s${remaining > 0 ? ' · ~${(remaining / rate).ceil()} s' : ''}'),
          if (task.fromBrowser && task.status == DownloadStatus.completed)
            Text(id ? 'Selesai' : 'Completed'),
          if (task.canExtract) ArchiveAction(DownloadService.instance, task),
          if (task.isHls) ...[
            if (task.status == DownloadStatus.failed) Text(hlsMessage(context, task.error)),
            if (task.status == DownloadStatus.pending) Text(id ? 'Dalam antrean' : 'Queued'),
            if (task.status == DownloadStatus.completed)
              TextButton(onPressed: () => _export(task, id), child: Text(id ? 'Ekspor audio' : 'Export audio'))
            else
              Text(hlsProgressText(task, id)),
            Wrap(children: [_buildTaskActions(task)]),
          ],
          if (task.error != null && !task.fromBrowser && !task.isHls) ...[
            const SizedBox(height: 4),
            Text(
              S.of(context).errorWithMessage(task.error!),
              style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.error),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ],
          if (task.fromBrowser && task.status == DownloadStatus.failed)
            Text(browserFailure(context, task)),
          if (task.status == DownloadStatus.failed && page != null)
            TextButton(
              onPressed: () => Navigator.push(context, MaterialPageRoute<void>(
                builder: (_) => EroVoiceBrowser(
                  work: Work(id: task.workId, title: task.workTitle),
                  queue: DownloadService.instance, url: page,
                ),
              )),
              child: Text(id ? 'Buka lagi host' : 'Reopen host'),
            ),
        ],
      ),
      trailing: task.canExtract || task.isHls ? null : _buildTaskActions(task),
    );
  }

  Widget _buildStatusIcon(DownloadStatus status) {
    final scheme = Theme.of(context).colorScheme;
    switch (status) {
      case DownloadStatus.pending:
        return Icon(Icons.schedule, color: scheme.onSurfaceVariant);
      case DownloadStatus.downloading:
        return const SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(strokeWidth: 2),
        );
      case DownloadStatus.paused:
        return Icon(Icons.pause_circle, color: scheme.tertiary);
      case DownloadStatus.completed:
        return Icon(Icons.check_circle, color: scheme.primary);
      case DownloadStatus.failed:
        return Icon(Icons.error, color: scheme.error);
    }
  }

  Widget _buildTaskActions(DownloadTask task) {
    switch (task.status) {
      case DownloadStatus.downloading:
        final pause = IconButton(
          icon: const Icon(Icons.pause),
          onPressed: () => DownloadService.instance.pauseTask(task.id),
          tooltip: S.of(context).pause,
        );
        if (!task.fromBrowser && !task.isHls) return pause;
        return Row(mainAxisSize: MainAxisSize.min, children: [
          pause,
          IconButton(icon: const Icon(Icons.cancel_outlined), onPressed: () => _confirmDelete(task),
              tooltip: Localizations.localeOf(context).languageCode == 'id' ? 'Batalkan unduhan' : 'Cancel download'),
        ]);
      case DownloadStatus.pending:
      case DownloadStatus.paused:
      case DownloadStatus.failed:
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!task.needsBrowser)
              IconButton(
                icon: const Icon(Icons.play_arrow),
                onPressed: () async {
                  if (task.fromBrowser && task.error == 'restart') {
                    final id = Localizations.localeOf(context).languageCode == 'id';
                    final restart = await showCommonConfirmationDialog(context: context,
                      title: id ? 'Ulang dari awal?' : 'Start over?',
                      content: Text(browserFailure(context, task)),
                      confirmLabel: id ? 'Ulang' : 'Restart');
                    if (restart == true) await DownloadService.instance.restartBrowserTask(task);
                  } else {
                    await DownloadService.instance.resumeTask(task.id);
                  }
                },
                tooltip: task.status == DownloadStatus.failed ? S.of(context).retry : S.of(context).resume,
              ),
            IconButton(
              icon: const Icon(Icons.delete),
              onPressed: () => _confirmDelete(task),
              tooltip: S.of(context).delete,
            ),
          ],
        );
      default:
        return IconButton(
          icon: const Icon(Icons.delete),
          onPressed: () => _confirmDelete(task),
          tooltip: S.of(context).delete,
        );
    }
  }

  Future<void> _confirmDelete(DownloadTask task) async {
    final confirmed = await showCommonConfirmationDialog(
      context: context,
      title: S.of(context).deletionConfirmTitle,
      content: Text(S.of(context).deleteFileConfirm(task.fileName)),
      confirmLabel: S.of(context).delete,
      variant: ConfirmationDialogVariant.danger,
    );

    if (confirmed == true) {
      if ((task.fromBrowser || task.isHls) && task.status != DownloadStatus.completed &&
          DownloadService.instance.tasks.any((t) => t.id == task.id && t.status == DownloadStatus.completed)) {
        return;
      }
      await DownloadService.instance.deleteTask(task.id);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(S.of(context).deleted)));
      }
    }
  }

  Future<void> _confirmBatchDelete() async {
    final confirmed = await showCommonConfirmationDialog(
      context: context,
      title: S.of(context).deletionConfirmTitle,
      content: Text(
        S.of(context).deleteSelectedFilesConfirm(_selectedTaskIds.length),
      ),
      confirmLabel: S.of(context).delete,
      variant: ConfirmationDialogVariant.danger,
    );

    if (confirmed == true) {
      final taskIds = List<String>.from(_selectedTaskIds);
      for (final taskId in taskIds) {
        await DownloadService.instance.deleteTask(taskId);
      }

      setState(() {
        _isSelectionMode = false;
        _selectedTaskIds.clear();
        _selectedWorkIds.clear();
      });

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(S.of(context).deletedNFiles(taskIds.length))),
        );
      }
    }
  }
}

String browserFailure(BuildContext context, DownloadTask task) {
  String t(String id, String en) => Localizations.localeOf(context).languageCode == 'id' ? id : en;
  if (task.needsBrowser) {
    if (task.error == 'expired') {
      return t('Host menolak tautan atau file tidak tersedia. Buka lagi host dan pilih file yang sama. Bagian yang tersimpan tetap ada.',
          'Link denied or file unavailable. Reopen the host and choose the same file. Saved data is kept.');
    }
    return t('Buka lagi tautan dari karya ini dan pilih file yang sama untuk melanjutkan. Bagian yang tersimpan tetap ada.',
        'Reopen this work’s link and select the same file to resume. Saved data is kept.');
  }
  return switch (task.error) {
    'restart' => t('File berubah atau host tidak mendukung lanjut yang aman. Hanya jika memilih Ulang, bagian lama akan dihapus.',
        'The file changed or the host cannot resume safely. Only Restart discards the saved part.'),
    'space' => t('Kosongkan ruang lalu tekan Lanjut.', 'Free up storage, then tap Resume.'),
    'storage' => t('Periksa akses folder unduhan lalu coba lagi.', 'Check download folder access and retry.'),
    'route' => t('Periksa jaringan unduhan lalu tekan Lanjut.', 'Check the download network, then tap Resume.'),
    'limited' => t('Host membatasi unduhan. Coba lagi nanti.', 'The host limited downloads. Try again later.'),
    'redirect' => t('Pengalihan diblokir. Buka lagi host.', 'Redirect blocked. Reopen the host.'),
    'invalid' => t('Respons bukan file yang sesuai. Buka lagi host.', 'Unexpected file response. Reopen the host.'),
    _ when task.partialValidator == 'none' && task.downloadedBytes > 0 =>
      t('Unduhan terputus. Host tidak memberi identitas file yang bisa diverifikasi. Bagian lama tetap tersimpan.',
          'Download interrupted. The host did not provide verifiable file identity. Saved data is kept.'),
    _ => t('Unduhan terputus. Tekan Lanjut untuk mencoba lagi tanpa membuang bagian yang tersimpan.',
        'Download interrupted. Tap Resume to retry without discarding saved data.'),
  };
}
