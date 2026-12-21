import 'dart:convert';
import 'dart:io';

import 'browser_transfer.dart';
import 'ero_voice_file.dart';

class ScriptProblem extends FormatException {
  const ScriptProblem(this.id, String en, [this.line]) : super(en);
  final String id;
  final int? line;

  String explain(bool indonesian) {
    final prefix = line == null ? '' : '${indonesian ? "Baris" : "Line"} $line: ';
    return '$prefix${indonesian ? id : message}';
  }
}

/// Deliberately small metadata dialect: a literal HTTPS origin and an
/// exact path or a trailing wildcard. Never broaden an unsupported match.
class UserScript {
  UserScript._(this.source, this.bytes, this.name, this.namespace, this.version, this.description,
      this.matches, this.excludes, this.grants, this.when, this.unsupported, this.skipped,
      this.updateUrl, this.downloadUrl, this.origin, this.updated, {this.restoreProblem});
  final String source, name, namespace, version, description, when;
  final int bytes;
  final String? updateUrl, downloadUrl;
  final Uri? origin;
  final DateTime? updated;
  final List<String> matches, excludes, grants, unsupported;
  final List<ScriptProblem> skipped;
  final ScriptProblem? restoreProblem;
  bool enabled = false;
  final muted = <String>{};
  static const limit = 1024 * 1024;
  static const totalLimit = 3 * limit;
  static const maxCount = 12;
  static const tooLarge = ScriptProblem('Ukuran melebihi 1 MiB per script.', 'Script exceeds 1 MiB.');
  static const _apis = {'none', 'GM_addStyle', 'GM_info', 'GM.addStyle', 'GM.info'};
  static const _timings = {'document-start', 'document-end', 'document-idle'};

  void checkInstall(List<UserScript> scripts, {UserScript? replacing}) {
    final others = scripts.where((s) => s != replacing);
    if (others.any((s) => s.source == source || (s.name == name && s.namespace == namespace))) {
      throw const ScriptProblem('Script dengan @name dan @namespace ini sudah ada. Buka Ubah atau Perbarui.',
          'This @name and @namespace are already installed. Use Edit or Update.');
    }
    if (others.length >= maxCount || others.fold(bytes, (n, s) => n + s.bytes) > totalLimit) {
      throw const ScriptProblem('Batas WebView: 12 script dan total 3 MiB. Hapus satu script dahulu.',
          'WebView budget: 12 scripts and 3 MiB total. Remove a script first.');
    }
  }

