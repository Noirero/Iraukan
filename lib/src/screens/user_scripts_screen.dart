import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

import '../services/android_document_export.dart';
import '../services/browser_transfer.dart';
import '../services/script_source.dart';
import '../services/user_scripts.dart';

enum _Add { create, share, url, file, fork }
enum _Review { edit, accept }

class UserScriptsScreen extends StatefulWidget {
  const UserScriptsScreen({super.key, required this.scripts, this.createClient = browserClient, this.site});
  final List<UserScript> scripts;
  final String? site;
  final Future<Dio> Function() createClient;

  @override
  State<UserScriptsScreen> createState() => _UserScriptsScreenState();
}

class _UserScriptsScreenState extends State<UserScriptsScreen> {
  bool _busy = false;
  final _search = TextEditingController();
  bool get _id => Localizations.localeOf(context).languageCode == 'id';
  String t(String id, String en) => _id ? id : en;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  static const _template = '''// ==UserScript==
// @name
// @namespace
// @version 1.0
// @description
// @match https://example.org/*
// @run-at document-end
// @grant none
// ==/UserScript==

''';

  String _label(_Add add) => switch (add) {
    _Add.create => t('Script baru', 'New script'),
    _Add.share => t('Tambah dari berbagi pengguna', 'Add from user sharing'),
    _Add.url => t('Impor dari URL', 'Import from URL'),
    _Add.file => t('Impor dari file', 'Import from file'),
    _Add.fork => t('Pasang dari GreasyFork', 'Install from GreasyFork'),
  };

  String get _limits => t(
    'Maks. 1 MiB per script, 12 script, total 3 MiB untuk membatasi memori WebView. '
    'Termasuk pustaka (maks. 8). 128 pola, 8 regex, 64 API per script. Pembaruan manual. Kode di luar cadangan biasa.',
    'Up to 1 MiB each, 12 scripts, 3 MiB total to limit WebView memory. '
    'Includes libraries (up to 8). 128 patterns, 8 regexes, 64 APIs per script. Manual updates. Code stays out of regular backups.',
  );

  Future<void> _add() async {
    final choice = await showModalBottomSheet<_Add>(
      context: context, useSafeArea: true, isScrollControlled: true, showDragHandle: true,
      builder: (ctx) => SafeArea(child: ListView(shrinkWrap: true, children: [
        Padding(padding: const EdgeInsets.symmetric(horizontal: 20), child: Text(_limits)),
        for (final add in _Add.values)
          ListTile(
            leading: Icon(switch (add) {
              _Add.create => Icons.edit_note,
              _Add.share => Icons.content_paste,
              _Add.url => Icons.link,
              _Add.file => Icons.file_open_outlined,
              _Add.fork => Icons.public,
            }),
            title: Text(_label(add)),
            subtitle: Text(switch (add) {
              _Add.create => t('Mulai dari templat', 'Start from a template'),
              _Add.share => t('Tempel kode atau tautan .user.js', 'Paste code or a .user.js link'),
              _Add.url => 'https://…/script.user.js',
              _Add.file => t('Pilih .user.js di perangkat', 'Choose a local .user.js file'),
              _Add.fork => t('Tempel URL halaman script', 'Paste a script page URL'),
            }),
            onTap: () => Navigator.pop(ctx, add),
          ),
      ])),
    );
    if (mounted && choice != null) await _import(choice);
  }

  Future<String?> _input(String title, String initial, {bool url = false, bool site = false}) =>
      Navigator.push<String>(context, MaterialPageRoute(builder: (_) => _ScriptEditor(
        title: title, initial: initial, url: url, hint: site ? 'example.org' : url
            ? t('URL HTTPS publik tanpa parameter', 'Public HTTPS URL without a query')
            : t('Kode .user.js', '.user.js code'),
        submit: t('Pratinjau', 'Preview'),
      )));

