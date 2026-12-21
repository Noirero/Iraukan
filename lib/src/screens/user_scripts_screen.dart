import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

import '../services/browser_transfer.dart';
import '../services/script_source.dart';
import '../services/user_scripts.dart';

enum _Add { create, share, url, file, fork }

class UserScriptsScreen extends StatefulWidget {
  const UserScriptsScreen({super.key, required this.scripts, this.createClient = browserClient});
  final List<UserScript> scripts;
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
    '128 pola, 64 API per script. Pembaruan manual. Kode tidak dicadangkan agar tetap pribadi.',
    'Up to 1 MiB each, 12 scripts, 3 MiB total to limit WebView memory. '
    '128 patterns, 64 APIs per script. Manual updates. Code stays out of backups for privacy.',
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

  Future<String?> _input(String title, String initial, {bool url = false}) =>
      Navigator.push<String>(context, MaterialPageRoute(builder: (_) => _ScriptEditor(
        title: title, initial: initial, url: url, hint: url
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
      final script = UserScript.parse(source.text, origin: source.origin, updated: DateTime.now());
      script.checkInstall(widget.scripts, replacing: old);
      if (old != null) script.muted.addAll(old.muted.where(script.hosts.contains));
      setState(() => _busy = false);
      final approved = await _preview(script, old: old);
      if (!mounted || !approved) return;
      setState(() {
        _search.clear();
        if (old == null) {
          widget.scripts.add(script);
        } else {
          widget.scripts[widget.scripts.indexOf(old)] = script;
        }
      });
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
    for (final match in script.matches) '${t("Diizinkan", "Allowed")}: $match',
    for (final exclude in script.excludes) '${t("Kecuali", "Except")}: $exclude',
    for (final issue in script.skipped) '${t("Diabaikan", "Ignored")}: ${issue.explain(_id)}',
    script.when,
    'API: ${script.grants.isEmpty ? "none" : script.grants.join(", ")}',
    if (script.unsupported.isNotEmpty) '${t("Tidak didukung", "Unsupported")}: ${script.unsupported.join(", ")}',
    if (script.muted.isNotEmpty) '${t("Mati di", "Disabled on")}: ${script.muted.join(", ")}',
    if (script.updateUrl != null) '@updateURL: ${script.updateUrl}',
    if (script.downloadUrl != null) '@downloadURL: ${script.downloadUrl}',
  ].join('\n');

  Future<bool> _preview(UserScript script, {UserScript? old, bool enable = false}) async =>
      await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(enable ? t('Aktifkan script?', 'Enable script?') : t('Periksa script', 'Review script')),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (old != null) ...[
            Text(t('Sebelumnya', 'Before'), style: Theme.of(context).textTheme.titleMedium),
            Text(_summary(old), textDirection: TextDirection.ltr),
            const Divider(),
            Text(t('Sesudah', 'After'), style: Theme.of(context).textTheme.titleMedium),
          ],
          Text(_summary(script), textDirection: TextDirection.ltr),
          const SizedBox(height: 12),
          if (script.unsupported.isNotEmpty)
            Text(t('API belum didukung. Script hanya dapat disimpan dalam keadaan mati.',
                'Unsupported API. This script can only be stored disabled.'),
                style: TextStyle(color: Theme.of(context).colorScheme.error)),
          Text(t('Script dapat membaca, mengubah, atau mengirim isi halaman situs ini. Jangan masukkan kredensial. Hanya aktifkan sumber tepercaya.',
              'Scripts can read, change or transmit page content on these sites. Do not enter credentials. Enable only trusted code.')),
          ExpansionTile(title: Text(t('Lihat sumber', 'View source')),
              children: [SelectableText(script.source, textDirection: TextDirection.ltr)]),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(t('Batal', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(enable
              ? t('Aktifkan', 'Enable') : old == null ? t('Pasang dalam keadaan mati', 'Install disabled')
              : t('Simpan dan matikan', 'Save and disable'))),
        ],
      )) == true;

  Future<void> _toggle(UserScript script, bool enabled) async {
    if (enabled && !await _preview(script, enable: true)) return;
    if (mounted) setState(() => script.enabled = enabled);
  }

  Widget _card(UserScript script) {
    final theme = Theme.of(context);
    final problem = script.restoreProblem;
    final name = problem == null ? script.name : t('Perbaiki metadata', 'Fix metadata');
    final canEnable = problem == null && script.unsupported.isEmpty;
    final enabled = script.enabled && canEnable;
    final updated = script.updated?.toLocal();
    final locale = MaterialLocalizations.of(context);
    final sites = script.hosts.toList();
    return Card(
      key: ObjectKey(script),
      child: Padding(padding: const EdgeInsets.all(14), child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(name, textDirection: TextDirection.ltr, style: theme.textTheme.titleMedium),
          if (problem != null)
            Text(problem.explain(_id), style: TextStyle(color: theme.colorScheme.error))
          else
            Text('${script.version.isEmpty ? "—" : "v${script.version}"} · ${sites.first}'
              '${sites.length > 1 ? " +${sites.length - 1}" : ""}', style: TextStyle(color: theme.colorScheme.primary)),
          if (script.description.isNotEmpty) Text(script.description, maxLines: 3, overflow: TextOverflow.ellipsis),
          if (updated != null) Text('${t("Diperbarui", "Updated")} ${locale.formatShortDate(updated)} '
              '${locale.formatTimeOfDay(TimeOfDay.fromDateTime(updated))}', style: theme.textTheme.bodySmall),
          if (script.unsupported.isNotEmpty)
            Text('${t("Tidak didukung", "Unsupported")}: ${script.unsupported.join(", ")}',
                style: TextStyle(color: theme.colorScheme.error)),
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
      appBar: AppBar(title: const Text('User Scripts')),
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