  static UserScript parse(String source, {Uri? origin, DateTime? updated}) {
    if (source.length > limit) throw tooLarge;
    final bytes = utf8.encode(source).length;
    if (bytes > limit) throw tooLarge;
    if (source.contains('\x00')) {
      throw const ScriptProblem('Gunakan teks UTF-8 tanpa karakter NUL.', 'Use UTF-8 text without NUL characters.');
    }
    final fields = <String, String>{};
    final matches = <String>{}, excludes = <String>{}, grants = <String>{}, unsupported = <String>{};
    final skipped = <ScriptProblem>[];
    var started = false, ended = false, body = false, number = 0;
    final field = RegExp(r'^//\s*@(\S+)(?:\s+(.+))?$');
    final pattern = RegExp(r'^https://(?:[a-z0-9-]+\.)+[a-z][a-z0-9-]+/[^*?#\\\s]*\*?$');
    for (final raw in LineSplitter.split(source)) {
      number++;
      final line = raw.trim();
      if (line.isEmpty) continue;
      if (!started) {
        if (!RegExp(r'^//\s*==UserScript==$').hasMatch(line)) {
          throw ScriptProblem('Harus diawali // ==UserScript==.', 'Expected // ==UserScript==.', number);
        }
        started = true;
        continue;
      }
      if (ended) {
        body = true;
        break;
      }
      if (RegExp(r'^//\s*==/UserScript==$').hasMatch(line)) {
        ended = true;
        continue;
      }
      final item = field.firstMatch(line);
      if (item == null) {
        if (line.startsWith('//') && !line.contains('@')) continue;
        throw ScriptProblem('Gunakan // @field nilai.', 'Use // @field value.', number);
      }
      final key = item[1]!;
      final value = item[2]?.trim() ?? '';
      if (key.length > 64 || RegExp(r'[\x00-\x1f\u202a-\u202e\u2066-\u2069]').hasMatch('$key$value')) {
        throw ScriptProblem('Metadata berisi karakter kontrol atau kunci terlalu panjang.',
            'Control character or oversized metadata key.', number);
      }
      if (const {'match', 'include', 'exclude', 'exclude-match'}.contains(key)) {
        final exclude = key.startsWith('exclude');
        final uri = Uri.tryParse(value);
        if (uri == null || value.length > 1024 || !pattern.hasMatch(value) || uri.host.length > 253 ||
            uri.host.split('.').any((s) => s.length > 63 || s.startsWith('-') || s.endsWith('-')) ||
            uri.host.endsWith('.local') || uri.host.endsWith('.localhost') ||
            EroVoiceFile.accountHost(uri.host) || uri.toString() != value) {
          final shown = value.split(RegExp(r'[?#]')).first;
          final label = shown.length > 120 ? '${shown.substring(0, 120)}…' : shown;
          final issue = ScriptProblem(
              '@$key "$label": gunakan domain HTTPS persis selain akun, * hanya di akhir jalur. Ubah atau hapus pola ini.',
              '@$key "$label": use a literal non-account HTTPS host, * only at the path end. Edit or remove this pattern.',
              number);
          // Ignoring an exclusion would silently broaden access.
          if (exclude || skipped.length >= 32) throw issue;
          skipped.add(issue);
          continue;
        }
        (exclude ? excludes : matches).add(value);
        if (matches.length + excludes.length > 128) {
          throw ScriptProblem('Maksimal 128 pola domain dan jalur.', 'At most 128 URL patterns.', number);
        }
      } else if (key == 'grant') {
        if (!RegExp(r'^[a-zA-Z0-9_.$-]{1,96}$').hasMatch(value) || grants.length >= 64) {
          throw ScriptProblem('@grant tidak valid atau lebih dari 64 API.', 'Invalid @grant or over 64 APIs.', number);
        }
        grants.add(value);
        if (!_apis.contains(value)) unsupported.add(value);
      } else if (const {'require', 'resource', 'connect', 'inject-into'}.contains(key)) {
        unsupported.add('@$key');
      } else if (const {'name', 'namespace', 'description', 'version', 'run-at', 'updateURL', 'downloadURL'}.contains(key)) {
        if (fields.containsKey(key)) throw ScriptProblem('@$key ganda.', 'Duplicate @$key.', number);
        if ((key == 'name' && (value.isEmpty || value.length > 120)) || value.length > 2048) {
          throw ScriptProblem('@$key kosong atau terlalu panjang.', 'Empty or oversized @$key.', number);
        }
        if (key == 'run-at' && !_timings.contains(value)) {
          throw ScriptProblem('@run-at: pilih document-start, document-end, atau document-idle.',
              '@run-at: choose document-start, document-end or document-idle.', number);
        }
        fields[key] = value;
      }
    }
    if (!started) throw const ScriptProblem('Script kosong.', 'Empty script.');
    if (!ended) throw const ScriptProblem('Penutup // ==/UserScript== tidak ada.', 'Missing // ==/UserScript==.');
    if (!body) throw const ScriptProblem('Tidak ada kode setelah metadata.', 'No code after metadata.');
    if (!fields.containsKey('name')) throw const ScriptProblem('Tambahkan @name.', 'Add @name.');
    if (matches.isEmpty) {
      if (skipped.isNotEmpty) throw skipped.first;
      throw const ScriptProblem('Tambahkan @match atau @include.', 'Add @match or @include.');
    }
    return UserScript._(source, bytes, fields['name']!, fields['namespace'] ?? '', fields['version'] ?? '',
        fields['description'] ?? '', matches.toList(), excludes.toList(), grants.toList(),
        fields['run-at'] ?? 'document-end', unsupported.toList(), skipped, fields['updateURL'],
        fields['downloadURL'], origin, updated);
  }

  Iterable<String> get hosts => matches.map((m) => Uri.parse(m).host).toSet();

  bool active(Uri page) {
    if (!enabled || unsupported.isNotEmpty || muted.contains(page.host) ||
        page.scheme != 'https' || page.userInfo.isNotEmpty || !hosts.contains(page.host)) {
      return false;
    }
    final url = '${page.origin}${page.path}';
    bool covers(String match) =>
        match.endsWith('*') ? url.startsWith(match.substring(0, match.length - 1)) : url == match;
    return matches.any(covers) && !excludes.any(covers);
  }

