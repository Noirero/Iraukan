import 'ero_voice_file.dart';

/// The platform receives exact HTTPS origins only. A wildcard here is a
/// constraint on a user's selection, never an Android origin permission.
class ScriptPattern {
  ScriptPattern._(this.raw, this.domain, this.parts, this.expression);
  final String raw, domain;
  final List<String> parts;
  final RegExp? expression;

  static bool site(String host) => host.length <= 253 &&
      RegExp(r'^(?:[a-z0-9-]+\.)+[a-z][a-z0-9-]+$').hasMatch(host) &&
      host.split('.').every((s) => s.length <= 63 && !s.startsWith('-') && !s.endsWith('-')) &&
      !host.endsWith('.local') && !host.endsWith('.localhost') && !EroVoiceFile.accountHost(host);

  static ScriptPattern? parse(String value, {required bool regex, required bool include}) {
    if (value.isEmpty || value.length > 1024 || RegExp(r'\s').hasMatch(value)) return null;
    if (regex && value.startsWith('/')) {
      final expression = _bounded(value);
      return expression == null ? null : ScriptPattern._(value, '*', const [], expression);
    }
    var glob = value == '*' || value == '<all_urls>' ? '*://*/*' : value;
    // Narrow an include such as *example.org/files/* to the domain and
    // its subdomains. Never narrow an exclusion.
    if (include && RegExp(r'^\*[a-zA-Z0-9]').hasMatch(glob)) glob = '*://*.${glob.substring(1)}';
    final match = RegExp(r'^(?:https|\*)://([^/]+)(/[^\\#]*)$').firstMatch(glob);
    if (match == null) return null;
    final host = match[1]!.toLowerCase();
    if (host != '*' && !site(host.startsWith('*.') ? host.substring(2) : host)) return null;
    final parts = match[2]!.split('*');
    if (parts.length > 17) return null;
    return ScriptPattern._(value, host, parts, null);
  }

  bool accepts(String host) => domain == '*' || domain == host ||
      (domain.startsWith('*.') && (host == domain.substring(2) || host.endsWith(domain.substring(1))));

  bool covers(Uri page) {
    if (!accepts(page.host)) return false;
    if (expression != null) return expression!.hasMatch(page.toString());
    final path = (page.path.isEmpty ? '/' : page.path) +
        (raw.contains('?') && page.hasQuery ? '?${page.query}' : '');
    if (parts.length == 1) return path == parts.first;
    if (!path.startsWith(parts.first) || !path.endsWith(parts.last)) return false;
    var offset = parts.first.length;
    for (var i = 1; i < parts.length - 1; i++) {
      final at = path.indexOf(parts[i], offset);
      if (at < 0) return false;
      offset = at + parts[i].length;
    }
    return offset <= path.length - parts.last.length;
  }

  Map<String, Object> toJson() => expression == null
      ? {'domain': domain, 'parts': parts, 'query': raw.contains('?')}
      : {'regex': expression!.pattern, 'flags': expression!.isCaseSensitive ? '' : 'i'};

  // Validate a small grammar before constructing a Dart or WebView RegExp.
  // An anchored scheme, optional host prefix and bounded fixed alternatives
  // (including fixed negative lookahead). No user-defined quantifiers,
  // backreferences, or repeated groups. At most one variable scan per branch
  // before an unconditional trailing wildcard.
  static RegExp? _bounded(String raw) {
    if (raw.length < 6) return null;
    final insensitive = raw.endsWith('/i');
    if (!insensitive && !raw.endsWith('/')) return null;
    final pattern = raw.substring(1, raw.length - (insensitive ? 2 : 1));
    var rest = pattern;
    const prefixes = [r'^https?:\/\/', r'^(https?:\/\/)', r'^https:\/\/', '^https?://', '^https://'];
    final prefix = prefixes.where(rest.startsWith).firstOrNull;
    if (prefix == null) return null;
    rest = rest.substring(prefix.length);
    for (final host in [r'([^\/]+\.)?', r'([a-z0-9]+\.)*', r'(?:[a-z0-9-]+\.)*']) {
      if (rest.startsWith(host)) {
        rest = rest.substring(host.length);
        break;
      }
    }
    for (final suffix in [r'(\/.*)', r'.*$', '.*']) {
      if (rest.endsWith(suffix)) {
        rest = rest.substring(0, rest.length - suffix.length);
        break;
      }
    }
    // Bound the product of adjacent choices, not just the number of '|'.
    var at = 0;
    (int, int) group(int depth, bool lookahead) {
      if (depth > 6) throw const FormatException();
      var choices = 0, paths = 1, scans = 0, maxScans = 0;
      while (at < rest.length && rest[at] != ')') {
        final char = rest[at++];
        if (char == '(') {
          final negative = rest.startsWith('?!', at);
          if (negative || rest.startsWith('?:', at)) at += 2;
          final child = group(depth + 1, lookahead || negative);
          if (at == rest.length || rest[at++] != ')') throw const FormatException();
          paths *= child.$1;
          scans += child.$2;
        } else if (char == '|') {
          if (depth == 0) throw const FormatException();
          choices += paths;
          paths = 1;
          if (scans > maxScans) maxScans = scans;
          scans = 0;
        } else if (char == r'\') {
          if (at == rest.length || !r'./?+*-:()$^|[]\'.contains(rest[at++])) throw const FormatException();
        } else if (char == '.' && rest.startsWith('*', at)) {
          if (lookahead) throw const FormatException();
          at++;
          scans++;
        } else if (r'*+?[]{}^'.contains(char)) {
          throw const FormatException();
        }
        if (scans > 1 || paths + choices > 128) throw const FormatException();
      }
      return (paths + choices, scans > maxScans ? scans : maxScans);
    }

    try {
      group(0, false);
      if (at != rest.length) return null;
      return RegExp(pattern, caseSensitive: !insensitive);
    } on FormatException {
      return null;
    }
  }
}
