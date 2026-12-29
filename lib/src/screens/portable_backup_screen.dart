import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/history_provider.dart';
import '../providers/listening_moments_provider.dart';
import '../providers/local_collections_provider.dart';
import '../providers/local_work_marks_provider.dart';
import '../services/android_document_export.dart';
import '../services/portable_backup_service.dart';

class PortableBackupScreen extends ConsumerStatefulWidget {
  const PortableBackupScreen({super.key});

  @override
  ConsumerState<PortableBackupScreen> createState() =>
      _PortableBackupScreenState();
}

class _PortableBackupScreenState extends ConsumerState<PortableBackupScreen> {
  bool _busy = false;
  String? _status;

  @override
  Widget build(BuildContext context) {
    final copy = _BackupCopy.of(context);
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(title: Text(copy.title)),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: scheme.primaryContainer.withValues(alpha: 0.36),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: scheme.primary.withValues(alpha: 0.14),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.shield_outlined, color: scheme.primary, size: 28),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        copy.safeTitle,
                        style: Theme.of(context).textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w800,
                            ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        copy.safeMessage,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                              height: 1.45,
                            ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          _ActionCard(
            icon: Icons.file_upload_outlined,
            title: copy.exportTitle,
            subtitle: copy.exportSubtitle,
            buttonLabel: copy.exportButton,
            onPressed: _busy ? null : () => _export(copy),
          ),
          const SizedBox(height: 12),
          _ActionCard(
            icon: Icons.file_download_outlined,
            title: copy.importTitle,
            subtitle: copy.importSubtitle,
            buttonLabel: copy.importButton,
            onPressed: _busy ? null : () => _import(copy),
          ),
          if (_busy) ...[
            const SizedBox(height: 18),
            const LinearProgressIndicator(),
          ],
          if (_status != null) ...[
            const SizedBox(height: 18),
            Card(
              margin: EdgeInsets.zero,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Text(_status!),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _export(_BackupCopy copy) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _status = copy.preparing;
    });
    try {
      final service = PortableBackupService.instance;
      final content = await service.exportJson();
      if (!mounted) return;
      final summary = service.inspect(content);
      final fileName = _fileName();

      if (defaultTargetPlatform == TargetPlatform.android) {
        final result = await exportAndroidDocument(
          fileName: fileName,
          mimeType: 'application/json',
          bytes: Uint8List.fromList(utf8.encode(content)),
        );
        if (!mounted) return;
        setState(() {
          _status = switch (result) {
            AndroidDocumentResult.saved => copy.exported(null, summary),
            AndroidDocumentResult.cancelled => null,
            AndroidDocumentResult.failed => copy.exportFailed,
          };
        });
        return;
      }

      String? result;
      if (Platform.isIOS) {
        result = await FilePicker.platform.saveFile(
          dialogTitle: copy.exportTitle,
          fileName: fileName,
          bytes: Uint8List.fromList(utf8.encode(content)),
        );
      } else {
        result = await FilePicker.platform.saveFile(
          dialogTitle: copy.exportTitle,
          fileName: fileName,
          type: FileType.custom,
          allowedExtensions: const ['json'],
        );
        if (result != null) {
          final path = result.toLowerCase().endsWith('.json')
              ? result
              : '$result.json';
          await File(path).writeAsString(content);
          result = path;
        }
      }

      if (!mounted) return;
      if (result == null) {
        setState(() => _status = null);
        return;
      }
      setState(() => _status = copy.exported(result, summary));
    } catch (_) {
      if (mounted) setState(() => _status = copy.exportFailed);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _import(_BackupCopy copy) async {
    setState(() {
      _busy = true;
      _status = copy.reading;
    });

    try {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['json'],
        allowMultiple: false,
        withData: true,
      );
      if (!mounted) return;
      final file = picked?.files.firstOrNull;
      if (file == null) {
        setState(() => _status = null);
        return;
      }
      final raw = file.bytes != null
          ? utf8.decode(file.bytes!)
          : file.path != null
          ? await File(file.path!).readAsString()
          : throw const FormatException('Selected backup has no readable data');
      final service = PortableBackupService.instance;
      final plan = await service.previewRestore(raw);
      if (!mounted) return;
      final preview = plan.summary;

      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          scrollable: true,
          title: Text(preview.isBlocked ? copy.restoreBlocked : copy.confirmTitle),
          content: Text(copy.confirmMessage(preview)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(copy.cancel),
            ),
            if (plan.hasChanges)
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: Text(copy.importButton),
              ),
          ],
        ),
      );
      if (!mounted) return;
      if (confirmed != true) {
        setState(() => _status = null);
        return;
      }

      final container = ProviderScope.containerOf(context, listen: false);
      final imported = await service.applyRestore(plan);
      bool updated(PortableBackupCategory category) =>
          imported[category]?.hasChanges == true;
      await Future.wait<void>([
        if (updated(PortableBackupCategory.localCollections))
          container.read(localCollectionsProvider.notifier).load(),
        if (updated(PortableBackupCategory.localWorkMarks))
          container.read(localWorkMarksProvider.notifier).load(),
        if (updated(PortableBackupCategory.listeningMoments))
          container.read(listeningMomentsProvider.notifier).load(),
        if (updated(PortableBackupCategory.history))
          container
              .read(historyProvider.notifier)
              .load(refresh: true, force: true),
      ]);
      if (!mounted) return;
      setState(() => _status = copy.imported(imported));
    } catch (_) {
      if (mounted) setState(() => _status = copy.importFailed);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _fileName() {
    final now = DateTime.now();
    String two(int value) => value.toString().padLeft(2, '0');
    return 'hiraukan-backup-${now.year}${two(now.month)}${two(now.day)}-'
        '${two(now.hour)}${two(now.minute)}${two(now.second)}.json';
  }
}

