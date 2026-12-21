import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/download_task.dart';
import '../services/download_service.dart';
import '../utils/string_utils.dart' show formatBytes;

Future<void> offerExtraction(BuildContext context, DownloadService queue, DownloadTask task) async {
  final id = Localizations.localeOf(context).languageCode == 'id';
  String t(String a, String b) => id ? a : b;
  final size = formatBytes(task.totalBytes ?? 0);
  int? free;
  try {
    free = await queue.availableBytes();
  } catch (_) {}
  if (!context.mounted) return;
  final accepted = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      scrollable: true,
      title: Text(t('Ekstrak audio?', 'Extract audio?')),
      content: Text(
        [
          task.workTitle,
          task.fileName.split('/').last,
          size,
          if (free != null) '${t("Ruang kosong", "Free space")}: ${formatBytes(free)}',
          t(
            'Audio perlu ruang tambahan. Batas 4 GiB, sisa minimum 256 MiB. Arsip tetap disimpan.',
            'Audio needs extra space. Limit 4 GiB, leaving 256 MiB free. The archive will be kept.',
          ),
        ].join('\n'),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: Text(t('Nanti', 'Later'))),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(t('Ekstrak', 'Extract'))),
      ],
    ),
  );
  if (accepted != true || !context.mounted) return;
  final progress = ValueNotifier<int>(0);
  final navigator = Navigator.of(context, rootNavigator: true);
  final dialog = DialogRoute<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => PopScope(
      canPop: false,
      child: AlertDialog(
        scrollable: true,
        title: Text(t('Mengekstrak audio…', 'Extracting audio…')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const LinearProgressIndicator(),
            ValueListenableBuilder(
              valueListenable: progress,
              builder: (_, bytes, _) => Text(formatBytes(bytes)),
            ),
          ],
        ),
        actions: [TextButton(onPressed: queue.cancelExtraction, child: Text(t('Batal', 'Cancel')))],
      ),
    ),
  );
  navigator.push(dialog);
  int? added;
  String? failure;
  try {
    added = await queue.extractAudio(task, (n) => progress.value = n);
  } catch (e) {
    failure = switch (e is PlatformException ? e.code : '') {
      'cancelled' => t('Ekstraksi dibatalkan.', 'Extraction cancelled.'),
      'password' => t(
        'Arsip berpassword belum didukung.',
        'Password-protected archives are not supported yet.',
      ),
      'busy' => t('Ekstraksi lain sedang berjalan.', 'Another extraction is in progress.'),
      'limit' ||
      'space' => t('Batas arsip atau ruang aman terlampaui.', 'Archive or safe storage limit exceeded.'),
      'empty' => t('Tidak ada audio yang didukung.', 'No supported audio found.'),
      _ => t(
        'Arsip rusak, tidak aman, atau audio tidak valid.',
        'Corrupt or unsafe archive, or invalid audio.',
      ),
    };
  } finally {
    if (dialog.isActive) navigator.removeRoute(dialog);
    progress.dispose();
  }
  if (!context.mounted) return;
  if (failure != null) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(failure)));
    return;
  }
  final remove = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      scrollable: true,
      title: Text(t('Audio tersedia offline', 'Audio available offline')),
      content: Text(
        t(
          '$added track baru. Duplikat dilewati. Hapus arsip di Downloads untuk menghemat $size? File yang dipilih di luar aplikasi tetap ada.',
          '$added new tracks. Duplicates skipped. Delete the archive in Downloads to save $size? Files picked outside the app are kept.',
        ),
      ),
      actions: [
        FilledButton(onPressed: () => Navigator.pop(ctx), child: Text(t('Simpan', 'Keep'))),
        TextButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(t('Hapus arsip', 'Delete archive')),
        ),
      ],
    ),
  );
  if (remove == true && queue.tasks.any((item) => identical(item, task))) {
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
