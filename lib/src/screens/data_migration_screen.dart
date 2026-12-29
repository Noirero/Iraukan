import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/history_provider.dart';
import '../providers/listening_moments_provider.dart';
import '../providers/local_collections_provider.dart';
import '../providers/local_work_marks_provider.dart';
import '../services/data_migration.dart';
import '../services/download_path_service.dart';
import '../services/download_service.dart';
import '../services/migration_metadata.dart';
import '../utils/string_utils.dart' show formatBytes;

final migrationSizeProvider = FutureProvider.autoDispose.family<int?, bool>((ref, includeDownloads) async {
  final custom = DownloadPathService.getCustomPath();
  final root = custom != null && custom.isNotEmpty
      ? Directory(custom)
      : await DownloadService.instance.getDownloadDirectory();
  return DataMigration(
    root,
    MigrationDocument(),
    (_, _, _, _) {},
  ).estimate(includeDownloads: includeDownloads);
});

class DataMigrationScreen extends ConsumerStatefulWidget {
  const DataMigrationScreen({super.key});
  @override
  ConsumerState<DataMigrationScreen> createState() => _DataMigrationScreenState();
}

class _DataMigrationScreenState extends ConsumerState<DataMigrationScreen> {
  bool _busy = false;
  bool _includeDownloads = true;
  MigrationReport? _report;
  MigrationIssue? _error;
  MigrationPhase? _phase;
  String _title = '';
  int _bytes = 0, _total = 0;
  String t(String id, String en) => Localizations.localeOf(context).languageCode == 'id' ? id : en;

  String _size(AsyncValue<int?> estimate) {
    if (estimate.isLoading) return t('Menghitung ukuran…', 'Estimating size…');
    final bytes = estimate.valueOrNull;
    if (bytes == null) return t('Ukuran belum dapat dihitung.', 'Size estimate unavailable.');
    return t('Perkiraan: ${formatBytes(bytes)}', 'Estimated size: ${formatBytes(bytes)}');
  }

  String _reason(MigrationIssue issue) => switch (issue) {
    MigrationIssue.space => t(
      'Ruang tidak cukup atau tidak dapat diperiksa. Sisakan 256 MiB setelah penyalinan.',
      'Insufficient or unknown space. Leave 256 MiB free after copying.',
    ),
    MigrationIssue.unsafe => t(
      'Jalur, tautan, atau isi berkas tidak aman.',
      'Unsafe path, link or file contents.',
    ),
    MigrationIssue.busy => t(
      'Selesaikan unduhan dan ekstraksi terlebih dahulu.',
      'Finish downloads and extraction first.',
    ),
    MigrationIssue.changed => t(
      'Identitas atau data tujuan berubah. Periksa dan ulangi.',
      'Identity or destination changed. Check and retry.',
    ),
    MigrationIssue.damaged => t(
      'Paket tidak lengkap, rusak, atau checksum berbeda.',
      'Incomplete or damaged package, or checksum mismatch.',
    ),
    MigrationIssue.metadata => t(
      'Ada catatan yang tidak dapat dipulihkan. Periksa data tujuan sebelum mengulang.',
      'Some records could not be restored. Check the destination before retrying.',
    ),
    MigrationIssue.unsupported => t(
      'Pilih berkas .hiraukan yang sudah selesai di penyimpanan internal. Periksa juga apakah isi paket cocok dengan versi ini.',
      'Choose a finished .hiraukan file on internal storage. Check that this version supports the package contents.',
    ),
    MigrationIssue.noMetadata => t(
      'Tidak ada data karya atau catatan unduhan untuk mengenali folder ini.',
      'No work details or download records identify this folder.',
    ),
    MigrationIssue.missingFiles => t(
      'Daftar berkas masih ada, tetapi berkasnya tidak ditemukan di folder karya. Periksa lokasi unduhan.',
      'Files are listed but missing from the work folder. Check the download location.',
    ),
    MigrationIssue.noCompleteFiles => t(
      'Karya ini tidak dapat disalin dengan aman. Lihat rincian di bawah.',
      'This work could not be copied safely. See details below.',
    ),
    MigrationIssue.partialConflict => t(
      'Berkas akhir dan unduhan sementara untuk berkas yang sama ditemukan. Periksa statusnya di Unduhan.',
      'A final file and its temporary download both exist. Check its status in Downloads.',
    ),
    MigrationIssue.noResources => t(
      'Tidak ada berkas karya yang dapat dibuka dari folder ini. Sampul saja tidak cukup.',
      'No usable work files found in this folder. A cover alone is not enough.',
    ),
    MigrationIssue.storage => t(
      'Gagal membaca atau menyimpan. Periksa izin dan ruang lalu ulangi.',
      'Read or write failed. Check permissions and space, then retry.',
    ),
  };

