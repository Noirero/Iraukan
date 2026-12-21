import 'package:flutter/material.dart';

import '../models/download_task.dart';
import '../services/download_service.dart';
import '../utils/string_utils.dart' show formatBytes;

String _t(BuildContext context, String id, String en) =>
    Localizations.localeOf(context).languageCode == 'id' ? id : en;

String archiveNotice(BuildContext context) => _t(
  context,
  'ZIP/RAR diekstrak otomatis. Perlu ruang tambahan hingga 4 GiB, sisa minimum 256 MiB. Arsip tetap disimpan.',
  'ZIP/RAR audio is extracted automatically. Allow up to 4 GiB extra, leaving 256 MiB free. The archive is kept.',
);

class ArchiveAction extends StatelessWidget {
  const ArchiveAction(this.queue, this.task, {super.key});
  final DownloadService queue;
  final DownloadTask task;

  Future<void> _confirm(BuildContext context, {bool remove = false}) async {
    String t(String id, String en) => _t(context, id, en);
    final size = formatBytes(task.totalBytes ?? 0);
    final accept = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(remove ? t('Hapus arsip asli?', 'Delete original archive?') : t('Ekstrak audio?', 'Extract audio?')),
        content: Text([
          task.workTitle,
          task.fileName.split('/').last,
          size,
          remove
              ? t('Hanya arsip di Unduhan dihapus. Audio dan file pilihan di luar aplikasi tetap ada.',
                  'Only the archive in Downloads will be deleted. Audio and files picked outside the app are kept.')
              : archiveNotice(ctx),
        ].join('\n')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(remove ? t('Simpan', 'Keep') : t('Nanti', 'Later')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(remove ? t('Hapus', 'Delete') : t('Ekstrak', 'Extract')),
          ),
        ],
      ),
    );
    if (accept != true || !queue.tasks.contains(task)) return;
    if (!remove) {
      queue.queueExtraction(task);
    } else if (queue.archiveProgress(task)?.value.state == 'done') {
      try {
        await queue.deleteTask(task.id);
      } catch (_) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(t('Arsip gagal dihapus.', 'Could not delete the archive.'))),
          );
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    String t(String id, String en) => _t(context, id, en);
    final retry = OutlinedButton.icon(
      onPressed: () => _confirm(context),
      icon: const Icon(Icons.unarchive_outlined),
      label: Text(t('Ekstrak audio', 'Extract audio')),
    );
    final job = queue.archiveProgress(task);
    if (job == null) return retry;
    return ValueListenableBuilder(
      valueListenable: job,
      builder: (_, progress, _) {
        final state = progress.state;
        if (state == 'queued') return Text(t('Menunggu ekstraksi…', 'Waiting to extract…'));
        if (state == 'running') {
          return Column(mainAxisSize: MainAxisSize.min, children: [
            const LinearProgressIndicator(),
            Text('${t("Mengekstrak audio", "Extracting audio")} · ${formatBytes(progress.value)}'),
            TextButton(onPressed: queue.cancelExtraction, child: Text(t('Batalkan ekstraksi', 'Cancel extraction'))),
          ]);
        }
        if (state == 'done') {
          return Column(mainAxisSize: MainAxisSize.min, children: [
            Text(t('Audio tersedia offline · ${progress.value} track baru. Duplikat dilewati.',
                'Audio available offline · ${progress.value} new tracks. Duplicates skipped.')),
            TextButton(onPressed: () => _confirm(context, remove: true),
                child: Text(t('Hapus arsip asli', 'Delete original archive'))),
          ]);
        }
        final message = switch (state) {
          'cancelled' => t('Ekstraksi dibatalkan.', 'Extraction cancelled.'),
          'password' => t('Arsip berpassword belum didukung.', 'Password-protected archives are not supported yet.'),
          'volume' => t('Arsip multi-volume belum didukung.', 'Multi-volume archives are not supported.'),
          'checksum' => t('RAR5 tanpa CRC belum didukung.', 'RAR5 without CRC is not supported.'),
          'limit' || 'space' => t('Batas arsip atau ruang aman terlampaui.', 'Archive or safe storage limit exceeded.'),
          'empty' => t('Tidak ada audio yang didukung.', 'No supported audio found.'),
          _ => t('Arsip rusak, tidak aman, atau audio tidak valid.', 'Corrupt or unsafe archive, or invalid audio.'),
        };
        return Column(mainAxisSize: MainAxisSize.min, children: [
          Text('$message ${t("Arsip tetap disimpan.", "The archive is kept.")}'),
          retry,
        ]);
      },
    );
  }
}