  Future<void> _import(_Add add, {UserScript? old, String? edit}) async {
    if (_busy) return;
    setState(() => _busy = true);
    ScriptSource? source;
    String? correction;
    try {
      if (add == _Add.file) {
        source = await ScriptSource.pick();
      } else {
        final remote = add == _Add.url || add == _Add.fork;
        final value = await _input(
          edit != null ? t('Ubah sumber', 'Edit source') : old != null ? t('Perbarui', 'Update') : _label(add),
          edit ?? (remote ? _updateLink(old) : add == _Add.create ? _template : ''),
          url: remote,
        );
        if (value == null || !mounted) return;
        final link = remote || (add == _Add.share && !value.trim().startsWith('//'));
        source = link
            ? await ScriptSource.fetch(value, widget.createClient, greasyFork: add == _Add.fork)
            : ScriptSource(value, old?.origin);
      }
      if (!mounted || source == null) return;
      final script = UserScript.parse(source.text, origin: source.origin, updated: DateTime.now(), allowInspection: true);
      script.checkInstall(widget.scripts, replacing: old);
      if (old != null) {
        script.selected.addAll(old.selected.where(script.acceptsSite));
        script.muted.addAll(old.muted.where(script.acceptsSite));
        for (final url in script.requires) {
          if (old.libraries.containsKey(url)) script.libraries[url] = old.libraries[url]!;
        }
        script.checkInstall(widget.scripts, replacing: old);
      }
      setState(() => _busy = false);
      final action = await _preview(script, old: old);
      if (!mounted || action == null) return;
      if (action == _Review.edit) {
        correction = script.source;
      } else {
        setState(() {
          _search.clear();
          if (old == null) {
            widget.scripts.add(script);
          } else {
            widget.scripts[widget.scripts.indexOf(old)] = script;
          }
        });
      }
    } catch (error) {
      if (!mounted) return;
      setState(() => _busy = false);
      final canEdit = source != null && source.text.length <= UserScript.limit;
      final fix = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(t('Belum dipasang', 'Not installed')),
        content: Text(error is ScriptProblem ? error.explain(_id) : add == _Add.file
            ? t('File gagal dibaca. Periksa akses file.', 'Could not read this file. Check file access.')
            : t('Sumber tidak dapat dimuat. Periksa URL dan jaringan browser.',
                'Could not load the source. Check the URL and browser network.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(t('Tutup', 'Close'))),
          if (canEdit) FilledButton(onPressed: () => Navigator.pop(ctx, true),
              child: Text(t('Ubah sumber', 'Edit source'))),
        ],
      ));
      if (fix == true) correction = source?.text;
    } finally {
      if (mounted && _busy) setState(() => _busy = false);
    }
    if (mounted && correction != null) await _import(_Add.create, old: old, edit: correction);
  }

  // A remote install stays pinned to its reviewed source. Metadata from a
  // local script can only prefill an editable, explicitly submitted URL.
  String _updateLink(UserScript? script) {
    if (script == null) return '';
    if (script.origin != null) return script.origin.toString();
    for (final value in [script.downloadUrl, script.updateUrl]) {
      if (value != null && value.endsWith('.user.js')) {
        try {
          return ScriptSource.publicUrl(value).toString();
        } on ScriptProblem {
          continue;
        }
      }
    }
    return '';
  }

  String _summary(UserScript script) => script.restoreProblem?.explain(_id) ?? [
    '${script.name} · ${script.version.isEmpty ? "—" : script.version}',
    if (script.namespace.isNotEmpty) '@namespace: ${script.namespace}',
    if (script.description.isNotEmpty) script.description,
    '${t("Sumber", "Source")}: ${script.origin ?? t("Lokal", "Local")} · ${script.bytes} byte',
    if (script.grants.contains('unsafeWindow'))
      t('unsafeWindow: script dapat membaca dan mengubah data serta fungsi halaman asli di situs yang Anda izinkan. '
          'Hanya di halaman utama browser tautan. Jangan masukkan kata sandi.',
        'unsafeWindow: the script can read and change data and functions on the original page on sites you approve. '
          'Only in the link browser’s main page. Do not enter passwords.'),
    for (final match in script.matches) '${t("Pola", "Pattern")}: ${match.raw}',
    for (final exclude in script.excludes) '${t("Kecuali", "Except")}: ${exclude.raw}',
    for (final issue in script.skipped) '${t("Diabaikan", "Ignored")}: ${issue.explain(_id)}',
    script.when,
    'API: ${script.grants.isEmpty ? "none" : script.grants.join(", ")}',
    if (script.connect.isNotEmpty) '@connect: ${script.connect.join(", ")}',
    if (script.grants.any((g) => g.toLowerCase().contains('xmlhttp')))
      t('Hanya baca teks/JSON (GET) dari situs aktif dan @connect yang tercantum, tanpa cookie. Situs dapat menolak akses. Maks. 256 KiB, 10 detik.',
        'GET text/JSON only on the current site and listed @connect sites. No cookies. Sites may refuse access. Up to 256 KiB, 10 seconds.'),
    if (script.grants.any((g) => g.contains('Value')))
      t('Nilai tersimpan per script di penyimpanan situs. Situs dapat membacanya.',
        'Values use site storage per script. The site can read them.'),
    if (script.grants.any((g) => g.contains('Clipboard') || g.contains('MenuCommand') || g.contains('InTab')))
      t('Buka menu bernama script di halaman. Salin dan buka tautan perlu ketukan; tautan HTTPS dibuka di tab ini.',
        'Use the script menu on the page. Copy and open require a tap; HTTPS links open in this tab.'),
    for (final url in script.requires) '@require: $url',
    if (script.unsupported.isNotEmpty) '${t("Tidak didukung", "Unsupported")}: ${script.unsupported.join(", ")}',
    if (script.muted.isNotEmpty) '${t("Mati di", "Disabled on")}: ${script.muted.join(", ")}',
    if (script.updateUrl != null) '@updateURL: ${script.updateUrl}',
    if (script.downloadUrl != null) '@downloadURL: ${script.downloadUrl}',
  ].join('\n');

  String _rating(UserScript script) {
    if (!script.canEnable) {
      return t('Tidak dapat berjalan · simpan untuk diperiksa', 'Cannot run · save for inspection');
    }
    if (!script.ready) {
      return [
        t('Dukungan sebagian', 'Partial support'),
        if (script.hosts.isEmpty) t('pilih situs', 'choose sites'),
        if (!script.requires.every(script.libraries.containsKey)) t('periksa pustaka', 'review libraries'),
      ].join(' · ');
    }
    return script.limited
        ? t('Dukungan sebagian · lihat batas di bawah', 'Partial support · see limits below')
        : t('Metadata didukung penuh · fungsi belum diuji', 'Metadata fully supported · functionality untested');
  }

  Future<_Review?> _preview(UserScript script, {UserScript? old, bool enable = false}) {
    final additions = old == null || old.restoreProblem != null ? <String>{} : {
      ...script.matches.map((m) => m.raw).where((p) => !old.matches.any((m) => m.raw == p)),
      ...script.grants.where((g) => !old.grants.contains(g)),
      ...script.connect.where((h) => !old.connect.contains(h)),
      ...script.requires.where((url) => !old.requires.contains(url)),
      for (final p in old.excludes)
        if (!script.excludes.any((m) => m.raw == p.raw)) '${t("Pengecualian dihapus", "Removed exclusion")}: ${p.raw}',
    };
    var fetching = false, reviewed = additions.isEmpty;
    String? error;
    return showDialog<_Review>(context: context, builder: (ctx) => StatefulBuilder(builder: (ctx, refresh) {
      Future<void> library(String url) async {
        refresh(() { fetching = true; error = null; });
        final previous = script.libraries[url];
        try {
          final result = await ScriptSource.fetch(url, widget.createClient, library: true);
          if (!ctx.mounted) return;
          script.libraries[url] = ScriptLibrary(result.text);
          script.checkInstall(widget.scripts, replacing: enable ? widget.scripts.firstWhere((s) => s.key == script.key) : old);
        } catch (e) {
          if (!ctx.mounted) return;
          if (previous != null) {
            script.libraries[url] = previous;
          } else {
            script.libraries.remove(url);
          }
          error = e is ScriptProblem ? e.explain(_id) : t('Pustaka gagal diunduh. Periksa koneksi.',
              'Library download failed. Check your connection.');
        } finally {
          if (ctx.mounted) refresh(() => fetching = false);
        }
      }

      final current = widget.site;
      return AlertDialog(
        scrollable: true,
        title: Text(enable ? t('Aktifkan script?', 'Enable script?') : script.matches.isEmpty && old == null
            ? t('Belum dipasang', 'Not installed') : t('Periksa script', 'Review script')),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (old != null) ...[
            Text(t('Sebelumnya', 'Before'), style: Theme.of(context).textTheme.titleMedium),
            Text(_summary(old), textDirection: TextDirection.ltr),
            const Divider(),
            Text(t('Sesudah', 'After'), style: Theme.of(context).textTheme.titleMedium),
          ],
          Text(_rating(script), style: Theme.of(context).textTheme.titleMedium),
          Text(_summary(script), textDirection: TextDirection.ltr),
          if (additions.isNotEmpty)
            CheckboxListTile(contentPadding: EdgeInsets.zero, value: reviewed,
              title: Text(t('Saya menyetujui izin baru', 'I approve the new permissions')),
              subtitle: SelectableText(additions.join('\n')),
              onChanged: (v) => refresh(() => reviewed = v == true)),
          const Divider(),
          if (script.matches.isEmpty)
            Text(t('Tidak ada pola situs HTTPS yang didukung. Script akan tetap mati.',
                'No supported HTTPS site pattern. This script will stay off.'))
          else
            Text(t('Hanya izinkan situs terpilih', 'Allow selected sites only')),
          if (script.needsSites) ...[
            Text(t('Tanda * bukan izin untuk semua situs. Tambahkan nama situs satu per satu.',
                '* does not allow every site. Add individual site names.')),
            if (current != null && script.acceptsSite(current) && !script.hosts.contains(current))
              TextButton(onPressed: script.selected.length >= 32 ? null : () => refresh(() => script.selected.add(current)),
                  child: Text('${t("Tambahkan situs ini", "Add this site")}: $current')),
            TextButton(onPressed: script.selected.length >= 32 ? null : () async {
              final host = (await _input(t('Nama situs, misalnya example.org', 'Site name, e.g. example.org'),
                  '', url: true, site: true))?.trim().toLowerCase();
              if (host == null || !ctx.mounted) return;
              refresh(() {
                error = null;
                if (script.acceptsSite(host)) {
                  script.selected.add(host);
                  script.muted.remove(host);
                } else {
                  error = t('Situs di luar pola atau tidak aman. Masukkan nama saja, tanpa https://.',
                      'Unsafe or outside the pattern. Enter the name only, without https://.');
                }
              });
            }, child: Text(t('Tambah situs', 'Add site'))),
          ],
          for (final site in script.hosts)
            CheckboxListTile(contentPadding: EdgeInsets.zero, title: Text(site),
              value: !script.muted.contains(site), onChanged: (v) => refresh(() {
                if (v == true) { script.muted.remove(site); } else { script.muted.add(site); }
              })),
          if (script.canEnable && script.requires.isNotEmpty)
            Text(t('Unduh hanya jika Anda percaya sumbernya. Periksa kode dan SHA-256 sebelum menyimpan. '
                'Salinan lokal dijalankan sebelum script, tanpa unduhan otomatis.',
                'Download only from trusted sources. Check the code and SHA-256 before saving. '
                'Local copies run before the script and never refresh automatically.')),
          for (final url in script.requires) ...[
            Text(url, textDirection: TextDirection.ltr),
            if (script.libraries[url] case final lib?) ...[
              SelectableText('${lib.bytes} byte · SHA-256: ${lib.digest}'),
              ExpansionTile(title: Text(t('Kode pustaka', 'Library code')),
                  children: [SelectableText(lib.text, textDirection: TextDirection.ltr)]),
            ],
            if (script.canEnable)
              TextButton(onPressed: fetching ? null : () => library(url), child: Text(script.libraries.containsKey(url)
                  ? t('Unduh ulang untuk diperiksa', 'Download again for review')
                  : t('Izinkan unduh untuk diperiksa', 'Allow download for review'))),
          ],
          if (fetching) const LinearProgressIndicator(),
          if (error != null) Text(error!, style: TextStyle(color: Theme.of(ctx).colorScheme.error)),
          const SizedBox(height: 12),
          if (script.unsupported.isNotEmpty)
            Text(t('Izin, waktu muat, atau pustaka belum didukung. Script hanya dapat disimpan dalam keadaan mati.',
                'Unsupported permission, timing or library. This script can only be stored disabled.'),
                style: TextStyle(color: Theme.of(context).colorScheme.error)),
          Text(t('Script dapat membaca, mengubah, atau mengirim isi halaman situs ini. Jangan masukkan kredensial. Hanya aktifkan sumber tepercaya.',
              'Scripts can read, change or transmit page content on these sites. Do not enter credentials. Enable only trusted code.')),
          ExpansionTile(title: Text(t('Lihat sumber', 'View source')),
              children: [SelectableText(script.source, textDirection: TextDirection.ltr)]),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(t('Batal', 'Cancel'))),
          if (script.matches.isEmpty)
            TextButton(onPressed: () => Navigator.pop(ctx, _Review.edit), child: Text(t('Ubah sumber', 'Edit source'))),
          FilledButton(onPressed: fetching || !reviewed || (enable && (!script.ready ||
              script.hosts.every(script.muted.contains))) ? null : () => Navigator.pop(ctx, _Review.accept), child: Text(enable
              ? t('Aktifkan', 'Enable') : old == null ? t('Pasang dalam keadaan mati', 'Install disabled')
              : t('Simpan dan matikan', 'Save and disable'))),
        ],
      );
    }));
  }

  Future<void> _toggle(UserScript script, bool enabled) async {
    if (!enabled) {
      setState(() => script.enabled = false);
      return;
    }
    final draft = UserScript.restore(jsonEncode([script])).single;
    if (await _preview(draft, enable: true) != _Review.accept || !mounted) return;
    setState(() => widget.scripts[widget.scripts.indexOf(script)] = draft..enabled = true);
  }

  Future<void> _exchange(bool importing) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      if (importing) {
        final input = await ScriptSource.pick(bundle: true);
        if (input == null || !mounted) return;
        final next = UserScript.importList(input.text, widget.scripts);
        final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
          scrollable: true, title: Text(t('Impor daftar?', 'Import list?')),
          content: Text([
            t('Pengaturan berikut akan diterapkan. Script yang diimpor tetap mati sampai Anda memeriksanya.',
                'Apply these settings. Imported scripts stay off until reviewed.'),
            for (final s in next.where((s) => !widget.scripts.contains(s))) _summary(s),
          ].join('\n\n')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: Text(t('Batal', 'Cancel'))),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(t('Impor', 'Import'))),
          ],
        ));
        if (ok == true && mounted) {
          setState(() {
            _search.clear();
            widget.scripts..clear()..addAll(next);
          });
        }
      } else {
        final code = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
          scrollable: true, title: Text(t('Ekspor daftar', 'Export list')),
          content: Text(t('Daftar berisi nama, versi dan pengaturan situs. Tanpa kode, impor perlu script yang sama. '
              'Kode bisa berisi rahasia. Pustaka dan nilai situs tidak disertakan.',
              'Includes names, versions and site settings. Without code, import needs identical installed scripts. '
              'Code can contain secrets. Libraries and site data are excluded.')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: Text(t('Batal', 'Cancel'))),
            TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(t('Sertakan kode', 'Include code'))),
            FilledButton(onPressed: () => Navigator.pop(ctx, false), child: Text(t('Tanpa kode', 'Without code'))),
          ],
        ));
        if (code == null || !mounted) return;
        final bytes = utf8.encode(UserScript.exportList(widget.scripts, code: code));
        if (bytes.length > 8 * UserScript.limit) throw const FormatException();
        final result = await exportAndroidDocument(fileName: 'hiraukan-scripts.json', mimeType: 'application/json', bytes: bytes);
        if (result == AndroidDocumentResult.failed) throw const FormatException();
        if (mounted && result == AndroidDocumentResult.saved) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t('Daftar disimpan.', 'List saved.'))));
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e is ScriptProblem
            ? e.explain(_id) : t('Periksa file JSON dan izin penyimpanan.', 'Check the JSON file and storage access.'))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _card(UserScript script) {
    final theme = Theme.of(context);
    final problem = script.restoreProblem;
    final name = problem == null ? script.name : t('Perbaiki metadata', 'Fix metadata');
    final canEnable = script.canEnable;
    final enabled = script.enabled && canEnable;
    final updated = script.updated?.toLocal();
    final locale = MaterialLocalizations.of(context);
    final sites = script.hosts.toList();
    final siteLabel = sites.isNotEmpty
        ? '${sites.first}${sites.length > 1 ? " +${sites.length - 1}" : ""}'
        : script.matches.isEmpty
            ? t('Tidak ada pola situs yang didukung', 'No supported site pattern')
            : canEnable
                ? t('Ketuk sakelar untuk memilih situs', 'Tap the switch to choose sites')
                : t('Situs belum dipilih · periksa batasan di bawah', 'No site selected · review the limits below');
    return Card(
      key: ObjectKey(script),
      child: Padding(padding: const EdgeInsets.all(14), child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(name, textDirection: TextDirection.ltr, style: theme.textTheme.titleMedium),
          if (problem != null)
            Text(problem.explain(_id), style: TextStyle(color: theme.colorScheme.error))
          else
            Text('${script.version.isEmpty ? "—" : "v${script.version}"} · $siteLabel',
                style: TextStyle(color: theme.colorScheme.primary)),
          if (script.description.isNotEmpty) Text(script.description, maxLines: 3, overflow: TextOverflow.ellipsis),
          if (updated != null) Text('${t("Diperbarui", "Updated")} ${locale.formatShortDate(updated)} '
              '${locale.formatTimeOfDay(TimeOfDay.fromDateTime(updated))}', style: theme.textTheme.bodySmall),
          if (script.unsafeExclude)
            Text(t('Pengecualian tidak aman. Lihat rincian situs.', 'Unsafe exclusion. See site details.')),
          if (script.unsupported.isNotEmpty)
            Text('${t("Tidak didukung", "Unsupported")}: ${script.unsupported.join(", ")}',
                style: TextStyle(color: theme.colorScheme.error)),
          if (script.lastError != null)
            Text('${t("Masalah terakhir", "Last issue")}: ${switch (script.lastError) {
              'limit' => t('Batas tindakan tercapai.', 'Action limit reached.'),
              'hang' => t('Halaman macet. Script dimatikan di situs ini.', 'Page stalled. Disabled on this site.'),
              'api' => t('Situs atau browser menolak tindakan script.', 'Site or browser denied a script action.'),
              _ => t('Kode gagal berjalan atau diblokir situs.', 'Code failed or was blocked by the site.'),
            }}'),
          Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 4, children: [
            Semantics(label: name, child: Switch(
              value: enabled,
              onChanged: _busy || !canEnable ? null : (on) => _toggle(script, on),
            )),
            Text(enabled ? t('Aktif', 'Enabled') : t('Mati', 'Disabled')),
            IconButton(tooltip: t('Ubah sumber', 'Edit source'), icon: const Icon(Icons.edit_outlined),
                onPressed: _busy ? null : () => _import(_Add.create, old: script, edit: script.source)),
            IconButton(tooltip: t('Perbarui', 'Update'), icon: const Icon(Icons.update),
                onPressed: _busy ? null : () => _import(_updateLink(script).isEmpty ? _Add.file : _Add.url, old: script)),
            IconButton(tooltip: t('Hapus', 'Delete'), icon: const Icon(Icons.delete_outline),
                onPressed: _busy ? null : () => setState(() => widget.scripts.remove(script))),
          ]),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text(t('Situs, API dan sumber', 'Sites, APIs and source')),
            expandedCrossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(_rating(script)),
              Text(_summary(script), textDirection: TextDirection.ltr),
              TextButton.icon(icon: const Icon(Icons.code), label: Text(t('Lihat sumber', 'View source')),
                onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => Scaffold(
                  appBar: AppBar(title: Text(name)),
                  body: SafeArea(child: SingleChildScrollView(padding: const EdgeInsets.all(16),
                      child: SelectableText(script.source, textDirection: TextDirection.ltr))),
                )))),
              if (sites.isNotEmpty) Text(t('Izinkan di situs', 'Allow on site')),
              for (final site in sites)
                CheckboxListTile(contentPadding: EdgeInsets.zero, title: Text(site, textDirection: TextDirection.ltr),
                  value: !script.muted.contains(site),
                  onChanged: _busy ? null : (on) => setState(() {
                    if (on == true) {
                      script.muted.remove(site);
                    } else {
                      script.muted.add(site);
                    }
                  })),
            ],
          ),
        ],
      )),
    );
  }

  @override
  Widget build(BuildContext context) {
    final query = _search.text.trim().toLowerCase();
    final shown = widget.scripts.where((s) =>
        '${s.name} ${s.description} ${s.hosts.join(" ")}'.toLowerCase().contains(query)).toList();
    return Scaffold(
      appBar: AppBar(title: Text(t('Script pengguna', 'User Scripts')), actions: [
        PopupMenuButton<bool>(enabled: !_busy, onSelected: _exchange, itemBuilder: (_) => [
          PopupMenuItem(value: false, child: Text(t('Ekspor daftar', 'Export list'))),
          PopupMenuItem(value: true, child: Text(t('Impor daftar', 'Import list'))),
        ]),
      ]),
      body: SafeArea(child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(t('Khusus browser tautan. Script baru dan perubahan sumber selalu mati. Perubahan diterapkan saat kembali.',
              'Link browser only. New and edited scripts start disabled. Changes apply on return.')),
          const SizedBox(height: 12),
          FilledButton.icon(onPressed: _busy ? null : _add,
              icon: const Icon(Icons.add), label: Text(t('Tambah script', 'Add script'))),
          if (_busy) const LinearProgressIndicator(),
          if (widget.scripts.isEmpty)
            Padding(padding: const EdgeInsets.only(top: 20), child: Text(_limits))
          else ...[
            const SizedBox(height: 12),
            TextField(controller: _search, decoration: InputDecoration(prefixIcon: const Icon(Icons.search),
                hintText: t('Cari nama atau situs', 'Search name or site')),
                onChanged: (_) => setState(() {})),
            if (shown.isEmpty) Text(t('Tidak ada hasil.', 'No matches.')),
            for (final script in shown) _card(script),
          ],
        ],
      )),
    );
  }
}

class _ScriptEditor extends StatefulWidget {
  const _ScriptEditor({required this.title, required this.initial, required this.url,
      required this.hint, required this.submit});
  final String title, initial, hint, submit;
  final bool url;

  @override
  State<_ScriptEditor> createState() => _ScriptEditorState();
}

class _ScriptEditorState extends State<_ScriptEditor> {
  late final _text = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.title)),
    body: SafeArea(child: Padding(padding: const EdgeInsets.all(16), child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: TextField(
          controller: _text, autofocus: true, autocorrect: false, enableSuggestions: false,
          textDirection: TextDirection.ltr, style: const TextStyle(fontFamily: 'monospace'),
          textAlignVertical: TextAlignVertical.top,
          keyboardType: widget.url ? TextInputType.url : TextInputType.multiline,
          expands: true, minLines: null, maxLines: null,
          decoration: InputDecoration(hintText: widget.hint, border: const OutlineInputBorder()),
        )),
        FilledButton(onPressed: () => Navigator.pop(context, _text.text), child: Text(widget.submit)),
      ],
    ))),
  );
}
