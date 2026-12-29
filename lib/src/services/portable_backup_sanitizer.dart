import 'dart:convert';
import 'log_export_redactor.dart';

class PortableBackupSanitizer {
  const PortableBackupSanitizer();

  static const Set<String> _sensitiveMapKeys = <String>{
    'authorization',
    'proxyauthorization',
    'cookie',
    'setcookie',
    'auth',
    'bearer',
    'username',
    'login',
    'token',
    'accesstoken',
    'refreshtoken',
    'apikey',
    'xapikey',
    'accesskey',
    'accesskeyid',
    'password',
    'pin',
    'pinhash',
    'secret',
    'secretkey',
    'privatekey',
    'presharedkey',
    'wireguardconfig',
    'vpnconfig',
    'clientsecret',
    'credential',
    'credentials',
    'session',
    'sessionid',
    'sessionkey',
    'sessiontoken',
    'jwt',
  };

  Map<String, dynamic> sanitizeHistory(Map<String, dynamic> row) {
    final clean = sanitizeMap(row);
    // History stores these snapshots as JSON strings in schema v1.
    for (final key in ['work_json', 'last_track_json']) {
      final raw = row[key];
      if (raw == null) continue;
      final snapshot = jsonDecode(raw as String) as Map<String, dynamic>;
      clean[key] = jsonEncode(sanitizeMap(snapshot));
    }
    return clean;
  }

  Map<String, dynamic> sanitizeMap(Map<String, dynamic> source) {
    final result = <String, dynamic>{};
    for (final entry in source.entries) {
      if (_isSensitiveMapKey(entry.key)) continue;
      final key = _normalizeKey(entry.key);
      if (key == 'playbackheaders') {
        final headers = entry.value;
        if (headers is Map) {
          result[entry.key] = <String, dynamic>{
            for (final header in headers.entries)
              if (const {
                    'referer',
                    'origin',
                    'useragent',
                  }.contains(_normalizeKey(header.key.toString())) &&
                  header.value is String)
                header.key.toString(): sanitizeValue(header.value),
          };
        }
      } else if (key.endsWith('url') && entry.value is String) {
        result[entry.key] = _sanitizeUrl(entry.value as String, relative: true);
      } else {
        result[entry.key] = sanitizeValue(entry.value);
      }
    }
    return result;
  }

  dynamic sanitizeValue(dynamic value) {
    if (value is Map) {
      return sanitizeMap(Map<String, dynamic>.from(value));
    }
    if (value is List) {
      return value.map(sanitizeValue).toList(growable: false);
    }
    if (value is String) {
      return _sanitizeUrl(value);
    }
    return value;
  }

  bool _isSensitiveMapKey(String key) {
    final normalized = _normalizeKey(key);
    return _sensitiveMapKeys.contains(normalized) ||
        normalized.endsWith('lockpin') ||
        normalized.endsWith('pinhash') ||
        normalized.contains('cookie') ||
        normalized.endsWith('vpnconfig') ||
        normalized.endsWith('wireguardconfig') ||
        normalized.endsWith('token') ||
        normalized.contains('authorization') ||
        normalized.contains('apikey') ||
        normalized.contains('credential') ||
        normalized.endsWith('accesskey') ||
        normalized.endsWith('accesskeyid') ||
        normalized.endsWith('password') ||
        normalized.endsWith('secret') ||
        normalized.endsWith('secretkey') ||
        normalized.endsWith('presharedkey') ||
        normalized.endsWith('privatekey');
  }

  bool _isSensitiveQueryKey(String key) {
    final normalized = _normalizeKey(key);
    return _isSensitiveMapKey(key) ||
        normalized == 'key' ||
        normalized == 'auth' ||
        normalized == 'sig' ||
        normalized == 'policy' ||
        normalized == 'keypairid' ||
        normalized.contains('token') ||
        normalized.contains('signature') ||
        normalized.contains('credential') ||
        normalized.contains('apikey') ||
        normalized.contains('accesskey') ||
        normalized.contains('secret') ||
        normalized.contains('privatekey') ||
        normalized.contains('presharedkey') ||
        normalized.contains('password');
  }

  String _sanitizeUrl(String raw, {bool relative = false}) {
    if (containsVpnSecret(raw)) return '[redacted]';
    final trimmed = raw.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri == null ||
        !(uri.scheme == 'http' ||
            uri.scheme == 'https' ||
            (!uri.hasScheme && (relative || trimmed.startsWith('/'))))) {
      return raw;
    }

    final cleanQuery = <String, dynamic>{};
    var removedSensitiveQuery = false;
    for (final entry in uri.queryParametersAll.entries) {
      if (_isSensitiveQueryKey(entry.key)) {
        removedSensitiveQuery = true;
        continue;
      }
      cleanQuery[entry.key] = entry.value;
    }

    final hasSensitiveUserInfo = uri.userInfo.isNotEmpty;
    final hasFragment = uri.fragment.isNotEmpty;
    if (!removedSensitiveQuery && !hasSensitiveUserInfo && !hasFragment) {
      return raw;
    }

    return Uri(
      scheme: uri.hasScheme ? uri.scheme : null,
      host: uri.hasAuthority ? uri.host : null,
      port: uri.hasPort ? uri.port : null,
      path: uri.path,
      queryParameters: cleanQuery.isEmpty ? null : cleanQuery,
    ).toString();
  }

  String _normalizeKey(String key) {
    return key.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
  }
}
