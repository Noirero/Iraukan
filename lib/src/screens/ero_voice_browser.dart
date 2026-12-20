import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/work.dart';
import '../services/download_service.dart';
import '../services/ero_voice_file.dart';
import '../services/vpn_controller.dart';
import '../sources/ero_voice_source_adapter.dart';
import '../utils/string_utils.dart' show formatBytes;

String _text(BuildContext context, String id, String en) =>
    Localizations.localeOf(context).languageCode == 'id' ? id : en;

class EroVoicePicker extends StatefulWidget {
  const EroVoicePicker({super.key, required this.work, required this.queue});
  final Work work;
  final DownloadService queue;

  @override
  State<EroVoicePicker> createState() => _EroVoicePickerState();
}

class _EroVoicePickerState extends State<EroVoicePicker> {
  bool _busy = false;

  Future<void> _pick() async {
    setState(() => _busy = true);
    final work = widget.work;
    var result = EnqueueResult.unavailable;
    try {
      final file = (await FilePicker.platform.pickFiles())?.files.singleOrNull;
      if (file == null || !mounted || widget.work.id != work.id) return;
      if (file.path != null) {
        result = await widget.queue.importEroVoice(
          workId: work.id,
          workTitle: work.title,
          name: file.name,
          source: File(file.path!),
          size: file.size,
        );
      }
    } catch (_) {
      // Picker errors can contain private paths.
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted || widget.work.id != work.id) return;
    final message = switch (result) {
      EnqueueResult.added => _text(
        context,
        'File ditambahkan ke Downloads.',
        'File added to Downloads.',
      ),
      EnqueueResult.available => _text(
        context,
        'File sudah ada di Downloads.',
        'File already in Downloads.',
      ),
      _ => _text(
        context,
        'Tidak bisa menyalin file. Periksa format, ukuran, dan ruang kosong.',
        'Could not copy the file. Check its format, size and available space.',
      ),
    };
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
    onPressed: _busy ? null : _pick,
    icon: const Icon(Icons.folder_open_outlined),
    label: Text(
      _busy
          ? _text(context, 'Memeriksa file…', 'Checking file…')
          : _text(context, 'Pilih file hasil unduhan', 'Choose downloaded file'),
    ),
  );
}

class EroVoiceBrowser extends StatefulWidget {
  const EroVoiceBrowser({super.key, required this.work, required this.queue, required this.url});
  final Work work;
  final DownloadService queue;
  final String url;

  @override
  State<EroVoiceBrowser> createState() => _EroVoiceBrowserState();
}

class _EroVoiceBrowserState extends State<EroVoiceBrowser> {
  MethodChannel? _channel;
  bool _confirming = false, _clearing = false;
  late String _host = Uri.parse(widget.url).host;
  late bool _unavailable =
      defaultTargetPlatform != TargetPlatform.android ||
      !EroVoiceSourceAdapter.downloadPage(widget.url);
  String _t(String id, String en) => _text(context, id, en);
  String get _fallback => _t(
    'Jika perlu cookie atau tautan kedaluwarsa, gunakan browser lain lalu Pilih file hasil unduhan.',
    'If cookies are needed or the link expires, use another browser, then Choose downloaded file.',
  );

