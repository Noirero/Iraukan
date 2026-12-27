import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:flutter/services.dart' show appFlavor;
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';

enum Distribution {
  stable('com.noirero.hiraukan', 'Hiraukan'),
  beta('com.noirero.hiraukan.beta', 'Hiraukan Beta');

  const Distribution(this.package, this.product);
  final String package;
  final String product;

  static Distribution get current => appFlavor == 'beta' ? beta : stable;
}

enum UpdateStatus { noRelease, current, available, failed }

typedef UpdateResult = ({UpdateStatus status, String? version});

/// Only reads public release metadata. No account headers, APK requests or
/// installation intents. The package manager remains the authority on signing.
class HiraukanUpdate {
  static const project = 'https://github.com/Noirero/Iraukan';
  static const _failed = (status: UpdateStatus.failed, version: null);

  static Future<UpdateResult> check() async {
    if (!Platform.isAndroid || Abi.current() != Abi.androidArm64) {
      return _failed;
    }
    final client = http.Client();
    try {
      return await lookup(
        client,
        await PackageInfo.fromPlatform(),
        Distribution.current,
      ).timeout(const Duration(seconds: 15));
    } catch (_) {
      return _failed;
    } finally {
      client.close();
    }
  }

  static Future<UpdateResult> lookup(
    http.Client client,
    PackageInfo installed,
    Distribution channel,
  ) async {
    final beta = channel == Distribution.beta;
    final code = int.tryParse(installed.buildNumber);
    final suffix = beta ? '-beta' : '';
    final versionPattern = RegExp(r'^(\d+)\.(\d+)\.(\d+)' + suffix + r'$');
    final local = versionPattern.firstMatch(installed.version);
    if (installed.packageName != channel.package ||
        local == null ||
        code == null ||
        code < 1) {
      return _failed;
    }

    try {
      // The API sorts by creation time, not Android versionCode. Never report
      // "current" from a truncated list or fall back past malformed metadata.
      var best = 0;
      String? latest;
      for (var page = 1; page <= 10; page++) {
        final uri = Uri.https(
          'api.github.com',
          '/repos/Noirero/Iraukan/releases',
          {'per_page': '100', 'page': '$page'},
        );
        final request = http.Request('GET', uri)..followRedirects = false;
        request.headers['User-Agent'] = 'Hiraukan';
        final response = await client.send(request);
        if (response.statusCode != 200) return _failed;
        final releases =
            jsonDecode(await response.stream.bytesToString()) as List;
        for (final release in releases.cast<Map<String, dynamic>>()) {
          if (release['draft'] as bool ||
              (release['prerelease'] as bool) != beta) {
            continue;
          }
          final tag = release['tag_name'] as String;
          final version = tag.substring(1);
          if (!tag.startsWith('v') || !versionPattern.hasMatch(version)) {
            return _failed;
          }
          final digits = version.replaceAll('-beta', '').replaceAll('.', '');
          final name =
              'Hiraukan${beta ? '-Beta' : ''}-android-arm64-v8a_$digits.apk';
          final asset = (release['assets'] as List)
              .cast<Map<String, dynamic>>()
              .where((a) => (a['name'] as String).endsWith('.apk'))
              .single;
          final fields = (asset['label'] as String).split(':');
          if (asset['name'] != name ||
              asset['state'] != 'uploaded' ||
              (asset['size'] as int) <= 0 ||
              fields.length != 4 ||
              fields[0] != channel.package ||
              fields[1] != 'arm64-v8a' ||
              !RegExp(r'^[1-9][0-9]{0,9}$').hasMatch(fields[2]) ||
              !RegExp(r'^[a-f0-9]{64}$').hasMatch(fields[3]) ||
              asset['digest'] != 'sha256:${fields[3]}') {
            return _failed;
          }
          final remoteCode = int.parse(fields[2]);
          if (remoteCode <= 0 || remoteCode > 2100000000) return _failed;
          if (remoteCode > best) {
            best = remoteCode;
            latest = version;
          } else if (remoteCode == best && latest != version) {
            return _failed;
          }
        }
        if (releases.length == 100) continue;
        if (latest == null) {
          return (status: UpdateStatus.noRelease, version: null);
        }
        if (best <= code) return (status: UpdateStatus.current, version: null);
        final remote = versionPattern.firstMatch(latest)!;
        for (var i = 1; i <= 3; i++) {
          final diff = int.parse(remote[i]!).compareTo(int.parse(local[i]!));
          if (diff < 0) return _failed;
          if (diff > 0) break;
        }
        return (status: UpdateStatus.available, version: latest);
      }
    } catch (_) {
      return _failed;
    }
    return _failed;
  }
}
