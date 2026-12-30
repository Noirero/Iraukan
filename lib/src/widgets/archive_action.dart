import 'package:flutter/material.dart';

import '../models/download_task.dart';
import '../services/download_service.dart';
import '../utils/string_utils.dart' show formatBytes;

String _t(BuildContext context, String id, String en) =>
    Localizations.localeOf(context).languageCode == 'id' ? id : en;

String archiveNotice(BuildContext context) => _t(
  context,
  'ZIP/RAR diekstrak otomatis. Perlu ruang tambahan hingga 4 GiB, sisa minimum 256 MiB. Arsip tetap disimpan. Ikon sistem dan desktop.ini dilewati.',
  'ZIP/RAR resources are extracted automatically. Allow up to 4 GiB extra, leaving 256 MiB free. The archive is kept. System icons and desktop.ini are skipped.',
);

String resourceFailure(BuildContext context, String state) {
  String t(String id, String en) => _t(context, id, en);
  return switch (state) {
    'cancelled' => t('Dibatalkan.', 'Cancelled.'),
    'locked' => t('Header arsip terenkripsi. Buka dengan kata sandi lalu pilih folder hasil ekstraksi.',
        'Archive headers are encrypted. Unlock the archive and choose the extracted folder.'),
    'password' => t('Arsip berpassword belum didukung.', 'Password-protected archives are not supported yet.'),
    'volume' => t('Arsip multi-volume belum didukung.', 'Multi-volume archives are not supported.'),
    'encoding' => t('Nama file di arsip tidak dapat dibaca. Pilih folder hasil ekstraksi.',
        'Cannot decode a file name in the archive. Choose the extracted folder.'),
    'rar4solid' => t('RAR4 solid belum didukung. Pilih folder hasil ekstraksi.',
        'Solid RAR4 is not supported. Choose the extracted folder.'),
    'dictionary' => t('Ukuran kamus kompresi RAR5 tidak didukung (maksimum 64 MiB). Pilih folder hasil ekstraksi.',
        'Unsupported RAR5 dictionary size (64 MiB maximum). Choose the extracted folder.'),
    'checksum' => t('RAR5 tanpa CRC belum didukung. Pilih folder hasil ekstraksi.',
        'RAR5 without CRC is not supported. Choose the extracted folder.'),
    'crc' => t('Pemeriksaan integritas arsip gagal (CRC atau checksum).', 'Archive integrity check failed (CRC or checksum).'),
    'compression' => t('Varian kompresi ini belum didukung. Pilih folder hasil ekstraksi.',
        'Unsupported compression variant. Choose the extracted folder.'),
    'truncated' => t('Data arsip tidak lengkap.', 'The archive is incomplete.'),
    'unsafe' => t('Nama file, jalur, atau tautan tidak aman.', 'Unsafe file name, path or link.'),
    'audio' => t('Ada track yang tidak dapat dibaca sebagai audio.', 'A track could not be decoded as audio.'),
    'limit' => t('Jumlah, ukuran, atau kedalaman file melebihi batas.', 'File count, size or nesting limit exceeded.'),
    'space' => t('Ruang kurang. Sisakan 256 MiB setelah ekstraksi.', 'Not enough space. Leave 256 MiB free after extraction.'),
    'storage' => t('Periksa akses dan ruang folder unduhan.', 'Check download folder access and space.'),
    'folder' => t('Folder tidak dapat dibaca. Pilih lagi.', 'Cannot read the folder. Choose it again.'),
    'empty' => t('Tidak ada audio yang didukung.', 'No supported audio found.'),
    'busy' => t('Tunggu proses sebelumnya selesai.', 'Wait for the previous operation to finish.'),
    'decoder' => t('Pembaca arsip tidak tersedia. Pilih folder hasil ekstraksi.',
        'Archive reader unavailable. Choose the extracted folder.'),
    'decode' => t('Pembaca berhenti saat membuka isi arsip. Pilih folder hasil ekstraksi.',
        'The archive reader stopped while decoding an entry. Choose the extracted folder.'),
    _ => t('Ekstraksi gagal. Penyebabnya belum diketahui. Pilih folder hasil ekstraksi.',
        'Extraction failed for an unknown reason. Choose the extracted folder.'),
  };
}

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
        final message = resourceFailure(context, state);
        return Column(mainAxisSize: MainAxisSize.min, children: [
          Text('$message ${t("Arsip tetap disimpan.", "The archive is kept.")}'),
          retry,
        ]);
      },
    );
  }
}