  String _omission(ExportOmission reason, String extension) {
    final kind = extension.isEmpty ? t('Tanpa format yang dikenali', 'Unrecognized format') : extension;
    return switch (reason) {
      ExportOmission.emptyFolder => t(
        'Hanya ada informasi karya. Folder kosong dilewati.',
        'Only work details remain. Skipped the empty folder.',
      ),
      ExportOmission.unfinished => t(
        '$kind: unduhan belum selesai atau ada berkas sementara. Periksa Unduhan. Sumber tetap utuh.',
        '$kind: unfinished download or temporary file. Check Downloads. The source is untouched.',
      ),
      ExportOmission.missing => t(
        '$kind: tercatat di Unduhan tetapi tidak ditemukan di folder karya.',
        '$kind: listed in Downloads but missing from the work folder.',
      ),
      ExportOmission.privateFile => t(
        '$kind: nama atau isi berkas mungkin memuat data pribadi.',
        '$kind: the file name or contents may include private data.',
      ),
      ExportOmission.format => t(
        '$kind: format ini belum bisa diperiksa dengan aman untuk migrasi.',
        '$kind: this format cannot yet be checked safely for migration.',
      ),
    };
  }

  Future<ConflictChoice> _conflict(String message, bool both) async {
    if (!mounted) return ConflictChoice.skip;
    return await showDialog<ConflictChoice>(
          context: context,
          builder: (ctx) => AlertDialog(
            scrollable: true,
            title: Text(t('Data tujuan sudah ada', 'Destination already contains data')),
            content: Text(message),
            actions: [
              if (both)
                TextButton(
                  onPressed: () => Navigator.pop(ctx, ConflictChoice.both),
                  child: Text(t('Simpan keduanya', 'Keep both')),
                ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, ConflictChoice.replace),
                child: Text(
                  t('Ganti data tujuan', 'Replace destination data'),
                  style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                ),
              ),
              FilledButton(
                autofocus: true,
                onPressed: () => Navigator.pop(ctx, ConflictChoice.skip),
                child: Text(t('Lewati', 'Skip')),
              ),
            ],
          ),
        ) ??
        ConflictChoice.skip;
  }

  void _progress(MigrationPhase phase, String title, int bytes, int total) {
    if (!mounted) throw MigrationIssue.storage;
    setState(() {
      _phase = phase;
      _title = title;
      _bytes = bytes;
      _total = total;
    });
  }

  Future<void> _run(bool export) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _phase = null;
      _title = '';
      _bytes = _total = 0;
      _error = null;
      _report = null;
    });
    final doc = MigrationDocument();
    DataMigration? migration;
    var picked = false;
    try {
      final metadataOnly = export && !_includeDownloads;
      final custom = DownloadPathService.getCustomPath();
      if (!metadataOnly && custom != null && custom.isNotEmpty && !await Directory(custom).exists()) {
        throw MigrationIssue.storage;
      }
      final queue = DownloadService.instance;
      if (!metadataOnly) {
        await queue.initialize();
        if (queue.migrationBusy) throw MigrationIssue.busy;
      }
      final root = metadataOnly && custom != null && custom.isNotEmpty
          ? Directory(custom)
          : await queue.getDownloadDirectory();
      picked = await doc.pick(export);
      if (!picked || !mounted) return;
      if (!metadataOnly && (custom != DownloadPathService.getCustomPath() || !await root.exists())) {
        throw MigrationIssue.changed;
      }
      migration = DataMigration(root, doc, _progress);
      if (export) {
        await migration.export(includeDownloads: _includeDownloads);
      } else {
        await migration.import(
          resolve: (incoming, local, both) => _conflict(
            t(
              'Masuk: $incoming\nTersimpan: $local\n\nGanti akan mengganti seluruh folder karya ini, termasuk berkas yang hanya ada di tujuan. Lewati untuk mempertahankannya.',
              'Incoming: $incoming\nSaved: $local\n\nReplace swaps the entire work folder, including files only on this device. Skip to keep it.',
            ),
            both,
          ),
          metadata: (count) => _conflict(
            t(
              '$count catatan atau pengaturan berbeda. Ganti dapat memundurkan posisi dengar, mengubah Mark, dan mengganti isi koleksi. Lewati untuk mempertahankan nilai yang ada.',
              '$count records or settings differ. Replacing may rewind playback, change marks and replace collection contents. Skip to preserve existing values.',
            ),
            false,
          ),
        );
        if (!mounted) return;
        await Future.wait([
          ref.read(localCollectionsProvider.notifier).load(),
          ref.read(localWorkMarksProvider.notifier).load(),
          ref.read(listeningMomentsProvider.notifier).load(),
          ref.read(historyProvider.notifier).load(refresh: true, force: true),
        ]);
      }
    } on PlatformException catch (e) {
      _error = e.code == 'primary' ? MigrationIssue.unsupported : MigrationIssue.storage;
    } catch (e) {
      _error = e is MigrationIssue ? e : MigrationIssue.storage;
    } finally {
      if (picked) {
        try {
          await doc.close();
        } catch (_) {
          _error ??= MigrationIssue.storage;
        }
      }
      if (mounted) {
        if (picked && !export) ref.invalidate(migrationSizeProvider);
        setState(() {
          _report = migration?.report;
          _busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final report = _report;
    final full = ref.watch(migrationSizeProvider(true));
    final metadata = ref.watch(migrationSizeProvider(false));
    final phase = switch (_phase) {
      MigrationPhase.scanning => t('Memeriksa karya', 'Checking works'),
      MigrationPhase.copying => t('Menyalin', 'Copying'),
      MigrationPhase.verifying => t('Memverifikasi isi', 'Verifying contents'),
      MigrationPhase.installing => t('Menyimpan karya', 'Installing works'),
      null => t('Menyiapkan', 'Preparing'),
    };
    return PopScope(
      canPop: !_busy,
      child: Scaffold(
        appBar: AppBar(title: Text(t('Migrasi data Hiraukan', 'Hiraukan data migration'))),
        body: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Text(
              t('Salin antarversi Hiraukan', 'Copy between Hiraukan versions'),
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 12),
            Text(
              t(
                '1. Di aplikasi asal, ekspor ke subfolder baru di penyimpanan internal, di luar folder karya.\n\n2. Di aplikasi tujuan, pilih penyimpanan internal dan impor berkas .hiraukan milik Anda. Kedua aplikasi harus mendukung migrasi. Untuk versi lama, perbarui aplikasi asal tanpa mencopotnya dahulu atau gunakan Backup & Restore untuk JSON tanpa audio.',
                '1. In the source app, export to a new folder on internal storage outside your work folders.\n\n2. In the destination app, browse internal storage and import your own .hiraukan file. Both apps must support migration. For older versions, update the source app in place or use Backup & Restore for JSON without audio.',
              ),
            ),
            const SizedBox(height: 12),
            Text(
              t(
                'Kedua pilihan membawa Favorit, Mark, rating pribadi, Koleksi, Riwayat, progres dan pengaturan terpilih. Akun, PIN dan konfigurasi VPN tidak ikut. Paket tidak dienkripsi. Simpan secara pribadi.',
                'Both options include favorites, marks, personal ratings, collections, history, progress and selected settings. Accounts, PINs and VPN settings stay behind. The package is unencrypted. Keep it private.',
              ),
            ),
            const SizedBox(height: 12),
            Text(
              t(
                'Sumber tetap utuh. Biarkan layar ini terbuka. Bila terputus, ulangi prosesnya. Abaikan berkas .partial.',
                'The source stays intact. Keep this screen open. If interrupted, try again. Ignore .partial files.',
              ),
            ),
            const SizedBox(height: 20),
            Text(t('Isi paket ekspor', 'Export contents'), style: Theme.of(context).textTheme.titleMedium),
            RadioGroup<bool>(
              groupValue: _includeDownloads,
              onChanged: (value) {
                if (!_busy && value != null) setState(() => _includeDownloads = value);
              },
              child: Column(
                children: [
                  RadioListTile<bool>(
                    contentPadding: EdgeInsets.zero,
                    value: true,
                    enabled: !_busy,
                    title: Text(t('Bawa file unduhan', 'Include downloaded files')),
                    subtitle: Text(
                      '${t('Termasuk audio, chapter, sampul, subtitle dan bonus yang sudah diunduh.', 'Includes downloaded audio, chapters, covers, subtitles and extras.')}\n${_size(full)}',
                    ),
                  ),
                  RadioListTile<bool>(
                    contentPadding: EdgeInsets.zero,
                    value: false,
                    enabled: !_busy,
                    title: Text(t('Metadata saja', 'Metadata only')),
                    subtitle: Text(
                      '${t('Tanpa file unduhan. Untuk mendengarkan secara offline, unduh lagi audio yang belum ada di tujuan.', 'No downloaded files. For offline listening, download any audio missing on the destination.')}\n${_size(metadata)}',
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _busy || full.isLoading || metadata.isLoading ? null : () => _run(true),
              icon: const Icon(Icons.folder_open),
              label: Text(t('Ekspor ke folder', 'Export to folder')),
            ),
            OutlinedButton.icon(
              onPressed: _busy ? null : () => _run(false),
              icon: const Icon(Icons.file_open),
              label: Text(t('Impor paket migrasi', 'Import migration package')),
            ),
            const SizedBox(height: 16),
            if (_busy) ...[
              Text('$phase · $_title'),
              LinearProgressIndicator(value: _total == 0 ? null : _bytes / _total, semanticsLabel: phase),
              if (_total > 0) Text('${formatBytes(_bytes)} / ${formatBytes(_total)}'),
            ],
            if (_error != null)
              Semantics(
                liveRegion: true,
                child: Text(_reason(_error!), style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
            if (report != null) ...[
              if (report.document != null) SelectableText(report.document!),
              if (report.metadataOnly)
                Text(
                  t(
                    'Metadata saja · File unduhan tidak diubah.',
                    'Metadata only · Downloaded files are unchanged.',
                  ),
                ),
              Semantics(
                liveRegion: true,
                child: Text(
                  t(
                    'Karya berhasil: ${report.copied} · Sudah ada: ${report.existing}\nKonflik: ${report.conflicts} · Dilewati: ${report.skipped} · Gagal: ${report.failures.length + (_error == null ? 0 : 1)}\nCatatan: ${report.records} · Pengaturan dan progres: ${report.settings}',
                    'Works copied: ${report.copied} · Already present: ${report.existing}\nConflicts: ${report.conflicts} · Skipped: ${report.skipped} · Failed: ${report.failures.length + (_error == null ? 0 : 1)}\nRecords: ${report.records} · Settings and progress: ${report.settings}',
                  ),
                ),
              ),
              for (final e in report.failures.entries) Text('${e.key}: ${_reason(e.value)}'),
              if (report.omissions.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(t('Tidak ikut disalin', 'Not copied'), style: Theme.of(context).textTheme.titleMedium),
                for (final e in report.omissions.entries)
                  Text('#${e.key.id} · ${e.value} × ${_omission(e.key.reason, e.key.format)}'),
              ],
              if (report.document == null && report.settings > 0)
                Text(
                  t(
                    'Buka ulang aplikasi untuk menerapkan semua pengaturan.',
                    'Restart the app to apply all settings.',
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
