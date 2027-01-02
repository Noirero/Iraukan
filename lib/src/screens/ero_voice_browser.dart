import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/work.dart';
import '../models/download_task.dart';
import '../services/browser_transfer.dart';
import '../services/download_service.dart';
import '../services/ero_voice_file.dart';
import '../services/user_scripts.dart';
import '../services/vpn_controller.dart';
import '../sources/ero_voice_source_adapter.dart';
import '../utils/string_utils.dart' show formatBytes;
import '../widgets/archive_action.dart';
import 'downloads_screen.dart';
import 'user_scripts_screen.dart';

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
  int? _folderBytes;

  Future<void> _folder() async {
    final work = widget.work;
    setState(() {
      _busy = true;
      _folderBytes = -1;
    });
    String? message;
    try {
      final added = await widget.queue.importEroVoiceFolder(
        workId: work.id, workTitle: work.title,
        progress: (n) {
          if (mounted) setState(() => _folderBytes = n);
        },
      );
      if (mounted && added != null) {
        message = _text(context, '$added track baru. Lihat Resource Files. Duplikat dan ikon sistem dilewati.',
            '$added new tracks. See Resource Files. Duplicates and system icons skipped.');
      }
    } catch (error) {
      if (mounted) message = resourceFailure(context, error is PlatformException ? error.code : 'storage');
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _folderBytes = null;
        });
      }
    }
    if (mounted && widget.work.id == work.id && message != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _pick() async {
    setState(() => _busy = true);
    final work = widget.work;
    DownloadTask? ready;
    var result = EnqueueResult.unavailable;
    try {
      final file = (await FilePicker.platform.pickFiles())?.files.singleOrNull;
      if (file == null || !mounted || widget.work.id != work.id) return;
      if (file.path != null) {
        if (RegExp(r'\.(zip|rar)$', caseSensitive: false).hasMatch(file.name)) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(archiveNotice(context))));
        }
        result = await widget.queue.importEroVoice(
          workId: work.id,
          workTitle: work.title,
          name: file.name,
          source: File(file.path!),
          size: file.size,
          onReady: (task) => ready = task,
        );
      }
    } catch (_) {
      // Picker errors can contain private paths.
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted || widget.work.id != work.id) return;
    if (ready?.canExtract == true) {
      final navigator = Navigator.of(context);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          content: Text(_text(context, 'Lihat ekstraksi di Unduhan.', 'See extraction in Downloads.')),
          action: SnackBarAction(label: _text(context, 'Unduhan', 'Downloads'),
              onPressed: () {
                if (navigator.mounted) navigator.push(MaterialPageRoute<void>(builder: (_) => const DownloadsScreen()));
              }),
        ));
      return;
    }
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
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
    OutlinedButton.icon(
      onPressed: _busy ? null : _pick,
      icon: const Icon(Icons.file_open_outlined),
      label: Text(_busy && _folderBytes == null
          ? _text(context, 'Memeriksa file…', 'Checking file…')
          : _text(context, 'Pilih file hasil unduhan', 'Choose downloaded file')),
    ),
    if (defaultTargetPlatform == TargetPlatform.android) ...[
      OutlinedButton.icon(
        onPressed: _busy ? null : _folder,
        icon: const Icon(Icons.folder_open_outlined),
        label: Text(_text(context, 'Pilih folder hasil ekstraksi', 'Choose extracted folder')),
      ),
      Text(_text(context, 'Salin audio, gambar, dan teks ke karya ini. Maks. 4 GiB, sisakan 256 MiB.',
          'Copy audio, images and text to this work. Up to 4 GiB; leave 256 MiB free.'),
          style: Theme.of(context).textTheme.bodySmall),
      if ((_folderBytes ?? -1) >= 0) ...[
        Text('${_text(context, "Menyalin", "Copying")} · ${formatBytes(_folderBytes!)}'),
        TextButton(onPressed: widget.queue.cancelExtraction, child: Text(_text(context, 'Batal', 'Cancel'))),
      ],
    ],
  ]);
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
  List<UserScript> _scripts = [];
  bool _scriptsReady = false;
  bool _canScript = true;
  final _filteredSites = <String>{};
  bool _changingFilter = false;
  late Uri _location = Uri.parse(widget.url);
  late VpnPhase _phase = VpnController.instance.phase;
  String? _network;
  String? _downloadHash;
  StreamSubscription<List<DownloadTask>>? _updates;
  DownloadTask? _task;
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

  Future<bool> _send(String action, [Object? url]) async {
    try {
      return await _channel?.invokeMethod<bool>(action, url) == true;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  void initState() {
    super.initState();
    VpnController.instance.addListener(_routeChanged);
    _updates = widget.queue.tasksStream.listen(_update);
  }

  void _update(List<DownloadTask> tasks) {
    if (!mounted || _downloadHash == null) return;
    final next = tasks.where((task) => task.workId == widget.work.id && task.hash == _downloadHash).firstOrNull;
    if (_task == next && next?.canExtract != true) return;
    setState(() => _task = next);
  }

  Future<void> _routeChanged() async {
    final phase = VpnController.instance.phase;
    if (phase == _phase) return;
    setState(() {
      _phase = phase;
      _network = null;
    });
    if (_channel == null || _unavailable || _clearing ||
        phase == VpnPhase.failed || phase == VpnPhase.connecting) {
      return;
    }
    final ok = await _send('reroute');
    if (mounted && phase == _phase && !ok) setState(() => _unavailable = true);
  }

  List<Map<String, Object>> get _rules => _scripts.expand((s) =>
      s.rules(indonesian: Localizations.localeOf(context).languageCode == 'id')).toList();

  Future<void> _created(int id) async {
    if (!mounted) return;
    try {
      _scripts = await UserScript.load();
      _scriptsReady = true;
    } catch (_) {
      if (mounted) _message(_t('Script gagal dibaca.', 'Could not read scripts.'));
    }
    if (!mounted) return;
    _channel = MethodChannel('hiraukan/download-page/$id')..setMethodCallHandler(_event);
    if (!await _send('open', {'url': widget.url, 'scripts': _rules}) && mounted) {
      setState(() => _unavailable = true);
    }
  }

  Future<void> _changeScripts({bool mute = false}) async {
    if (!_scriptsReady) {
      _message(_t('Script belum dapat dibaca. Buka lagi tab.', 'Scripts unavailable. Reopen the tab.'));
      return;
    }
    if (mute) {
      for (final script in _scripts) {
        if (script.hosts.contains(_host)) script.muted.add(_host);
      }
    } else {
      await Navigator.push(context, MaterialPageRoute<void>(
        builder: (_) => UserScriptsScreen(scripts: _scripts, site: _host),
      ));
    }
    if (!mounted) return;
    try {
      await UserScript.save(_scripts);
    } catch (_) {
      if (mounted) _message(_t('Perubahan hanya berlaku di tab ini.', 'Changes apply only to this tab.'));
    }
    if (!mounted) return;
    final ok = await _send('scripts', {'scripts': _rules});
    if (mounted) setState(() => _unavailable = !ok);
  }

  Future<void> _toggleAdFilter() async {
    if (_changingFilter || _clearing || _unavailable) return;
    final host = _host;
    final enabled = !_filteredSites.contains(host);
    setState(() => _changingFilter = true);
    final ok = await _send('adFilter', {'host': host, 'enabled': enabled});
    if (!mounted) return;
    setState(() {
      _changingFilter = false;
      if (ok && enabled) _filteredSites.add(host);
      if (ok && !enabled) _filteredSites.remove(host);
    });
    if (!ok) {
      _message(_t('Setelan iklan tidak dapat diubah. Coba setelah halaman selesai dimuat.',
          'Could not change ad blocking. Try again after the page loads.'));
    } else if (_host == host) {
      _message(_t('Muat ulang halaman untuk menerapkan setelan iklan.',
          'Reload the page to apply the ad setting.'));
    }
  }

  Future<void> _copy() async {
    try {
      final url = await _channel?.invokeMethod<String>('current');
      if (!mounted) return;
      final uri = url == null ? null : Uri.tryParse(url);
      if (uri == null || (!EroVoiceFile.fileHost(uri) && !EroVoiceSourceAdapter.downloadPage(url!)) ||
          RegExp(r'(?:token|session|cookie|auth|password|signature|config|jsessionid|api[_-]?key|bearer|sig)[/=:;]|\beyJ[\w-]+\.[\w-]+\.',
            caseSensitive: false).hasMatch(Uri.decodeComponent(uri.path))) {
        throw const FormatException();
      }
      if (uri.hasQuery || uri.hasFragment) {
        final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
          scrollable: true, title: Text(_t('Salin tautan?', 'Copy link?')),
          content: Text(_t('Parameter mungkin berisi sesi. Salin tanpa parameter dan fragmen? Tautan bisa tidak berfungsi.',
              'Parameters may contain session data. Copy without parameters and fragment? The link may no longer work.')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: Text(_t('Batal', 'Cancel'))),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(_t('Salin', 'Copy'))),
          ],
        ));
        if (ok != true || !mounted) return;
      }
      await Clipboard.setData(ClipboardData(text: uri.removeFragment().toString().split('?').first));
      if (mounted) _message(_t('Tautan disalin.', 'Link copied.'));
    } catch (_) {
      if (mounted) _message(_t('Tautan tidak dapat disalin dengan aman.', 'Cannot safely copy this link.'));
    }
  }

  Future<void> _event(MethodCall event) async {
    if (!mounted || _clearing || _unavailable) return;
    switch (event.method) {
      case 'network':
        setState(() => _network = event.arguments as String?);
      case 'location':
        final uri = Uri.tryParse(event.arguments as String);
        if (uri != null && uri.scheme == 'https') {
          setState(() {
            _location = uri;
            _host = uri.host;
          });
        }
      case 'unsupportedScripts':
        setState(() => _canScript = false);
        _message(_t('WebView ini tidak mendukung User Scripts.', 'This WebView does not support User Scripts.'));
      case 'scriptError':
      case 'scriptHang':
        final hang = event.method == 'scriptHang';
        final data = event.arguments;
        var changed = false;
        for (final script in _scripts) {
          if (hang ? script.enabled && script.hosts.contains(data) : script.key == data[0]) {
            if (!hang && script.lastError == data[1]) continue;
            if (hang) script.muted.add(data as String);
            script.lastError = hang ? 'hang' : data[1] as String;
            changed = true;
          }
        }
        if (changed) {
          setState(() {});
          try {
            await UserScript.save(_scripts);
          } catch (_) {
            if (mounted) _message(_t('Status script gagal disimpan.', 'Could not save script status.'));
          }
        }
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
          await _confirm(args[0] as String, args[1] as String, args[2] as int, args.length > 3 && args[3] == true);
        } catch (_) {
          if (mounted) _message(_fallback);
        } finally {
          _confirming = false;
        }
    }
  }

  Future<void> _confirm(String url, String name, int bytes, bool sessionAvailable) async {
    final uri = Uri.tryParse(url);
    if (uri == null ||
        !EroVoiceFile.fileHost(uri) ||
        !widget.queue.acceptsPublicUrl(url)) {
      _message('${_t("Perlu tautan file HTTPS publik.", "A public HTTPS file link is required.")} $_fallback');
      return;
    }
    if (!EroVoiceFile.supportedName(name)) {
      _message('${_t("Nama atau format file tidak dikenali.", "Unrecognized file name or format.")} $_fallback');
      return;
    }
    final work = widget.work;
    int? free;
    if (Platform.isAndroid) free = await widget.queue.availableBytes();
    if (!mounted) return;
    final hash = 'ero_voice:browser:${EroVoiceFile.key(uri)}';
    final existing = widget.queue.tasks.where((t) => t.workId == work.id && t.hash == hash).firstOrNull;
    final partial = existing?.status == DownloadStatus.completed ? 0 : existing?.downloadedBytes ?? 0;
    final enough = free == null || free - storageReserve >= (bytes > partial ? bytes - partial : 0);
    final size = bytes > 0 ? formatBytes(bytes) : _t('Ukuran tidak diketahui', 'Unknown size');
    var allowSession = false;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(_t('Unduh ke Hiraukan?', 'Download to Hiraukan?')),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text([
            uri.host,
            name,
            size,
            if (partial > 0)
              _t('Sudah tersimpan ${formatBytes(partial)}. Lanjut hanya jika file cocok.',
                  '${formatBytes(partial)} saved. Resume only if the file matches.'),
            if (free != null) '${_t("Ruang kosong", "Free space")}: ${formatBytes(free)}',
            if (!enough) _t('Ruang tidak cukup.', 'Not enough space.'),
            if (RegExp(r'\.(zip|rar)$', caseSensitive: false).hasMatch(name))
              archiveNotice(context)
            else if (bytes < 1 || bytes >= 100 * 1024 * 1024)
              _t('Sisakan 256 MiB dan ruang tambahan untuk ekstraksi.', 'Leave 256 MiB free plus room for extraction.'),
            if (work.id > 0 || work.sourceId?.isNotEmpty == true) work.displayId,
            work.title,
            _t(
              'Setelah aplikasi ditutup, buka lagi tautan yang sama untuk melanjutkan.',
              'Reopen the same link to resume after the app closes.',
            ),
          ].join('\n')),
          if (sessionAvailable)
            StatefulBuilder(builder: (context, update) => CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: allowSession,
              onChanged: (value) => update(() => allowSession = value == true),
              title: Text(_t('Jika ditolak, izinkan cookie sesi unduhan khusus ${uri.host} untuk file ini saja.',
                  'If denied, allow a download session cookie for ${uri.host} for this file only.')),
            )),
        ]),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(_t('Batal', 'Cancel')),
          ),
          FilledButton(
            onPressed: enough ? () => Navigator.pop(context, true) : null,
            child: Text(partial > 0 ? _t('Coba lanjutkan', 'Try resuming') : _t('Unduh', 'Download')),
          ),
        ],
      ),
    );
    if (!mounted || accepted != true || _unavailable) return;
    final result = await widget.queue.addBrowserDownload(
      workId: work.id,
      workTitle: work.id < 0 && work.sourceId?.isNotEmpty == true
          ? '${work.displayId} · ${work.title}' : work.title,
      name: name,
      url: url,
      page: widget.url,
      approvedTab: allowSession ? _channel : null,
      size: bytes > 0 ? bytes : null,
    );
    if (!mounted) return;
    if (result == EnqueueResult.unavailable) {
      _message(_fallback);
    } else {
      _downloadHash = hash;
      _update(widget.queue.tasks);
      _message(result == EnqueueResult.available
          ? _t('File sudah ada di Downloads.', 'File already in Downloads.')
          : _t('Lihat status di Downloads.', 'Check progress in Downloads.'));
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
    VpnController.instance.removeListener(_routeChanged);
    _updates?.cancel();
    _channel?.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final vpn = VpnController.instance;
    final task = _task;
    final active = _canScript && !_unavailable && _host == _location.host
        ? _scripts.where((s) => s.active(_location)).length : 0;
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
                onSelected: (action) {
                  switch (action) {
                    case 'clear': _clear();
                    case 'copy': _copy();
                    case 'forward':
                      _send('forward').then((ok) {
                        if (mounted && !ok) _message(_t('Tidak ada halaman berikutnya.', 'No next page.'));
                      });
                    case 'scripts': _changeScripts();
                    case 'ads': _toggleAdFilter();
                  }
                },
                itemBuilder: (_) => [
                  PopupMenuItem(value: 'copy', child: Text(_t('Salin tautan', 'Copy link'))),
                  PopupMenuItem(value: 'forward', child: Text(_t('Maju', 'Forward'))),
                  PopupMenuItem(value: 'scripts', child: Text(_t('Script pengguna', 'User Scripts'))),
                  CheckedPopupMenuItem<String>(
                    value: 'ads',
                    checked: _filteredSites.contains(_host),
                    enabled: !_changingFilter,
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(_t('Blokir iklan di browser unduhan',
                          'Block ads in the download browser')),
                      subtitle: Text('$_host\n${_t(
                        'Mengurangi iklan pihak ketiga. Beberapa halaman mungkin tidak bekerja dengan benar.',
                        'Reduces third-party ads. Some pages may not work correctly.',
                      )}'),
                    ),
                  ),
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
                              VpnPhase.connecting => vpn.checking
                                  ? _t('menghubungkan', 'connecting')
                                  : _t('memutus koneksi', 'disconnecting'),
                              VpnPhase.connected => _t('tersambung', 'connected'),
                              VpnPhase.failed => _t('gagal', 'failed'),
                            };
                            final network = _unavailable
                                ? _t('tidak tersedia', 'unavailable')
                                : switch (_network) {
                                    'outside' => _t('jaringan biasa', 'regular network'),
                                    'default' => _t('jaringan Android (termasuk VPN luar jika aktif)',
                                        'Android default (including external VPN if active)'),
                                    _ => _t('rute belum dikonfirmasi', 'route not confirmed'),
                                  };
                            return Text(
                              'Browser: $network\nVPN Hiraukan: $status',
                              textAlign: TextAlign.center,
                            );
                          },
                        ),
                        if (!_unavailable && _canScript && _scripts.any((s) =>
                            s.enabled && s.hosts.contains(_host) && !s.muted.contains(_host)))
                          TextButton.icon(onPressed: () => _changeScripts(mute: true),
                              icon: const Icon(Icons.code_off),
                              label: Text(_t('$active script aktif · Mode aman di situs ini',
                                  'Enabled scripts: $active · Safe mode on this site')))
                        else if (_canScript && !_unavailable && _scripts.isNotEmpty)
                          Text(_t('0 script aktif', 'Enabled scripts: 0')),
                        if (task != null) ...[
                          if (task.status == DownloadStatus.downloading)
                            LinearProgressIndicator(value: task.totalBytes == null ? null : task.progress),
                          if (task.status == DownloadStatus.failed) ...[
                            Text(browserFailure(context, task)),
                            TextButton(onPressed: () => _send('reload'),
                                child: Text(_t('Buka lagi host', 'Reopen host'))),
                          ],
                          if (task.canExtract)
                            ArchiveAction(widget.queue, task)
                          else if (task.status == DownloadStatus.completed)
                            Text(_t('Tersedia offline', 'Available offline'))
                          else
                            TextButton(onPressed: () => Navigator.push(context,
                                MaterialPageRoute<void>(builder: (_) => const DownloadsScreen())),
                                child: Text('Downloads · ${formatBytes(task.downloadedBytes)}')),
                        ],
                        Wrap(
                          alignment: WrapAlignment.center,
                          children: [
                            TextButton.icon(
                              icon: const Icon(Icons.open_in_new),
                              label: Text(_t('Buka di browser lain', 'Open in another browser')),
                              onPressed: _external,
                            ),
                            EroVoicePicker(work: widget.work, queue: widget.queue),
                            TextButton(onPressed: () => Navigator.pop(context),
                                child: Text(_t('Coba host lain', 'Try another host'))),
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
                              '${_t("Profil terpisah atau rute browser tidak tersedia.", "Separate profile or browser network unavailable.")} $_fallback',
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
