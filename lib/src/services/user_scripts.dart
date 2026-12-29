import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'browser_transfer.dart';
import 'script_pattern.dart';
import 'script_runtime.dart';

class ScriptProblem extends FormatException {
  const ScriptProblem(this.id, String en, [this.line]) : super(en);
  final String id;
  final int? line;

  String explain(bool indonesian) {
    final prefix = line == null ? '' : '${indonesian ? "Baris" : "Line"} $line: ';
    return '$prefix${indonesian ? id : message}';
  }
}

class ScriptLibrary {
  ScriptLibrary(this.text) : digest = sha256.convert(utf8.encode(text)).toString();
  final String text, digest;
  int get bytes => utf8.encode(text).length;
  Map<String, String> toJson() => {'text': text, 'sha256': digest};
}

class UserScript {
  UserScript._(this.source, this.bytes, this.name, this.namespace, this.version, this.description,
      this.matches, this.excludes, this.grants, this.when, this.unsupported, this.skipped,
      this.updateUrl, this.downloadUrl, this.origin, this.updated,
      {this.restoreProblem, this.requires = const [], this.connect = const [], this.unsafeExclude = false});
  final String source, name, namespace, version, description, when;
  final int bytes;
  final String? updateUrl, downloadUrl;
  final Uri? origin;
  final DateTime? updated;
  final List<ScriptPattern> matches, excludes;
  final List<String> grants, unsupported, requires, connect;
  final bool unsafeExclude;
  final List<ScriptProblem> skipped;
  final ScriptProblem? restoreProblem;
  bool enabled = false;
  String? lastError;
  final muted = <String>{};
  final selected = <String>{};
  final libraries = <String, ScriptLibrary>{};
  late final String key = sha256.convert(utf8.encode(source)).toString();
  int get size => libraries.values.fold(bytes, (size, lib) => size + lib.bytes);
  bool get needsSites => matches.any((p) => p.domain.contains('*'));
  bool get canEnable => restoreProblem == null && matches.isNotEmpty && unsupported.isEmpty && !unsafeExclude;
  bool get ready => canEnable && requires.every(libraries.containsKey) && hosts.isNotEmpty;
  bool get limited => needsSites || skipped.isNotEmpty || grants.any((g) => !_basic.contains(g));
  static const limit = 1024 * 1024;
  static const totalLimit = 3 * limit;
  static const maxCount = 12;
  static const tooLarge = ScriptProblem('Ukuran melebihi 1 MiB per script.', 'Script exceeds 1 MiB.');
  static const _basic = {'none', 'GM_addStyle', 'GM_info', 'GM.addStyle', 'GM.info'};
  static const _apis = {..._basic, 'GM_getValue', 'GM_setValue', 'GM_deleteValue', 'GM_listValues',
    'GM.getValue', 'GM.setValue', 'GM.deleteValue', 'GM.listValues', 'GM_openInTab', 'GM.openInTab',
    'GM_setClipboard', 'GM.setClipboard', 'GM_registerMenuCommand', 'GM.registerMenuCommand',
    'GM_unregisterMenuCommand', 'GM.unregisterMenuCommand', 'window.onurlchange', 'unsafeWindow',
    'GM_xmlhttpRequest', 'GM.xmlHttpRequest'};
  static const _timings = {'document-start', 'document-end', 'document-idle'};

  void checkInstall(List<UserScript> scripts, {UserScript? replacing}) {
    final others = scripts.where((s) => s != replacing);
    if (others.any((s) => s.source == source || (s.name == name && s.namespace == namespace))) {
      throw const ScriptProblem('Script dengan @name dan @namespace ini sudah ada. Buka Ubah atau Perbarui.',
          'This @name and @namespace are already installed. Use Edit or Update.');
    }
    if (others.length >= maxCount || others.fold(size, (n, s) => n + s.size) > totalLimit) {
      throw const ScriptProblem('Batas WebView: 12 script dan total 3 MiB. Hapus satu script dahulu.',
          'WebView budget: 12 scripts and 3 MiB total. Remove a script first.');
    }
  }

