/// Treat URLs and the rest of a credential-bearing entry as private.
/// Legacy header dumps aren't always quoted or confined to one line.
String redactLogForExport(String entry) {
  if (containsVpnSecret(entry)) return '[redacted]';
  var end = _credentialValue.firstMatch(entry)?.start ?? entry.length;
  final url = _urlOrQuery.firstMatch(entry);
  if (url != null && url.start < end) end = url.start;
  for (final match in _field.allMatches(entry)) {
    if (match.start >= end) break;
    final key = match.group(1)!;
    final String decoded;
    try {
      decoded = Uri.decodeComponent(key);
    } on FormatException {
      end = match.start;
      break;
    }
    final name = decoded.toLowerCase().replaceAll(_keySeparator, '');
    if (_isSensitive(name)) {
      end = match.start;
      break;
    }
  }
  return end == entry.length ? entry : '${entry.substring(0, end)}[redacted]';
}

final _vpnSecret = RegExp(
  r'\[Interface\]|(?:private|pre[-_ ]?shared)[-_ ]?key["\x27]?\s*[:=]|(?:wireguard|vpn)[_-]?config["\x27]?\s*[:=]',
  caseSensitive: false,
);

bool containsVpnSecret(String text) => _vpnSecret.hasMatch(text);

final _urlOrQuery = RegExp(
  r'''(?:\b[a-z][a-z0-9+.-]*(?::(?:\\?/){2}|%3a%2f%2f)|//|\?|%3f)[^\s<>"']+''',
  caseSensitive: false,
);
final _credentialValue = RegExp(
  r'\b(?:Bearer|Basic)\s+\S|-----BEGIN [A-Z ]*PRIVATE KEY-----',
  caseSensitive: false,
);
final _field = RegExp(
  r'''(?<![a-z0-9_.%-])((?:(?:access|refresh|api|session|client|proxy)\s+(?:token|key|secret|password|authorization))|(?:[a-z0-9_.-]|%[0-9a-f]{2})+)(?:\\?["'])?[ \t]*(?::|=|%3a|%3d)''',
  caseSensitive: false,
);
final _keySeparator = RegExp(r'[^a-z0-9]');

bool _isSensitive(String name) =>
    const {
      'auth',
      'authkey',
      'bearer',
      'credentials',
      'credential',
      'jwt',
      'login',
      'passwd',
      'pwd',
      'passphrase',
      'secret',
      'session',
      'sessionid',
      'sessionkey',
      'username',
      'cookies',
      'cookiejar',
      'headers',
      'requestheaders',
      'responseheaders',
      'playbackheaders',
      'accesskey',
      'accesskeyid',
      'clientsecret',
      'privatekey',
      'signature',
      'sig',
      'policy',
      'keypairid',
    }.contains(name) ||
    name.contains('authorization') ||
    name.contains('apikey') ||
    name.contains('credential') ||
    name.startsWith('xauth') ||
    name.endsWith('cookie') ||
    name.endsWith('token') ||
    name.endsWith('password') ||
    name.endsWith('secret') ||
    name.endsWith('secretkey') ||
    name.endsWith('privatekey') ||
    name.endsWith('presharedkey') ||
    name.endsWith('signature');
