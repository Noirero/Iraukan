import 'dart:convert';

import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../models/local_download_work.dart';
import '../utils/local_file_url.dart';
import 'local_work_mark_service.dart';
import 'log_export_redactor.dart';
import 'portable_backup_sanitizer.dart';
import 'portable_backup_service.dart';
import 'storage_service.dart';
import 'track_playback_progress_store.dart';

typedef JsonMap = Map<String, dynamic>;

enum MigrationIssue {
  unsafe,
  damaged,
  space,
  busy,
  changed,
  storage,
  metadata,
  unsupported,
  missingFiles,
  noMetadata,
  noCompleteFiles,
  partialConflict,
  noResources,
}

enum ExportOmission { unfinished, missing, format, privateFile, emptyFolder }

enum ConflictChoice { skip, replace, both }

class MigrationReport {
  bool metadataOnly = false;
  int copied = 0, existing = 0, conflicts = 0, skipped = 0, records = 0, settings = 0;
  final failures = <String, MigrationIssue>{};
  // Only counts and short extensions reach the UI, never paths or task URLs.
  final omissions = <({int id, ExportOmission reason, String format}), int>{};

  void omit(int id, ExportOmission reason, [String path = '']) {
    final ext = p.extension(path).toLowerCase();
    final format = RegExp(r'^\.[a-z0-9]{1,12}$').hasMatch(ext) ? ext : '';
    final key = (id: id, reason: reason, format: format);
    omissions[key] = (omissions[key] ?? 0) + 1;
  }

  String? document;
}

final _secret = RegExp(
  r'''\b(?:bearer|basic)\s+\S|-----BEGIN [A-Z ]*PRIVATE KEY|(?:authorization|cookie|token|password|credential|api[_-]?key|pin)["']?\s*[:=]''',
  caseSensitive: false,
);

bool containsMigrationSecret(String value) => containsVpnSecret(value) || _secret.hasMatch(value);

void checkMigrationPath(String path) {
  if (path.isEmpty ||
      path.length > 2048 ||
      path.split('/').length > 48 ||
      RegExp(r'[:\\\x00-\x1f]|%(?:2e|2f|5c)', caseSensitive: false).hasMatch(path) ||
      path.split('/').any((s) => s.isEmpty || s.startsWith('.') || s.trim() != s || s.endsWith('.'))) {
    throw MigrationIssue.unsafe;
  }
}

// Rebuild the preference subset in both directions. Never replay an arbitrary
// SharedPreferences map or migrate access, device paths or authentication.
JsonMap portableSettings(JsonMap source) {
  final result = <String, dynamic>{};
  for (final key in [
    'locale_follow_system',
    'keep_screen_awake_enabled',
    'auto_save_translated_lyrics',
    'liquid_glass_navigation_enabled',
    'hls_wifi',
    'hls_night',
  ]) {
    if (source[key] is bool) result[key] = source[key];
  }
  const allowed = <String, List<Object>>{
    'theme_mode': [0, 1, 2],
    'color_scheme_type': [0, 1, 2, 3, 4, 5],
    'locale_language': ['en', 'id', 'ja', 'zh', 'ru'],
    'locale_script': ['Hant', 'Hans'],
    'page_size_preference': [20, 40, 60, 100],
    'hls_parallelism': ['stable', 'balanced', 'fast', 'automatic'],
    'hls_speed': [0, 131072, 524288, 1048576],
    'library_selector': ['badge', 'shelves', 'capsule', 'doors'],
    'library_layout': ['large', 'dense', 'list', 'cover'],
    'library_tags': ['compact', 'expanded'],
    'library_region': ['online', 'local'],
  };
  for (final key in allowed.keys) {
    final value = source[key];
    if ((value is int || value is String) && allowed[key]!.contains(value)) result[key] = value;
  }
  const prefix = 'track_playback_progress_v1:';
  for (final key in source.keys.where((k) => k.startsWith(prefix))) {
    try {
      final identity = utf8.decode(base64Url.decode(key.substring(prefix.length)));
      if (identity.length > 1024 ||
          identity.split('|').length != 3 ||
          identity.contains('://') ||
          containsMigrationSecret(identity)) {
        continue;
      }
      final progress = TrackPlaybackProgress.fromJson(jsonDecode(source[key]));
      result[key] = jsonEncode(progress.toJson());
    } catch (_) {
      // An unreadable optional progress entry has no usable position.
    }
  }
  return result;
}

