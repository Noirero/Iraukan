import 'dart:convert';
import 'dart:io';

import 'browser_transfer.dart';
import 'ero_voice_file.dart';

/// Deliberately small metadata dialect: a literal HTTPS origin and an
/// exact path or a trailing wildcard. Never broaden an unsupported match.
class UserScript {
  UserScript._(this.source, this.name, this.matches, this.excludes, this.grants, this.when, this.unsupported);
  final String source, name, when;
  final List<String> matches, excludes, grants, unsupported;
  bool enabled = false;
  final muted = <String>{};
  static const limit = 256 * 1024;
  static const _apis = {'none', 'GM_addStyle', 'GM_info', 'GM.addStyle', 'GM.info'};
  static const _timings = {'document-start', 'document-end', 'document-idle'};

  static UserScript parse(String source) {
    if (source.length > limit || utf8.encode(source).length > limit || source.contains('\x00')) {
      throw const FormatException();
    }
    final lines = const LineSplitter().convert(source.trim());
    final end = lines.indexWhere((line) => line.trim() == '// ==/UserScript==');
    if (lines.isEmpty ||
        lines.first.trim() != '// ==UserScript==' ||
        end < 2 ||
        lines.skip(end + 1).join().trim().isEmpty) {
      throw const FormatException();
    }
    final fields = <String, List<String>>{};
    for (final line in lines.skip(1).take(end - 1)) {
      if (line.trim().isEmpty) continue;
      final field = RegExp(r'^//\s+@(\S+)(?:\s+(.+))?$').firstMatch(line.trim());
      if (field == null) throw const FormatException();
      (fields[field[1]!] ??= []).add(field[2]?.trim() ?? '');
    }
    final name = fields['name']?.singleOrNull;
    final matches = {...?fields['match'], ...?fields['include']}.toList();
    final excludes = {...?fields['exclude'], ...?fields['exclude-match']}.toList();
    final grants = fields['grant'] ?? [];
    final when = (fields['run-at'] ?? ['document-end']).singleOrNull;
    if (name == null ||
        name.isEmpty ||
        name.length > 120 ||
        matches.isEmpty ||
        matches.length + excludes.length > 32 ||
        grants.length > 32 ||
        grants.any((g) => !RegExp(r'^[a-zA-Z0-9_.$-]{1,96}$').hasMatch(g)) ||
        when == null ||
        !_timings.contains(when) ||
        RegExp(r'[\x00-\x1f\u202a-\u202e\u2066-\u2069]').hasMatch(name)) {
      throw const FormatException();
    }
    for (final match in [...matches, ...excludes]) {
      final uri = Uri.tryParse(match);
      if (uri == null ||
          match.length > 1024 ||
          !RegExp(r'^https://(?:[a-z0-9-]+\.)+[a-z][a-z0-9-]+/[^*?#\\\s]*\*?$').hasMatch(match) ||
          uri.host.endsWith('.local') ||
          uri.host.endsWith('.localhost') ||
          EroVoiceFile.accountHost(uri.host) ||
          uri.toString() != match) {
        throw const FormatException();
      }
    }
    final unsupported = [
      for (final api in grants)
        if (!_apis.contains(api)) api,
      for (final key in fields.keys)
        if (const {
          'require',
          'resource',
          'connect',
          'inject-into',
        }.contains(key))
          '@$key',
    ];
    return UserScript._(source, name, matches, excludes, grants, when, unsupported);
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

  Iterable<Map<String, String>> rules() sync* {
    if (!enabled || unsupported.isNotEmpty) return;
    for (final host in hosts.where((host) => !muted.contains(host))) {
      List<String> paths(List<String> patterns) => patterns
          .where((m) => Uri.parse(m).host == host)
          .map((m) => Uri.parse(m).path)
          .toList();
      // Keep the imported source a string until the frame/path guard passes.
      // The page CSP may refuse compilation. No privileged JS/native bridge.
      yield {
        'host': host,
        'code':
            '''
(() => {
  const allowed = () => {
    if (window !== top || location.origin !== "https://$host") return false;
    const path = location.pathname;
    const covers = p => p.endsWith("*") ? path.startsWith(p.slice(0,-1)) : path === p;
    return ${jsonEncode(paths(matches))}.some(covers) && !${jsonEncode(paths(excludes))}.some(covers);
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
      const info = Object.freeze({script:{name:${jsonEncode(name)}}});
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

  Map<String, Object> toJson() => {'source': source, 'enabled': enabled, 'muted': muted.toList()};

  static List<UserScript> restore(String raw) => [
    for (final data in (jsonDecode(raw) as List).take(12))
      parse(data['source'] as String)
        ..enabled = data['enabled'] == true
        ..muted.addAll((data['muted'] as List).cast<String>()),
  ];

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
