import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../services/user_scripts.dart';

class UserScriptsScreen extends StatefulWidget {
  const UserScriptsScreen({super.key, required this.scripts});
  final List<UserScript> scripts;

  @override
  State<UserScriptsScreen> createState() => _UserScriptsScreenState();
}

class _UserScriptsScreenState extends State<UserScriptsScreen> {
  String t(String id, String en) => Localizations.localeOf(context).languageCode == 'id' ? id : en;

  Future<void> _import() async {
    try {
      final picked = (await FilePicker.platform.pickFiles())?.files.singleOrNull;
      if (picked == null) return;
      if (!picked.name.endsWith('.user.js') ||
          picked.size > UserScript.limit ||
          picked.path == null ||
          widget.scripts.length >= 12) {
        throw const FormatException();
      }
      final file = File(picked.path!);
      if (await file.length() > UserScript.limit) throw const FormatException();
      final script = UserScript.parse(await file.readAsString());
      if (!mounted) return;
      if (widget.scripts.any((s) => s.source == script.source)) throw const FormatException();
      setState(() => widget.scripts.add(script));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            t(
              'Impor gagal. Periksa duplikat, metadata, domain HTTPS persis untuk @match/@include dan @exclude, serta ukuran (maks. 256 KiB, 12 script).',
              'Import failed. Check duplicates, metadata, exact HTTPS @match/@include and @exclude domains and size (max 256 KiB, 12 scripts).',
            ),
          ),
        ),
      );
    }
  }

  String _summary(UserScript script) => [
    script.name,
    ...script.matches,
    for (final exclude in script.excludes) '${t("Kecuali", "Except")}: $exclude',
    script.when,
    'API: ${script.grants.isEmpty ? "none" : script.grants.join(", ")}',
    '${t("Tidak didukung", "Unsupported")}: ${script.unsupported.isEmpty ? "—" : script.unsupported.join(", ")}',
    if (script.muted.isNotEmpty) '${t("Mati di", "Disabled on")}: ${script.muted.join(", ")}',
  ].join('\n');

  Future<void> _enable(UserScript script) async {
    final allow = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(t('Aktifkan script?', 'Enable script?')),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(_summary(script), textDirection: TextDirection.ltr),
          const SizedBox(height: 12),
          Text(t('Script dapat membaca, mengubah, atau mengirim isi halaman situs ini. Jangan masukkan kredensial. Hanya aktifkan sumber tepercaya.',
              'Scripts can read, change or transmit page content on these sites. Do not enter credentials. Enable only trusted code.')),
          ExpansionTile(title: Text(t('Lihat sumber', 'View source')),
              children: [SelectableText(script.source, textDirection: TextDirection.ltr)]),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(t('Batal', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(t('Aktifkan', 'Enable'))),
        ],
      ),
    );
    if (!mounted || allow != true) return;
    setState(() {
      script.muted.clear();
      script.enabled = true;
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('User Scripts')),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            t(
              'Khusus browser tautan. Mati saat diimpor, tanpa pembaruan otomatis. Perubahan diterapkan saat kembali.',
              'Link browser only. Disabled on import, no automatic updates. Changes apply on return.',
            ),
          ),
          OutlinedButton.icon(
            onPressed: _import,
            icon: const Icon(Icons.file_open_outlined),
            label: Text(t('Impor .user.js', 'Import .user.js')),
          ),
          for (final script in widget.scripts)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(_summary(script), textDirection: TextDirection.ltr),
                    Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Switch(
                          value: script.enabled && script.unsupported.isEmpty,
                          onChanged: script.unsupported.isNotEmpty
                              ? null
                              : (on) {
                                  if (on) {
                                    _enable(script);
                                  } else {
                                    setState(() => script.enabled = false);
                                  }
                                },
                        ),
                        TextButton(
                          child: Text(t('Lihat sumber', 'View source')),
                          onPressed: () => Navigator.push(
                            context,
                            MaterialPageRoute<void>(
                              builder: (_) => Scaffold(
                                appBar: AppBar(title: Text(script.name)),
                                body: SafeArea(
                                  child: SingleChildScrollView(
                                    padding: const EdgeInsets.all(16),
                                    child: SelectableText(
                                      script.source,
                                      textDirection: TextDirection.ltr,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: t('Hapus', 'Delete'),
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () => setState(() => widget.scripts.remove(script)),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    ),
  );
}