JsonMap _preferences(SharedPreferences prefs) =>
    portableSettings({for (final key in prefs.getKeys()) key: prefs.get(key)});

// Do not carry another installation's private paths or request headers.
// A local reference must point to a file actually present in this transfer.
void rewriteTracks(
  JsonMap backup,
  String root,
  Map<int, Set<String>> files, {
  required bool exporting,
  bool metadataOnly = false,
  Map<int, String> folders = const {},
}) {
  void rewrite(JsonMap track, int? workId) {
    track.remove('playbackHeaders');
    track.remove('subtitleWorkDirPath');
    // Keep the logical track and position, never a playable source-device URL.
    if (metadataOnly) track['url'] = '';
    for (final field in ['url', 'artworkUrl', 'lyricUrl', 'sourcePath']) {
      final value = track[field];
      if (value is! String || value.isEmpty) continue;
      final folder = p.join(root, folders[workId] ?? '$workId');
      final path = LocalFileUrl.pathFromUrlOrPath(value)!;
      if (exporting && p.isAbsolute(path) && p.isWithin(folder, path)) {
        final relative = p.relative(path, from: folder);
        if (files[workId]?.contains(relative) == true) {
          track[field] = 'hiraukan-file:$relative';
          continue;
        }
      }
      if (!exporting && value.startsWith('hiraukan-file:')) {
        final relative = value.substring('hiraukan-file:'.length);
        checkMigrationPath(relative);
        if (files[workId]?.contains(relative) == true) {
          track[field] = LocalFileUrl.fromPath(p.join(folder, relative));
          continue;
        }
      }
      final scheme = Uri.tryParse(value.trim())?.scheme;
      if (p.isAbsolute(path) ||
          value.startsWith('hiraukan-file:') ||
          (scheme != null && scheme.isNotEmpty && scheme != 'http' && scheme != 'https')) {
        track[field] = field == 'url' ? '' : null;
      }
    }
  }

  for (final row in backup['history'] as List) {
    if (row['last_track_json'] == null) continue;
    final JsonMap track = jsonDecode(row['last_track_json']);
    rewrite(track, row['work_id']);
    row['last_track_json'] = jsonEncode(track);
  }
  for (final row in backup['listeningMoments'] as List) {
    rewrite(row['track'], row['track']['workId']);
  }
}

Future<JsonMap> migrationSnapshot() async {
  final JsonMap backup = jsonDecode(await PortableBackupService.instance.exportJson());
  backup.remove('createdAt');
  return {'backup': backup, 'settings': _preferences(await StorageService.getPrefs())};
}

String _recordKey(String section, JsonMap row) {
  if (section == 'history') {
    if (jsonDecode(row['work_json'])['id'] != row['work_id']) throw MigrationIssue.damaged;
    return '${row['work_id']}';
  }
  if (section == 'localWorkMarks') {
    return LocalWorkMarkService.instance.identityFor(LocalDownloadWork.restore(row['work']));
  }
  return row['id'] as String;
}