  static UserScript parse(String source, {Uri? origin, DateTime? updated, bool allowInspection = false}) {
    if (source.length > limit) throw tooLarge;
    final bytes = utf8.encode(source).length;
    if (bytes > limit) throw tooLarge;
    if (source.contains('\x00')) {
      throw const ScriptProblem('Gunakan teks UTF-8 tanpa karakter NUL.', 'Use UTF-8 text without NUL characters.');
    }
    final fields = <String, String>{};
    final matches = <String, ScriptPattern>{}, excludes = <String, ScriptPattern>{};
    final grants = <String>{}, unsupported = <String>{}, connect = <String>{};
    final requires = <String>[];
    final skipped = <ScriptProblem>[];
    var unsafeExclude = false, skippedSite = false, expressions = 0;
    var started = false, ended = false, body = false, number = 0;
    final field = RegExp(r'^//\s*@(\S+)(?:\s+(.+))?$');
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
        if (line.startsWith('//') && !line.substring(2).trimLeft().startsWith('@')) continue;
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
        final rule = ScriptPattern.parse(value, regex: key == 'include' || key == 'exclude',
            include: key == 'include');
        if (rule == null || (rule.expression != null && ++expressions > 8)) {
          final label = value.length > 1024 ? '${value.substring(0, 120)}…' : value;
          final regex = value.startsWith('/');
          final suffixOnly = RegExp(r'^(?:https|\*)://\*\.[a-zA-Z0-9-]+/').hasMatch(value);
          final issue = ScriptProblem(
              '@$key "$label": ${regex ? "aturan rumit atau lebih dari 8 regex" : suffixOnly
                  ? "pola terlalu luas, perlu nama situs seperti *.example.org" : "gunakan situs HTTPS publik selain akun"}. '
              '${exclude ? "Batas halaman tidak dapat dijamin. Script tetap mati." : "Halaman ini tidak memberi izin."}',
              '@$key "$label": ${regex ? "complex expression or more than 8 regexes" : suffixOnly
                  ? "pattern too broad, use a site name such as *.example.org" : "use a public non-account HTTPS site"}. '
              '${exclude ? "Cannot enforce this exception. Script stays disabled." : "This rule grants no access."}',
              number);
          if (skipped.length >= 32) throw issue;
          unsafeExclude |= exclude;
          skippedSite |= !exclude && value.isNotEmpty;
          skipped.add(issue);
          continue;
        }
        (exclude ? excludes : matches)[value] = rule;
        if (matches.length + excludes.length > 128) {
          throw ScriptProblem('Maksimal 128 pola domain dan jalur.', 'At most 128 URL patterns.', number);
        }
      } else if (key == 'grant') {
        if (!RegExp(r'^[a-zA-Z0-9_.$-]{1,96}$').hasMatch(value) || grants.length >= 64) {
          throw ScriptProblem('@grant tidak valid atau lebih dari 64 API.', 'Invalid @grant or over 64 APIs.', number);
        }
        grants.add(value);
        if (!_apis.contains(value)) unsupported.add(value);
      } else if (key == 'connect') {
        if (ScriptPattern.site(value.toLowerCase()) && connect.length < 16) {
          connect.add(value.toLowerCase());
        } else if (value != 'self') {
          if (skipped.length >= 32) throw ScriptProblem('@connect terlalu banyak.', 'Too many @connect rules.', number);
          skipped.add(ScriptProblem('@connect: hanya nama situs persis. Akses lain ditolak.',
              '@connect: exact sites only. Other requests are denied.', number));
        }
      } else if (key == 'require') {
        final url = Uri.tryParse(value);
        if (requires.length >= 8 || value.length > 2048) {
          throw ScriptProblem('Maksimal 8 pustaka dan 2048 karakter per URL.',
              'Up to 8 libraries and 2048 characters per URL.', number);
        }
        requires.add(value);
        if (url == null || url.scheme != 'https' || !ScriptPattern.site(url.host) || url.hasPort ||
            url.userInfo.isNotEmpty || url.hasFragment || value.contains(r'\') || requires.toSet().length != requires.length ||
            (url.hasQuery && !RegExp(r'^(?:v|ver|version|updated)=[0-9.]{1,32}$').hasMatch(url.query))) {
          unsupported.add('@require');
        }
      } else if (const {'resource', 'inject-into', 'sandbox'}.contains(key)) {
        unsupported.add('@$key');
      } else if (const {'name', 'namespace', 'description', 'version', 'run-at', 'updateURL', 'downloadURL'}.contains(key)) {
        if (key == 'run-at' && fields.containsKey(key)) {
          if (fields[key] != value) unsupported.add('@run-at ×2');
          continue;
        }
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
    if (matches.isEmpty && !(allowInspection && skippedSite)) {
      if (skipped.isNotEmpty) throw skipped.first;
      throw const ScriptProblem('Tambahkan @match atau @include.', 'Add @match or @include.');
    }
    return UserScript._(source, bytes, fields['name']!, fields['namespace'] ?? '', fields['version'] ?? '',
        fields['description'] ?? '', matches.values.toList(), excludes.values.toList(), grants.toList(),
        fields['run-at'] ?? 'document-end', unsupported.toList(), skipped, fields['updateURL'],
        fields['downloadURL'], origin, updated, requires: requires, connect: connect.toList(),
        unsafeExclude: unsafeExclude);
  }

  bool acceptsSite(String host) => ScriptPattern.site(host) && matches.any((m) => m.accepts(host));
  Set<String> get hosts => {
    for (final m in matches) if (!m.domain.contains('*')) m.domain,
    ...selected.where(acceptsSite),
  };

  bool active(Uri page) {
    if (!enabled || !ready || muted.contains(page.host) || page.hasPort || page.toString().length > 4096 ||
        page.scheme != 'https' || page.userInfo.isNotEmpty || !hosts.contains(page.host)) {
      return false;
    }
    return matches.any((m) => m.covers(page)) && !excludes.any((m) => m.covers(page));
  }

  Iterable<Map<String, Object>> rules({bool indonesian = false}) sync* {
    if (!enabled || !ready) return;
    final allowedHosts = hosts.where((host) => !muted.contains(host)).toList();
    if (allowedHosts.isNotEmpty) {
      yield {'hosts': allowedHosts, 'key': key, 'code': scriptRuntime({
        'key': key, 'id': indonesian, 'sites': allowedHosts, 'matches': matches, 'excludes': excludes,
        'connect': connect, 'grants': grants, 'when': when,
        'info': {'name': name, 'namespace': namespace, 'version': version, 'description': description},
        'storage': sha256.convert(utf8.encode(jsonEncode([namespace, name]))).toString(),
        'code': [for (final url in requires) libraries[url]!.text, source].join('\n;\n'),
      })};
    }
  }

  Map<String, Object> toJson() => {
    'source': source, 'enabled': enabled, 'muted': muted.toList(),
    'selected': selected.toList(), 'libraries': libraries, if (lastError != null) 'error': lastError!,
    if (origin != null) 'origin': origin.toString(),
    if (updated != null) 'updated': updated!.toUtc().toIso8601String(),
  };

  // Manual exchange only. Do not transfer origins, libraries, errors or an
  // activation decision. A settings-only row must match exact local bytes.
  static String exportList(List<UserScript> scripts, {required bool code}) => jsonEncode({
    'format': 'hiraukan-scripts-1',
    'scripts': [for (final s in scripts) {
      'name': s.name, 'version': s.version, 'sha256': s.key, 'enabled': s.enabled,
      'sites': s.selected.toList(), 'muted': s.muted.toList(),
      if (code) 'source': s.source,
    }],
  });

  static List<UserScript> importList(String raw, List<UserScript> installed) {
    final data = jsonDecode(raw);
    if (data is! Map || data['format'] != 'hiraukan-scripts-1' || data['scripts'] is! List ||
        (data['scripts'] as List).length > maxCount) {
      throw const FormatException();
    }
    final next = [...installed];
    final seen = <String>{};
    for (final row in data['scripts']) {
      if (row is! Map || row['sha256'] is! String || !seen.add(row['sha256'])) throw const FormatException();
      final old = installed.where((s) => s.key == row['sha256']).firstOrNull;
      if (old == null && row['source'] is! String) {
        throw const ScriptProblem('Daftar tanpa kode perlu versi script yang sama. Impor sumbernya dahulu.',
            'Settings only: import the same versions of the scripts first.');
      }
      final script = parse(old?.source ?? row['source'], origin: old?.origin, updated: old?.updated, allowInspection: true);
      if (script.key != row['sha256']) throw const FormatException();
      if (old != null) script.libraries.addAll(old.libraries);
      for (final key in ['sites', 'muted']) {
        final sites = row[key];
        if (sites is! List || sites.length > (key == 'sites' ? 32 : 160)) throw const FormatException();
        for (final host in sites) {
          if (host is! String || !script.acceptsSite(host)) throw const FormatException();
          (key == 'sites' ? script.selected : script.muted).add(host);
        }
      }
      script.checkInstall(next, replacing: old);
      if (old == null) {
        next.add(script);
      } else {
        next[next.indexOf(old)] = script;
      }
    }
    return next;
  }

  static List<UserScript> restore(String raw) {
    final scripts = <UserScript>[];
    for (final data in (jsonDecode(raw) as List).take(maxCount)) {
      final source = data['source'] as String;
      final origin = data['origin'] == null ? null : Uri.tryParse(data['origin']);
      final updated = DateTime.tryParse(data['updated'] ?? '');
      UserScript script;
      try {
        script = parse(source, origin: origin, updated: updated, allowInspection: true);
        script.selected.addAll((data['selected'] as List? ?? []).whereType<String>().where(script.acceptsSite).take(32));
        for (final url in script.requires) {
          final saved = data['libraries']?[url];
          if (saved is! Map || saved['text'] is! String) continue;
          final lib = ScriptLibrary(saved['text']);
          if (lib.digest == saved['sha256'] && lib.bytes <= limit) script.libraries[url] = lib;
        }
        if (const {'run', 'api', 'limit', 'hang'}.contains(data['error'])) script.lastError = data['error'];
        // Old builds ignored some positive rules. Never activate newly
        // understood sites or APIs on upgrade without a fresh review.
        final legacy = !data.containsKey('selected');
        script.enabled = data['enabled'] == true && script.ready && (!legacy || (!script.limited &&
            script.matches.every((m) => RegExp(r'^https://[a-z0-9.-]+/[^*?#\\\s]*\*?$').hasMatch(m.raw))));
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
    await _pending;
    final file = await _store();
    return await file.exists() ? restore(await file.readAsString()) : [];
  }

  static Future<void> _pending = Future.value();
  static Future<void> save(List<UserScript> scripts) {
    final text = jsonEncode(scripts);
    final write = _pending.then((_) => _write(text));
    _pending = write.catchError((Object _) {}); // The caller still receives the original error.
    return write;
  }

  static Future<void> _write(String text) async {
    final file = await _store();
    final temp = await File('${file.path}.new').writeAsString(text, flush: true);
    await temp.rename(file.path);
  }
}