  void _message(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<bool> _send(String action, [String? url]) async {
    try {
      return await _channel?.invokeMethod<bool>(action, url) == true;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<void> _created(int id) async {
    if (!mounted) return;
    _channel = MethodChannel('hiraukan/download-page/$id')..setMethodCallHandler(_event);
    if (!await _send('open', widget.url) && mounted) setState(() => _unavailable = true);
  }

  Future<void> _event(MethodCall event) async {
    if (!mounted || _clearing || _unavailable) return;
    switch (event.method) {
      case 'host':
        if (event.arguments is String) setState(() => _host = event.arguments as String);
      case 'blocked':
        _message(_t('Popup atau tautan tidak aman diblokir.', 'Popup or unsafe link blocked.'));
      case 'failed':
        _message(_t('Halaman gagal dimuat.', 'Could not load this page.'));
      case 'unavailable':
        setState(() => _unavailable = true);
      case 'download':
        if (_confirming ||
            ModalRoute.of(context)?.isCurrent != true ||
            WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
          return;
        }
        _confirming = true;
        try {
          final args = event.arguments as List;
          await _confirm(args[0] as String, args[1] as String, args[2] as int);
        } catch (_) {
          if (mounted) _message(_fallback);
        } finally {
          _confirming = false;
        }
    }
  }

  Future<void> _confirm(String url, String name, int bytes) async {
    final uri = Uri.tryParse(url);
    if (uri == null ||
        !EroVoiceFile.fileHost(uri) ||
        !widget.queue.acceptsPublicUrl(url) ||
        !EroVoiceFile.supportedName(name)) {
      _message('${_t("Unduhan ini tidak didukung.", "Unsupported download.")} $_fallback');
      return;
    }
    final work = widget.work;
    final size = bytes > 0 ? formatBytes(bytes) : _t('Ukuran tidak diketahui', 'Unknown size');
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(_t('Unduh ke Hiraukan?', 'Download to Hiraukan?')),
        content: Text(
          [
            uri.host,
            name,
            size,
            if (work.id > 0) work.displayId,
            work.title,
            _t(
              'Tanpa cookie browser. Setelah aplikasi ditutup, buka lagi tautan untuk mencoba ulang.',
              'No browser cookies. Reopen the link to retry after the app closes.',
            ),
          ].join('\n'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(_t('Batal', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(_t('Unduh', 'Download')),
          ),
        ],
      ),
    );
    if (!mounted || accepted != true || _unavailable) return;
    final result = await widget.queue.addBrowserDownload(
      workId: work.id,
      workTitle: work.title,
      name: name,
      url: url,
      size: bytes > 0 ? bytes : null,
    );
    if (!mounted) return;
    if (result == EnqueueResult.unavailable) {
      _message(_fallback);
    } else {
      _message(_t('Lihat status di Downloads.', 'Check progress in Downloads.'));
    }
  }

  Future<void> _external() async {
    try {
      // Reopen the original public link, never an inferred or signed redirect.
      if (EroVoiceSourceAdapter.downloadPage(widget.url) &&
          await launchUrl(Uri.parse(widget.url), mode: LaunchMode.externalApplication)) {
        return;
      }
    } catch (_) {}
    if (mounted) _message(_t('Browser lain tidak tersedia.', 'No other browser available.'));
  }

  Future<void> _clear() async {
    setState(() => _clearing = true);
    final cleared = await _send('clear');
    if (!mounted) return;
    if (cleared) {
      _message(_t('Sesi browser dihapus.', 'Browser session cleared.'));
      Navigator.pop(context);
    } else {
      setState(() {
        _clearing = false;
        _unavailable = true;
      });
      _message(_t('Penghapusan sesi gagal.', 'Could not clear the session.'));
    }
  }

  Future<void> _back() async {
    if (!await _send('back') && mounted) Navigator.pop(context);
  }

  @override
  void dispose() {
    _channel?.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final vpn = VpnController.instance;
    return PopScope<void>(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && !_clearing) _back();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: BackButton(onPressed: _clearing ? null : _back),
          title: Tooltip(
            message: _host,
            child: SingleChildScrollView(
              key: ValueKey(_host),
              scrollDirection: Axis.horizontal,
              reverse: true,
              child: Text(
                _host,
                textDirection: TextDirection.ltr,
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
          ),
          actions: [
            if (!_unavailable)
              IconButton(
                tooltip: _t('Muat ulang', 'Reload'),
                onPressed: _clearing ? null : () => _send('reload'),
                icon: const Icon(Icons.refresh),
              ),
            if (!_unavailable)
              PopupMenuButton<String>(
                enabled: !_clearing,
                onSelected: (_) => _clear(),
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: 'clear',
                    child: Text(_t('Hapus sesi browser', 'Clear browser session')),
                  ),
                ],
              ),
            IconButton(
              tooltip: _t('Tutup', 'Close'),
              onPressed: _clearing ? null : () => Navigator.pop(context),
              icon: const Icon(Icons.close),
            ),
          ],
        ),
        body: SafeArea(
          child: LayoutBuilder(
            builder: (context, bounds) => Column(
              children: [
                ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: bounds.maxHeight * .4),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Column(
                      children: [
                        ListenableBuilder(
                          listenable: vpn,
                          builder: (_, _) {
                            final status = switch (vpn.phase) {
                              VpnPhase.off => _t('mati', 'off'),
                              VpnPhase.connecting => _t('menghubungkan', 'connecting'),
                              VpnPhase.connected => _t('tersambung', 'connected'),
                              VpnPhase.failed => _t('terputus', 'disconnected'),
                            };
                            return Text(
                              'VPN Hiraukan: $status. ${vpn.wanted ? _t("Trafik bisa keluar langsung jika izin dicabut. Jika halaman gagal, coba matikan VPN Hiraukan sendiri.", "Traffic may go direct if permission is revoked. If the page fails, try turning off Hiraukan VPN yourself.") : _t("Waspadai tombol unduh palsu.", "Watch for fake download buttons.")}',
                            );
                          },
                        ),
                        Wrap(
                          alignment: WrapAlignment.center,
                          children: [
                            TextButton.icon(
                              icon: const Icon(Icons.open_in_new),
                              label: Text(_t('Buka di browser lain', 'Open in another browser')),
                              onPressed: _external,
                            ),
                            EroVoicePicker(work: widget.work, queue: widget.queue),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                if (_clearing) const LinearProgressIndicator(),
                Expanded(
                  child: _unavailable
                      ? Center(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.all(16),
                            child: Text(
                              '${_t("Browser dengan profil terpisah tidak tersedia di perangkat ini.", "A separate browser profile is unavailable on this device.")} $_fallback',
                            ),
                          ),
                        )
                      : AndroidView(
                          viewType: 'hiraukan/download-page',
                          onPlatformViewCreated: _created,
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