/// V1 backup's normal overwrite policy is retained for Backup & Restore.
/// Migration first filters existing records and settings by the explicit choice.
Future<void> restoreMigrationMetadata(
  JsonMap data,
  Set<int> rejected,
  MigrationReport report,
  Future<ConflictChoice> Function(int count) decide,
) async {
  final service = PortableBackupService.instance;
  final prefs = await StorageService.getPrefs();
  final before = await migrationSnapshot();
  final JsonMap incoming = data['backup'];
  final JsonMap current = before['backup'];
  final settings = portableSettings(data['settings']);
  final changes = <void Function()>[];
  final additions = <String, dynamic>{};
  for (final e in settings.entries) {
    const prefix = 'track_playback_progress_v1:';
    if (rejected.isNotEmpty && e.key.startsWith(prefix)) {
      final identity = utf8.decode(base64Url.decode(e.key.substring(prefix.length)));
      if (rejected.contains(int.tryParse(identity.split('|')[1]))) {
        report.skipped++;
        continue;
      }
    }
    if (!prefs.containsKey(e.key)) {
      additions[e.key] = e.value;
    } else if (prefs.get(e.key) != e.value) {
      changes.add(() => additions[e.key] = e.value);
    }
  }
  for (final category in PortableBackupCategory.values) {
    final section = category.name;
    final local = {for (final row in current[section]) _recordKey(section, row): row};
    final rows = <JsonMap>[];
    for (final JsonMap row in incoming[section]) {
      final id = switch (section) {
        'history' => row['work_id'],
        'localWorkMarks' => row['work']['id'],
        'listeningMoments' => row['track']['workId'],
        _ => null,
      };
      if (rejected.contains(id) ||
          (section == 'localCollections' &&
              (row['works'] as List).any((work) => rejected.contains(work['id'])))) {
        report.skipped++;
        continue;
      }
      final old = local[_recordKey(section, row)];
      if (old == null) {
        rows.add(row);
      } else if (jsonEncode(old) != jsonEncode(row)) {
        changes.add(() => rows.add(row));
      }
    }
    incoming[section] = rows;
  }
  if (changes.isNotEmpty) {
    report.conflicts += changes.length;
    if (await decide(changes.length) == ConflictChoice.replace) {
      for (final apply in changes) {
        apply();
      }
    } else {
      report.skipped += changes.length;
    }
  }
  final plan = await service.previewRestore(jsonEncode(incoming));
  if (plan.summary.values.any((v) => v.issue != null || v.skipped > 0)) throw MigrationIssue.metadata;
  if (jsonEncode(before) != jsonEncode(await migrationSnapshot())) throw MigrationIssue.changed;
  final applied = await service.applyRestore(plan);
  for (final counts in applied.values) {
    if (counts.issue != null) throw MigrationIssue.metadata;
    report.records += counts.added + counts.replaced;
  }
  for (final e in additions.entries) {
    if (prefs.get(e.key) != before['settings'][e.key]) throw MigrationIssue.changed;
    final ok = switch (e.value) {
      int v => await prefs.setInt(e.key, v),
      bool v => await prefs.setBool(e.key, v),
      String v => await prefs.setString(e.key, v),
      _ => false,
    };
    if (!ok) {
      await prefs.reload();
      throw MigrationIssue.storage;
    }
    report.settings++;
  }
}

JsonMap cleanWork(JsonMap raw, int id) {
  final clean = const PortableBackupSanitizer().sanitizeMap(raw);
  if (clean['id'] != id ||
      clean['title'] is! String ||
      (clean['children'] != null && clean['children'] is! List)) {
    throw MigrationIssue.damaged;
  }
  clean['localWorkDirName'] = '$id';
  void validate(dynamic value) {
    if (value is List) {
      for (final item in value) {
        validate(item);
      }
    } else if (value is JsonMap) {
      value.removeWhere((key, _) => key.toLowerCase().endsWith('headers'));
      for (final e in value.entries) {
        if (const {'localCoverPath', 'localRelativePath', 'relativePath'}.contains(e.key) &&
            e.value != null) {
          checkMigrationPath(e.value as String);
        }
        if (e.value is String &&
            e.key.toLowerCase().endsWith('url') &&
            const {'file', 'content'}.contains(Uri.tryParse((e.value as String).trim())?.scheme)) {
          throw MigrationIssue.unsafe;
        }
        validate(e.value);
      }
    }
  }

  validate(clean);
  return clean;
}
