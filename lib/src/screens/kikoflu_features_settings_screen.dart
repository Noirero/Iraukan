import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../services/ai_transcription_service.dart';
import '../services/audio_conversion_service.dart';
import '../services/floating_lyric_enhancement_service.dart';
import '../services/hi_res_audio_service.dart';
import '../services/kikoflu_feature_coordinator.dart';
import '../services/kikoflu_feature_settings.dart';
import '../services/kikoflu_notification_service.dart';

import 'ai_features_screen.dart';

enum FeatureGroup { floating, notifications, labs }

class FeatureScreen extends StatelessWidget {
  const FeatureScreen(this.group, this.title, {super.key});
  final FeatureGroup group;
  final String title;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(title)),
    body: ListView(padding: const EdgeInsets.all(16), children: [FeatureControls(group)]),
  );
}

class FeatureControls extends StatefulWidget {
  const FeatureControls(this.group, {super.key});
  final FeatureGroup group;

  @override
  State<FeatureControls> createState() => _FeatureControlsState();
}

class _FeatureControlsState extends State<FeatureControls> {
  static const _transcriptionNotificationId = 0x48495241;

  final _settings = KikoFluFeatureSettings.instance;
  final _floatingLyric = FloatingLyricEnhancementService.instance;
  bool _busy = false;
  String? _status;

  void _refresh() {
    if (mounted) setState(() {});
  }

  String _transparencyModeLabel(int mode) {
    final id = Localizations.localeOf(context).languageCode == 'id';
    return switch (mode) {
      1 => id ? 'Transparan' : 'Transparent',
      2 => id ? 'Panel kaca' : 'Padded glass',
      _ => 'Normal',
    };
  }

  Future<void> _runBatchTranscription() async {
    final path = await FilePicker.platform.getDirectoryPath();
    if (!mounted || path == null) return;

    final config = modelConfigFor(_settings.whisperModel);
    final installed = await AiTranscriptionService.instance.isModelConfigInstalled(config);
    if (!mounted) return;
    if (!installed) {
      setState(() => _status = 'Download the selected Whisper model first.');
      return;
    }

    setState(() {
      _busy = true;
      _status = 'Scanning audio files…';
    });

    try {
      final result = await AiTranscriptionService.instance.transcribeDirectory(
        Directory(path),
        config: config,
        threads: _settings.whisperThreads,
        skipExisting: true,
        onProgress: (done, total, file) {
          final fileName = File(file).uri.pathSegments.last;
          if (total > 0) {
            unawaited(
              KikoFluNotificationService.instance.showProgress(
                id: _transcriptionNotificationId,
                title: 'AI transcription',
                body: '$done/$total — $fileName',
                progress: done,
                maxProgress: total,
              ),
            );
          }
          if (!mounted) return;
          setState(() => _status = 'Transcribing $done/$total — $fileName');
        },
      );

      final summary = '${result.completed} created, ${result.skipped} skipped, ${result.failed} failed.';
      await KikoFluNotificationService.instance.showMessage(
        id: _transcriptionNotificationId,
        title: 'AI transcription complete',
        body: summary,
      );
      if (!mounted) return;
      setState(() => _status = 'Batch complete: $summary');
    } catch (error) {
      await KikoFluNotificationService.instance.showMessage(
        id: _transcriptionNotificationId,
        title: 'AI transcription failed',
        body: '$error',
      );
      if (mounted) setState(() => _status = 'Batch failed: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _testFcm() async {
    setState(() {
      _busy = true;
      _status = 'Checking Firebase configuration…';
    });
    final token = await KikoFluNotificationService.instance.getFcmToken();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _status = token == null
          ? 'FCM is not configured for this Hiraukan build.'
          : 'FCM is configured and ready.';
    });
  }