class _ActionCard extends StatelessWidget {
  const _ActionCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.buttonLabel,
    required this.onPressed,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final String buttonLabel;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      color: scheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, color: scheme.primary),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    title,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 7),
            Text(
              subtitle,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                    height: 1.4,
                  ),
            ),
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              child: FilledButton.tonalIcon(
                onPressed: onPressed,
                icon: Icon(icon),
                label: Text(buttonLabel),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BackupCopy {
  const _BackupCopy({
    required this.title,
    required this.safeTitle,
    required this.safeMessage,
    required this.exportTitle,
    required this.exportSubtitle,
    required this.exportButton,
    required this.importTitle,
    required this.importSubtitle,
    required this.importButton,
    required this.preparing,
    required this.reading,
    required this.confirmTitle,
    required this.cancel,
    required this.exported,
    required this.exportFailed,
    required this.importFailed,
    required this.isIndonesian,
  });

  final String title;
  final String safeTitle;
  final String safeMessage;
  final String exportTitle;
  final String exportSubtitle;
  final String exportButton;
  final String importTitle;
  final String importSubtitle;
  final String importButton;
  final String preparing;
  final String reading;
  final String confirmTitle;
  final String cancel;
  final String Function(String?, PortableBackupSummary) exported;
  final String exportFailed;
  final String importFailed;
  final bool isIndonesian;

  String get restoreBlocked => isIndonesian ? 'Impor dibatalkan' : 'Import cancelled';

  String confirmMessage(PortableRestoreSummary summary) {
    if (summary.isBlocked) return _blockedDetails(summary);
    final explanation = isIndonesian
        ? 'Jika ID sama, isi backup menggantikan data lokal, meskipun backup lebih lama. Dari entri duplikat, hanya entri valid terakhir yang dipakai.'
        : 'Matching IDs are replaced by the backup, even if it is older. For duplicate IDs in the backup, the last valid entry wins.';
    final markNote = isIndonesian
        ? 'Status Mark lokal tetap tersimpan jika status di backup kosong atau tidak dikenal.'
        : 'A missing or unrecognized Mark status keeps the existing local status.';
    return '$explanation $markNote\n\n${_restoreDetails(summary, preview: true)}';
  }

  String imported(PortableRestoreSummary summary) {
    if (summary.isBlocked) return '$restoreBlocked\n\n${_blockedDetails(summary)}';
    final title = isIndonesian ? 'Hasil impor' : 'Import results';
    return '$title\n\n${_restoreDetails(summary, preview: false)}';
  }

  String _blockedDetails(PortableRestoreSummary summary) {
    final explanation = isIndonesian
        ? 'Kategori tujuan di bawah tidak bisa dibaca. Tidak ada perubahan yang diterapkan. Periksa data lokal sebelum mencoba lagi.'
        : 'A destination category below could not be read. No changes were applied. Check your local data before trying again.';
    return '$explanation\n\n${_restoreDetails(summary, preview: false)}';
  }

  String _restoreDetails(
    PortableRestoreSummary summary, {
    required bool preview,
  }) {
    return summary.entries
        .map((entry) {
          final label = switch (entry.key) {
            PortableBackupCategory.history =>
              isIndonesian ? 'Riwayat' : 'History',
            PortableBackupCategory.localCollections =>
              isIndonesian ? 'Koleksi Lokal' : 'Local Collections',
            PortableBackupCategory.listeningMoments => 'Moments',
            PortableBackupCategory.localWorkMarks =>
              isIndonesian ? 'Mark, favorit, dan rating lokal' : 'Local marks, favorites and ratings',
          };
          final counts = entry.value;
          final added = isIndonesian
              ? 'ditambah'
              : (preview ? 'to add' : 'added');
          final replaced = isIndonesian
              ? 'diganti'
              : (preview ? 'to replace' : 'replaced');
          final skipped = isIndonesian
              ? 'dilewati'
              : (preview ? 'to skip' : 'skipped');
          final issue = switch (counts.issue) {
            PortableRestoreIssue.invalidSection =>
              isIndonesian
                  ? 'Bagian backup tidak valid.'
                  : 'Invalid backup section.',
            PortableRestoreIssue.unreadableLocal =>
              isIndonesian
                  ? 'Data lokal tidak bisa dibaca dan tidak disentuh.'
                  : 'Local data could not be read and was left untouched.',
            PortableRestoreIssue.restoreBlocked =>
              isIndonesian
                  ? 'Dilewati karena seluruh impor dibatalkan.'
                  : 'Skipped because the entire import was cancelled.',
            PortableRestoreIssue.changedLocal =>
              isIndonesian
                  ? 'Data lokal berubah. Buka kembali preview untuk mencoba lagi.'
                  : 'Local data changed. Preview the backup again to retry.',
            PortableRestoreIssue.writeFailed =>
              isIndonesian
                  ? 'Penyimpanan tidak dapat dikonfirmasi.'
                  : 'Could not confirm that the changes were saved.',
            null => null,
          };
          final detail =
              '$label: ${counts.added} $added, ${counts.replaced} $replaced, ${counts.skipped} $skipped.';
          return [
            detail,
            if (counts.statuses case final statuses?)
              '${isIndonesian ? "Status Mark" : "Mark statuses"}: ${statuses.added} $added, ${statuses.replaced} $replaced, ${statuses.skipped} $skipped.',
            if (issue != null) issue,
            if (preview && counts.rewound > 0)
              isIndonesian
                  ? 'Peringatan: progres lokal untuk ${counts.rewound} karya akan mundur atau hilang.'
                  : 'Warning: local progress for ${counts.rewound} works will move back or be lost.',
            if (preview && counts.changedTrack > 0)
              isIndonesian
                  ? 'Posisi lanjut dengar untuk ${counts.changedTrack} karya akan pindah ke track lain dan bisa mundur.'
                  : 'The resume point for ${counts.changedTrack} works will switch tracks and may move back.',
          ].join('\n');
        })
        .join('\n\n');
  }

  static _BackupCopy of(BuildContext context) {
    if (Localizations.localeOf(context).languageCode == 'id') {
      return _BackupCopy(
        title: 'Backup & Restore',
        safeTitle: 'Backup metadata yang aman',
        safeMessage:
            'File backup berisi riwayat, Mark, favorit dan rating lokal, Koleksi Lokal, dan Moments. Token akun, password, API key, audio, dan cache tidak diekspor.',
        exportTitle: 'Ekspor backup',
        exportSubtitle:
            'Simpan metadata library Hiraukan sebagai satu file JSON portable.',
        exportButton: 'Pilih lokasi & ekspor',
        importTitle: 'Impor backup',
        importSubtitle:
            'Data di-merge dengan library lokal. Item lain yang tidak ada di backup tetap dipertahankan.',
        importButton: 'Impor',
        preparing: 'Menyiapkan backup…',
        reading: 'Membaca backup…',
        confirmTitle: 'Impor data ini?',
        cancel: 'Batal',
        exported: (path, summary) =>
            'Backup tersimpan${path == null ? ' di lokasi yang dipilih' : ': $path'}.\n${summary.historyCount} riwayat · ${summary.collectionCount} koleksi · ${summary.momentCount} moments · ${summary.markCount} Mark/favorit/rating lokal',
        exportFailed: 'Backup tidak bisa diekspor.',
        importFailed:
            'Backup tidak bisa dibuka atau dipulihkan. Gunakan file backup Hiraukan yang valid.',
        isIndonesian: true,
      );
    }
    return _BackupCopy(
      title: 'Backup & Restore',
      safeTitle: 'Credential-safe metadata backup',
      safeMessage:
          'Backups contain history, local marks, favorites, ratings, Local Collections, and Moments. Account tokens, passwords, API keys, audio, and caches are never exported.',
      exportTitle: 'Export backup',
      exportSubtitle:
          'Save Hiraukan library metadata as one portable JSON file.',
      exportButton: 'Choose location & export',
      importTitle: 'Import backup',
      importSubtitle:
          'Imported items are merged with your local library; unrelated local data stays intact.',
      importButton: 'Import',
      preparing: 'Preparing backup…',
      reading: 'Reading backup…',
      confirmTitle: 'Import this data?',
      cancel: 'Cancel',
      exported: (path, summary) =>
          'Backup saved${path == null ? ' to the selected location' : ': $path'}.\n${summary.historyCount} history records · ${summary.collectionCount} collections · ${summary.momentCount} moments · ${summary.markCount} local marks/favorites/ratings',
      exportFailed: 'Could not export the backup.',
      importFailed:
          'Could not open or restore the backup. Choose a valid Hiraukan backup file.',
      isIndonesian: false,
    );
  }
}
