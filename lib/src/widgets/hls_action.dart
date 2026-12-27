import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../models/download_task.dart';
import '../services/download_service.dart';
import '../services/hls_transfer.dart';
import '../utils/string_utils.dart' show formatBytes;

String hlsMessage(BuildContext context, String? code) {
  final id = Localizations.localeOf(context).languageCode == 'id';
  return switch (code) {
    'space' =>
      id ? 'Ruang tidak cukup untuk audio dan file sementara.' : 'Not enough space for audio and temporary files.',
    'route' => id ? 'Periksa koneksi VPN sebelum melanjutkan.' : 'Check the VPN connection before resuming.',
    'origin' => id ? 'Sumber unduhan tidak dapat dikonfirmasi.' : 'Could not verify the download source.',
    'corrupt' =>
      id ? 'Audio rusak atau tidak lengkap. Unduh ulang.' : 'Audio is damaged or incomplete. Download again.',
    'changed' => id ? 'Daftar potongan berubah. Buka ulang karya.' : 'Segments changed. Reopen the work.',
    'expired' => id ? 'Tautan kedaluwarsa atau akses ditolak.' : 'Link expired or access denied.',
    'encryption' =>
      id ? 'Kunci tidak tersedia atau enkripsi tidak didukung.' : 'Missing key or unsupported encryption.',
    'playlist' => id ? 'Format daftar putar tidak didukung.' : 'Unsupported playlist format.',
    'storage' => id ? 'File tidak dapat disimpan.' : 'Could not save the file.',
    'background' => id ? 'Buka aplikasi untuk melanjutkan.' : 'Open the app to resume.',
    'wifi' => id ? 'Menunggu Wi-Fi.' : 'Waiting for Wi-Fi.',
    _ => id ? 'Potongan audio belum dapat diunduh.' : 'Could not download the audio segments.',
  };
}

class HlsAction extends StatefulWidget {
  const HlsAction({super.key, required this.media, required this.queue, required this.available, this.probe});
  final HlsMedia media;
  final DownloadService queue;
  final bool available;
  final Future<List<HlsPlaylist>> Function(CancelToken)? probe;

  @override
  State<HlsAction> createState() => _HlsActionState();
}

class _HlsActionState extends State<HlsAction> {
  CancelToken? _token;
  List<HlsPlaylist>? _choices;
  String? _error;
  bool _adding = false;
  bool get _id => Localizations.localeOf(context).languageCode == 'id';

  @override
  void dispose() {
    _token?.cancel();
    super.dispose();
  }

  Future<void> _check() async {
    _token?.cancel();
    final token = _token = CancelToken();
    _error = null;
    try {
      if (widget.probe == null && !await widget.queue.hls.canProbe()) {
        _error = 'wifi';
      } else if (mounted) {
        _choices = await (widget.probe ?? widget.media.probe)(token);
      }
    } catch (e) {
      _error = e is HlsFailure ? e.name : 'network';
    }
    if (mounted) setState(() {});
  }

  Future<void> _add(List<HlsPlaylist> choices) async {
    setState(() => _adding = true);
    try {
      final choice = choices.length == 1
          ? choices.single
          : await showModalBottomSheet<HlsPlaylist>(
              context: context,
              showDragHandle: true,
              builder: (ctx) => SafeArea(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    ListTile(title: Text(_id ? 'Kualitas audio' : 'Audio quality')),
                    for (final option in choices)
                      ListTile(
                        title: Text('${option.rate ~/ 1000} kbps · ≈ ${formatBytes(option.estimate(0, 0))}'),
                        onTap: () => Navigator.pop(ctx, option),
                      ),
                  ],
                ),
              ),
            );
      if (choice == null || !mounted) return;
      await widget.queue.hls.add(widget.media, choice);
    } catch (e) {
      if (mounted) _error = e is HlsFailure ? e.name : 'storage';
    } finally {
      if (mounted) setState(() => _adding = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    return StreamBuilder<List<DownloadTask>>(
      stream: widget.queue.tasksStream,
      initialData: widget.queue.tasks,
      builder: (context, snapshot) {
        final task = snapshot.data?.where((t) => t.hash == widget.media.hash).firstOrNull;
        if (task != null && task.status != DownloadStatus.completed) {
          final active = task.status == DownloadStatus.downloading || task.status == DownloadStatus.pending;
          return Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (task.status == DownloadStatus.failed) Text(hlsMessage(context, task.error)),
              if (task.status == DownloadStatus.pending) Text(_id ? 'Dalam antrean' : 'Queued'),
              Text('${task.hls!['done']}/${task.hls!['count']} · ${(task.progress * 100).floor()}%'),
              TextButton(
                onPressed: () => active ? widget.queue.pauseTask(task.id) : widget.queue.resumeTask(task.id),
                child: Text(
                  active
                      ? s.pause
                      : task.status == DownloadStatus.failed
                      ? s.retry
                      : s.resume,
                ),
              ),
              TextButton(onPressed: () => widget.queue.deleteTask(task.id), child: Text(s.cancel)),
            ],
          );
        }
        if (widget.available && task != null) return Text(_id ? 'Tersedia offline' : 'Available offline');
        if (_token == null) _check();
        if (_error != null) {
          return Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(hlsMessage(context, _error)),
              TextButton(
                onPressed: () => setState(() {
                  _choices = null;
                  _token = null;
                }),
                child: Text(s.retry),
              ),
            ],
          );
        }
        final options = _choices;
        if (options == null) return Text(_id ? 'Memeriksa unduhan audio…' : 'Checking audio download…');
        final label = task != null
            ? (_id ? 'Unduh ulang audio rusak' : 'Redownload damaged audio')
            : (_id ? 'Unduh audio lengkap' : 'Download full audio');
        return FilledButton.tonalIcon(
          icon: const Icon(Icons.download_outlined),
          label: Text(options.length == 1 ? '$label · ≈ ${formatBytes(options.single.estimate(0, 0))}' : label),
          onPressed: _adding ? null : () => _add(options),
        );
      },
    );
  }
}