  Future<void> _probeHiRes() async {
    setState(() {
      _busy = true;
      _status = 'Checking Hi-Res output…';
    });
    final caps = await HiResAudioService.instance.capabilities();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _status = caps.supported
          ? 'Hi-Res: ${caps.deviceName ?? 'device'} — ${caps.sampleRates.join('/')} Hz, ${caps.bitDepths.join('/')} bit.'
          : 'Native Hi-Res bridge is unavailable; normal playback remains active.';
    });
  }

  @override
  Widget build(BuildContext context) {
    final id = Localizations.localeOf(context).languageCode == 'id';
    String t(String idText, String en) => id ? idText : en;
    return Column(
      children: [
        if (widget.group == FeatureGroup.floating)
          Card(
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.lyrics_outlined),
                  title: Text(t('Gaya tambahan', 'Floating lyric enhancements')),
                  subtitle: Text(
                    t(
                      'Atur tombol, bayangan, dan latar subtitle.',
                      'Adjust subtitle controls, shadows and background.',
                    ),
                  ),
                ),
                const Divider(height: 1),
                SwitchListTile(
                  secondary: const Icon(Icons.close_rounded),
                  title: Text(t('Tampilkan tombol tutup', 'Show close button')),
                  value: _floatingLyric.showCloseButton,
                  onChanged: (value) async {
                    await _floatingLyric.setShowCloseButton(value);
                    _refresh();
                  },
                ),
                SwitchListTile(
                  secondary: const Icon(Icons.blur_on_rounded),
                  title: Text(t('Bayangan teks', 'Text shadow')),
                  value: _floatingLyric.shadowEnabled,
                  onChanged: (value) async {
                    await _floatingLyric.setShadowEnabled(value);
                    _refresh();
                  },
                ),
                if (_floatingLyric.shadowEnabled)
                  ListTile(
                    title: Text(t('Keburaman bayangan', 'Shadow blur')),
                    subtitle: Slider(
                      value: _floatingLyric.shadowBlur.clamp(0.0, 24.0),
                      min: 0,
                      max: 24,
                      divisions: 24,
                      label: _floatingLyric.shadowBlur.toStringAsFixed(0),
                      onChanged: (value) async {
                        await _floatingLyric.setShadowBlur(value);
                        _refresh();
                      },
                    ),
                  ),
                ListTile(
                  title: Text(t('Gaya latar', 'Background style')),
                  subtitle: DropdownButton<int>(
                    isExpanded: true,
                    value: _floatingLyric.transparencyMode.clamp(0, 2),
                    items: List.generate(
                      3,
                      (mode) => DropdownMenuItem(value: mode, child: Text(_transparencyModeLabel(mode))),
                    ),
                    onChanged: (value) async {
                      if (value == null) return;
                      await _floatingLyric.setTransparencyMode(value);
                      _refresh();
                    },
                  ),
                ),
                ListTile(
                  title: Text(t('Ketebalan huruf', 'Font weight')),
                  subtitle: Slider(
                    value: _floatingLyric.fontWeight.clamp(0, 8).toDouble(),
                    min: 0,
                    max: 8,
                    divisions: 8,
                    label: '${(_floatingLyric.fontWeight + 1) * 100}',
                    onChanged: (value) async {
                      await _floatingLyric.setFontWeight(value.round());
                      _refresh();
                    },
                  ),
                ),
              ],
            ),
          ),
        if (widget.group == FeatureGroup.labs) ...[
          Card(
            child: Column(
              children: [
                SwitchListTile(
                  secondary: const Icon(Icons.transform_rounded),
                  title: Text(t('Konversi WAV otomatis setelah unduhan', 'Auto-convert WAV after download')),
                  subtitle: Text(
                    t(
                      'Susunan folder dan metadata tetap dipertahankan.',
                      'Preserves download folder structure and metadata.',
                    ),
                  ),
                  value: _settings.autoConvertWav,
                  onChanged: (value) async {
                    await _settings.setAutoConvertWav(value);
                    await KikoFluFeatureCoordinator.instance.refreshDownloadWatcher();
                    _refresh();
                  },
                ),
                if (_settings.autoConvertWav)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    child: DropdownButtonFormField<String>(
                      initialValue: _settings.conversionFormat,
                      decoration: InputDecoration(labelText: t('Format tujuan', 'Target format')),
                      items: WavConversionFormat.values
                          .where(
                            (format) =>
                                format != WavConversionFormat.none &&
                                AudioConversionService.instance.isSupported(format),
                          )
                          .map(
                            (format) =>
                                DropdownMenuItem(value: format.value, child: Text(format.displayName)),
                          )
                          .toList(),
                      onChanged: (value) async {
                        if (value == null) return;
                        await _settings.setConversionFormat(value);
                        _refresh();
                      },
                    ),
                  ),
              ],
            ),
          ),
          Card(
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.graphic_eq_rounded),
                  title: Text(t('Model untuk transkripsi folder', 'Folder transcription model')),
                  subtitle: Text(modelConfigFor(_settings.whisperModel).displayName),
                  enabled: !_busy,
                  onTap: () async {
                    await Navigator.of(
                      context,
                    ).push(MaterialPageRoute<void>(builder: (_) => const AiFeaturesScreen()));
                    _refresh();
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.library_music_rounded),
                  title: Text(t('Transkripsi satu folder', 'Batch transcribe folder')),
                  subtitle: Text(
                    _settings.aiTranscriptionEnabled
                        ? t(
                            'Berkas dengan subtitle .lrc dilewati.',
                            'Skip files that already have .lrc subtitles.',
                          )
                        : t(
                            'Aktifkan Whisper lokal di pengaturan model.',
                            'Enable local Whisper in model settings.',
                          ),
                  ),
                  enabled: !_busy && _settings.aiTranscriptionEnabled,
                  onTap: _runBatchTranscription,
                ),
              ],
            ),
          ),
          Card(
            child: Column(
              children: [
                SwitchListTile(
                  secondary: const Icon(Icons.high_quality_rounded),
                  title: Text(t('Keluaran Hi-Res', 'Hi-Res output')),
                  subtitle: Text(
                    t(
                      'Belum didukung di Android. Pemutaran biasa tetap digunakan.',
                      'Unavailable on Android. Normal playback remains active.',
                    ),
                  ),
                  value: false,
                  onChanged: null,
                ),
                ListTile(
                  leading: const Icon(Icons.usb_rounded),
                  title: Text(t('Periksa dukungan Hi-Res / DAC', 'Check Hi-Res / DAC capabilities')),
                  enabled: !_busy,
                  onTap: _probeHiRes,
                ),
              ],
            ),
          ),
        ],
        if (widget.group == FeatureGroup.notifications)
          Card(
            child: Column(
              children: [
                SwitchListTile(
                  secondary: const Icon(Icons.notifications_active_outlined),
                  title: Text(t('Notifikasi tugas', 'Task notifications')),
                  subtitle: Text(
                    t(
                      'Progres tugas seperti konversi dan transkripsi. Tidak mematikan notifikasi wajib unduhan HLS.',
                      'Progress for tasks such as conversion and transcription. Does not disable required HLS notifications.',
                    ),
                  ),
                  value: _settings.notificationsEnabled,
                  onChanged: (value) async {
                    await _settings.setNotificationsEnabled(value);
                    _refresh();
                  },
                ),
                SwitchListTile(
                  secondary: const Icon(Icons.cloud_outlined),
                  title: Text(t('Notifikasi push (FCM)', 'FCM push notifications')),
                  subtitle: Text(
                    t(
                      'Pesan dari server memerlukan Firebase. Saat aplikasi terbuka, aktifkan juga notifikasi tugas agar pesan muncul.',
                      'Server messages require Firebase. To see them while the app is open, also enable task notifications.',
                    ),
                  ),
                  value: _settings.fcmEnabled,
                  onChanged: (value) async {
                    await _settings.setFcmEnabled(value);
                    await KikoFluNotificationService.instance.setFcmEnabled(value);
                    if (mounted && value) await _testFcm();
                    _refresh();
                  },
                ),
              ],
            ),
          ),
        if (_status != null) Padding(padding: const EdgeInsets.all(16), child: Text(_status!)),
      ],
    );
  }
}
