import 'dart:io' show Platform;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import '../providers/settings_provider.dart';
import '../services/download_path_service.dart';
import '../services/download_service.dart';
import '../services/kikoflu_feature_coordinator.dart';
import '../utils/snackbar_util.dart';
import '../widgets/confirmation_dialog.dart';
import '../widgets/settings_section.dart';

class DownloadPathSettingsScreen extends ConsumerStatefulWidget {
  const DownloadPathSettingsScreen({super.key});

  @override
  ConsumerState<DownloadPathSettingsScreen> createState() =>
      _DownloadPathSettingsScreenState();
}

class _DownloadPathSettingsScreenState
    extends ConsumerState<DownloadPathSettingsScreen> {
  String? _currentPath;
  bool _isLoading = false;
  bool _isMigrating = false;
  bool _unavailable = false;
  MigrationResult? _result;
  int? _blockedWork;

  String _t(String id, String en) => Localizations.localeOf(context).languageCode == 'id' ? id : en;

  String get _unavailableMessage => _t(
    'Lokasi unduhan tidak tersedia. Sambungkan kembali penyimpanan atau pilih lokasi lain.',
    'Download location unavailable. Reconnect storage or choose another location.',
  );

  String _message(MigrationResult result) => switch (result) {
    MigrationResult.moved => _t('Lokasi unduhan sudah siap.', 'Download location ready.'),
    MigrationResult.switched => _t(
      'Lokasi diubah tanpa memindahkan berkas lama. Antrean disimpan.',
      'Location changed without moving old files. The queue was kept.',
    ),
    MigrationResult.retained => _t(
      'Lokasi baru aktif. Sebagian salinan lama mungkin masih tersimpan.',
      'The new location is active. Some old copies may remain.',
    ),
    MigrationResult.unavailable => _unavailableMessage,
    MigrationResult.retry => _t(
      'Penyimpanan sudah terhubung kembali. Coba lagi untuk memindahkan berkas.',
      'Storage reconnected. Try again to move the files.',
    ),
    MigrationResult.overlap => _t(
      'Pilih folder terpisah di luar lokasi lama.',
      'Choose a separate folder outside the old location.',
    ),
    MigrationResult.busy => _t(
      'Tunggu hingga proses unduhan atau impor selesai, lalu coba lagi.',
      'Wait for downloads or imports to finish, then try again.',
    ),
    MigrationResult.conflict => _t(
      'Pemindahan dibatalkan. Ada folder yang bertabrakan atau tautan yang tidak aman. Tidak ada berkas yang ditimpa.',
      'Move stopped. A folder conflicts or contains an unsafe link. No files were overwritten.',
    ),
    MigrationResult.unowned => _t(
      'Pemindahan dibatalkan. Berkas dalam folder ber-ID negatif tidak dapat dicocokkan dengan tugas ekstensi tersimpan.',
      'Move stopped. Files in a negative-ID folder could not be matched to saved extension tasks.',
    ),
    MigrationResult.failed => _t(
      'Lokasi gagal diubah. Periksa ruang kosong dan izin folder, lalu coba lagi.',
      'Could not change location. Check free space and folder permissions, then try again.',
    ),
  };

  String _getPlatformHint(BuildContext context) {
    final s = S.of(context);
    if (Platform.isAndroid) return s.platformHintAndroid;
    if (Platform.isIOS) return s.platformHintIOS;
    if (Platform.isWindows) return s.platformHintWindows;
    if (Platform.isMacOS) return s.platformHintMacOS;
    if (Platform.isLinux) return s.platformHintLinux;
    return s.platformHintDefault;
  }

  @override
  void initState() {
    super.initState();
    if (DownloadService.instance.waitingForStorage) {
      _currentPath = DownloadPathService.getCustomPath();
      _unavailable = true;
    } else {
      _loadPaths();
    }
  }

  Future<void> _loadPaths({bool refresh = false}) async {
    if (mounted) setState(() => _isLoading = true);
    try {
      final current = await DownloadPathService.readableDirectory();
      _currentPath = current.path;
      _unavailable = false;
      if (refresh) {
        await DownloadService.instance.reloadMetadataFromDisk();
        await KikoFluFeatureCoordinator.instance.refreshDownloadWatcher();
        if (mounted) ref.read(subtitleLibraryRefreshTriggerProvider.notifier).state++;
      }
    } on Object {
      _currentPath = DownloadPathService.getCustomPath();
      _unavailable = true;
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _change({bool reset = false}) async {
    if (DownloadService.instance.migrationBusy) {
      setState(() => _result = MigrationResult.busy);
      return;
    }
    final before = DownloadPathService.getCustomPath();
    setState(() {
      _isLoading = true;
      _result = null;
      _blockedWork = null;
    });
    try {
      final selected = reset ? null : await DownloadPathService.pickCustomDirectory();
      if (!mounted || (!reset && selected == null)) return;
      final confirmed = await showCommonConfirmationDialog(
        context: context,
        title: reset
            ? _t('Pulihkan lokasi bawaan?', 'Restore default location?')
            : _t('Ubah lokasi unduhan?', 'Change download location?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_unavailable
                ? _t(
                    'Berkas lama tidak akan dipindahkan. Untuk memutarnya, sambungkan kembali penyimpanan dan pilih lokasi lama. Antrean akan menggunakan lokasi baru.',
                    'Old files will not move. To play them, reconnect storage and select the old location. The queue will use the new location.',
                  )
                : _t(
                    'Unduhan akan disalin dan diperiksa sebelum berkas asal dihapus. Siapkan ruang yang cukup dan jangan tutup aplikasi.',
                    'Downloads will be copied and verified before the originals are removed. Allow enough space and keep the app open.',
                  )),
            if (selected != null) ...[
              const SizedBox(height: 12),
              SelectableText(selected, style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
            ],
          ],
        ),
        confirmLabel: _unavailable
            ? _t('Gunakan tanpa memindahkan', 'Use without moving')
            : _t('Pindahkan', 'Move files'),
        variant: reset || _unavailable ? ConfirmationDialogVariant.warning : ConfirmationDialogVariant.primary,
      );
      if (!confirmed || !mounted) return;
      if (before != DownloadPathService.getCustomPath()) {
        await _loadPaths();
        return;
      }
      setState(() => _isMigrating = true);
      final result = reset
          ? await DownloadPathService.migrateToDefaultPath(withoutMove: _unavailable)
          : await DownloadPathService.setCustomPath(selected!, withoutMove: _unavailable);
      _result = result;
      if (result == MigrationResult.unowned || result == MigrationResult.conflict) {
        _blockedWork = DownloadPathService.blockedWork;
      }
      await _loadPaths(refresh: result.success || result == MigrationResult.retry);
      if (mounted && !_unavailable && result.success) {
        SnackBarUtil.showInfo(context, _message(result));
      }
    } on Object {
      _result = MigrationResult.failed;
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _isMigrating = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final custom = DownloadPathService.hasCustomPath();
    final theme = Theme.of(context);
    final result = _result;
    return SettingsSubpageScaffold(
      title: _t('Lokasi unduhan', 'Download location'),
      body: _isMigrating
          ? Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const CircularProgressIndicator(),
                  const SizedBox(height: 24),
                  Text(_t('Menyiapkan lokasi unduhan…', 'Preparing download location…'),
                      style: theme.textTheme.titleMedium),
                  const SizedBox(height: 8),
                  Text(_t('Jangan tutup aplikasi.', 'Keep the app open.')),
                ],
              ),
            )
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                SettingsInfoCard(
                  icon: _unavailable ? Icons.folder_off_outlined : Icons.info_outline,
                  child: Text(_unavailable ? _unavailableMessage : _getPlatformHint(context)),
                ),
                const SizedBox(height: 24),
                Text(_t('Lokasi saat ini', 'Current location'), style: theme.textTheme.titleMedium),
                const SizedBox(height: 8),
                SettingsSectionCard(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: _isLoading
                        ? const Center(child: CircularProgressIndicator())
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(custom ? Icons.folder_special : Icons.folder,
                                      color: theme.colorScheme.onSurfaceVariant),
                                  const SizedBox(width: 8),
                                  Flexible(child: Text(custom ? _t('Khusus', 'Custom') : _t('Bawaan', 'Default'))),
                                ],
                              ),
                              if (_currentPath != null) ...[
                                const SizedBox(height: 12),
                                Container(
                                  padding: const EdgeInsets.all(12),
                                  decoration: BoxDecoration(
                                    color: theme.colorScheme.surfaceContainerHighest,
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: SelectableText(_currentPath!,
                                      style: const TextStyle(fontFamily: 'monospace', fontSize: 11)),
                                ),
                              ],
                            ],
                          ),
                  ),
                ),
                if (_unavailable) ...[
                  const SizedBox(height: 16),
                  Text(_t(
                    'Unduhan lama tidak dapat diputar selama lokasi ini tidak tersedia. Antrean tetap disimpan.',
                    'Old downloads cannot play while this location is unavailable. Your queue is saved.',
                  )),
                  TextButton.icon(
                    onPressed: _isLoading ? null : () {
                      _result = null;
                      _loadPaths(refresh: true);
                    },
                    icon: const Icon(Icons.refresh),
                    label: Text(_t('Coba lagi', 'Retry')),
                  ),
                ],
                if (result != null && result != MigrationResult.moved &&
                    result != MigrationResult.unavailable) ...[
                  const SizedBox(height: 12),
                  Text('${_blockedWork == null ? "" : "#$_blockedWork: "}${_message(result)}',
                      style: TextStyle(color: result.success
                      ? theme.colorScheme.onSurface : theme.colorScheme.error)),
                ],
                const SizedBox(height: 24),
                if (DownloadPathService.isPlatformSupported())
                  FilledButton.icon(
                    onPressed: _isLoading ? null : _change,
                    icon: const Icon(Icons.folder_open),
                    label: Text(_t('Pilih lokasi lain', 'Choose another location')),
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                  )
                else
                  Text(S.of(context).platformNotSupportCustomPath),
                if (custom) ...[
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: _isLoading ? null : () => _change(reset: true),
                    icon: const Icon(Icons.restore),
                    label: Text(_t('Pulihkan lokasi bawaan', 'Restore default location')),
                    style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                  ),
                ],
                const SizedBox(height: 24),
                SettingsInfoCard(
                  icon: Icons.help_outline,
                  child: Text(_t(
                    'Jika folder lama sudah dihapus, pilih lokasi lain atau pulihkan lokasi bawaan. Berkas yang hilang tidak dapat dipulihkan dengan mengubah lokasi.',
                    'If the old folder was deleted, choose another location or restore the default. Changing locations cannot recover missing files.',
                  )),
                ),
              ],
            ),
    );
  }
}