  Iterable<Map<String, Object>> rules() sync* {
    if (!enabled || unsupported.isNotEmpty) return;
    final allowedHosts = hosts.where((host) => !muted.contains(host)).toList();
    if (allowedHosts.isNotEmpty) {
      // One copy per script across the platform channel, even for many sites.
      // Keep the imported source a string until the frame/path guard passes.
      // The page CSP may refuse compilation. No privileged JS/native bridge.
      yield {
        'hosts': allowedHosts,
        'code':
            '''
(() => {
  const allowed = () => {
    if (window !== top || !${jsonEncode(allowedHosts.map((h) => 'https://$h').toList())}.includes(location.origin)) return false;
    const path = location.origin + location.pathname;
    const covers = p => p.endsWith("*") ? path.startsWith(p.slice(0,-1)) : path === p;
    return ${jsonEncode(matches)}.some(covers) && !${jsonEncode(excludes)}.some(covers);
  };
  if (!allowed()) return;
  const compile = Function;
  const run = () => {
    try {
      if (!allowed()) return;
      const style = css => {
        const node = document.createElement("style");
        node.textContent = css;
        const add = () => (document.head || document.documentElement).appendChild(node);
        if (document.documentElement) add();
        else document.addEventListener("DOMContentLoaded",add,{once:true});
        return node;
      };
      const info = Object.freeze({script:${jsonEncode({'name': name, 'namespace': namespace, 'version': version, 'description': description})}});
      const GM = Object.freeze({
        ${grants.contains('GM.addStyle') ? 'addStyle: async css => style(css),' : ''}
        ${grants.contains('GM.info') ? 'info,' : ''}
      });
      const script = new compile("GM","GM_addStyle","GM_info",${jsonEncode(source)});
      Promise.resolve(script(GM,${grants.contains('GM_addStyle') ? 'style' : 'undefined'},
        ${grants.contains('GM_info') ? 'info' : 'undefined'})).catch(() => {});
    } catch (_) {}
  };
  ${switch (when) {
              'document-start' => 'run();',
              'document-end' => 'document.addEventListener("DOMContentLoaded",run,{once:true});',
              _ => 'window.addEventListener("load",() => setTimeout(run,0),{once:true});',
            }}
})();
''',
      };
    }
  }

  Map<String, Object> toJson() => {
    'source': source, 'enabled': enabled, 'muted': muted.toList(),
    if (origin != null) 'origin': origin.toString(),
    if (updated != null) 'updated': updated!.toUtc().toIso8601String(),
  };

  static List<UserScript> restore(String raw) {
    final scripts = <UserScript>[];
    for (final data in (jsonDecode(raw) as List).take(maxCount)) {
      final source = data['source'] as String;
      final origin = data['origin'] == null ? null : Uri.tryParse(data['origin']);
      final updated = DateTime.tryParse(data['updated'] ?? '');
      UserScript script;
      try {
        script = parse(source, origin: origin, updated: updated)..enabled = data['enabled'] == true;
      } on ScriptProblem catch (problem) {
        // Older builds ignored some metadata. Keep the source editable with
        // no allowed origins until a corrected version passes normal review.
        script = UserScript._(source, utf8.encode(source).length, '', '', '', '',
            const [], const [], const [], '', const [], const [], null, null, origin, updated,
            restoreProblem: problem);
      }
      script.muted.addAll((data['muted'] as List).cast<String>());
      scripts.add(script);
    }
    return scripts;
  }

  static Future<File> _store() async {
    final dir = await downloadTools.invokeMethod<String>('scriptsDirectory');
    if (dir == null) throw const FileSystemException();
    return File('$dir/download-scripts.json');
  }

  static Future<List<UserScript>> load() async {
    if (!Platform.isAndroid) return [];
    final file = await _store();
    return await file.exists() ? restore(await file.readAsString()) : [];
  }

  static Future<void> save(List<UserScript> scripts) async {
    final file = await _store();
    final temp = await File('${file.path}.new').writeAsString(jsonEncode(scripts), flush: true);
    await temp.rename(file.path);
  }
}
