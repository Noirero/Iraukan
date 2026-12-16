import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/history_record.dart';
import '../models/listening_moment.dart';
import '../models/local_collection.dart';
import '../models/local_work_mark.dart';
import 'history_database.dart';
import 'listening_moment_service.dart';
import 'local_collection_service.dart';
import 'local_work_mark_service.dart';
import 'portable_backup_sanitizer.dart';
import 'storage_service.dart';

class PortableBackupSummary {
  const PortableBackupSummary({
    required this.historyCount,
    required this.collectionCount,
    required this.momentCount,
    required this.markCount,
  });

  final int historyCount;
  final int collectionCount;
  final int momentCount;
  final int markCount;
}

enum PortableBackupCategory {
  history,
  localCollections,
  listeningMoments,
  localWorkMarks,
}

enum PortableRestoreIssue {
  invalidSection,
  unreadableLocal,
  changedLocal,
  writeFailed,
}

class PortableRestoreCounts {
  const PortableRestoreCounts({
    this.added = 0,
    this.replaced = 0,
    this.skipped = 0,
    this.issue,
  });

  final int added;
  final int replaced;
  final int skipped;
  final PortableRestoreIssue? issue;

  bool get hasChanges => added + replaced > 0;

  PortableRestoreCounts skipChanges(PortableRestoreIssue reason) =>
      PortableRestoreCounts(skipped: added + replaced + skipped, issue: reason);
}

typedef PortableRestoreSummary =
    Map<PortableBackupCategory, PortableRestoreCounts>;

class PortableRestorePlan {
  PortableRestorePlan._(this._categories);

  final Map<PortableBackupCategory, _CategoryPlan> _categories;

  PortableRestoreSummary get summary => {
    for (final entry in _categories.entries) entry.key: entry.value.counts,
  };

  bool get hasChanges =>
      _categories.values.any((plan) => plan.counts.hasChanges);
}

class _CategoryPlan {
  const _CategoryPlan(this.counts, [this.write]);

  final PortableRestoreCounts counts;
  final Future<bool> Function()? write;
}

class PortableBackupService {
  PortableBackupService._();

  static final PortableBackupService instance = PortableBackupService._();

  static const String kind = 'hiraukan_portable_backup';
  static const int schemaVersion = 1;
  static const PortableBackupSanitizer _sanitizer = PortableBackupSanitizer();

  Future<String> exportJson() async {
    final history = await HistoryDatabase.instance.getAllHistory();
    final collections = await LocalCollectionService.instance.load();
    final moments = await ListeningMomentService.instance.load();
    final localWorkMarks = await LocalWorkMarkService.instance.load();

    final payload = <String, dynamic>{
      'kind': kind,
      'schemaVersion': schemaVersion,
      'createdAt': DateTime.now().toUtc().toIso8601String(),
      'containsCredentials': false,
      'history': history
          .map((item) => _sanitizer.sanitizeHistory(item.toMap()))
          .toList(growable: false),
      'localCollections': collections,
      'listeningMoments': moments,
      // Optional schema-v1 field: older backups remain valid while newer
      // backups preserve Hiraukan-owned favorites and personal ratings.
      'localWorkMarks': localWorkMarks,
    };
    // Generated model maps can contain objects, whose fields only become
    // visible to the sanitizer after JSON serialization.
    final json = jsonDecode(jsonEncode(payload)) as Map<String, dynamic>;
    return const JsonEncoder.withIndent(
      '  ',
    ).convert(_sanitizer.sanitizeMap(json));
  }

  PortableBackupSummary inspect(String rawJson) {
    final root = _decodeRoot(rawJson);
    final history = root['history'];
    final collections = root['localCollections'];
    final moments = root['listeningMoments'];
    final marks = root['localWorkMarks'];
    return PortableBackupSummary(
      historyCount: history is List ? history.length : 0,
      collectionCount: collections is List ? collections.length : 0,
      momentCount: moments is List ? moments.length : 0,
      markCount: marks is List ? marks.length : 0,
    );
  }

  /// Prepares the writes and preview together. The last valid imported item
  /// wins for each identity, as in the original schema-v1 merge.
  Future<PortableRestorePlan> previewRestore(String rawJson) async {
    final root = _decodeRoot(rawJson);
    final prefs = await StorageService.getPrefs();
    return PortableRestorePlan._({
      PortableBackupCategory.history: await _plan<int, HistoryRecord>(
        root['history'],
        parse: (row) => HistoryRecord.fromMap(_sanitizer.sanitizeHistory(row)),
        keyOf: (item) => item.work.id,
        prepare: (incoming) async {
          final db = HistoryDatabase.instance;
          final before = await db.getAllHistory();
          return (
            before.map((item) => item.work.id).toSet(),
            () => db.restoreBackup(incoming.values, before),
          );
        },
      ),
      PortableBackupCategory.localCollections: await _planPreferences(
        root['localCollections'],
        prefs,
        LocalCollectionService.storageKey,
        parse: LocalCollection.fromJson,
        keyOf: (item) =>
            item.id.isNotEmpty && item.name.trim().isNotEmpty ? item.id : null,
        encode: (item) => item.toJson(),
      ),
      PortableBackupCategory.listeningMoments: await _planPreferences(
        root['listeningMoments'],
        prefs,
        ListeningMomentService.storageKey,
        parse: ListeningMoment.fromJson,
        keyOf: (item) => item.id.isNotEmpty && item.trackIdentity.isNotEmpty
            ? item.id
            : null,
        encode: (item) => item.toJson(),
      ),
      PortableBackupCategory.localWorkMarks: await _planPreferences(
        root['localWorkMarks'],
        prefs,
        LocalWorkMarkService.storageKey,
        parse: LocalWorkMark.fromJson,
        keyOf: (item) =>
            item.key.isNotEmpty && (item.isFavorite || item.rating != null)
            ? item.key
            : null,
        encode: (item) => item.toJson(),
      ),
    });
  }

  Future<PortableRestoreSummary> applyRestore(PortableRestorePlan plan) async {
    final result = plan.summary;
    for (final entry in plan._categories.entries) {
      final write = entry.value.write;
      if (write == null) continue;
      try {
        if (!await write()) {
          result[entry.key] = entry.value.counts.skipChanges(
            PortableRestoreIssue.changedLocal,
          );
        }
      } catch (_) {
        result[entry.key] = entry.value.counts.skipChanges(
          PortableRestoreIssue.writeFailed,
        );
      }
    }
    return result;
  }

  Future<_CategoryPlan> _planPreferences<T>(
    Object? raw,
    SharedPreferences prefs,
    String storageKey, {
    required T Function(Map<String, dynamic>) parse,
    required String? Function(T) keyOf,
    required Map<String, dynamic> Function(T) encode,
  }) => _plan<String, T>(
    raw,
    parse: (item) => parse(_sanitizer.sanitizeMap(item)),
    keyOf: keyOf,
    prepare: (incoming) async {
      final before = prefs.getString(storageKey);
      final local = before == null
          ? const <dynamic>[]
          : jsonDecode(before) as List<dynamic>;
      final byKey = <String, Map<String, dynamic>>{};
      for (final item in local) {
        final row = item as Map<String, dynamic>;
        final key = keyOf(parse(row));
        if (key == null || byKey.containsKey(key)) {
          throw const FormatException('Unreadable local backup category');
        }
        byKey[key] = row;
      }
      final localKeys = byKey.keys.toSet();
      byKey.addAll(incoming.map((key, item) => MapEntry(key, encode(item))));
      final merged = jsonEncode(byKey.values.toList());
      return (
        localKeys,
        () async {
          if (prefs.getString(storageKey) != before) return false;
          try {
            if (!await prefs.setString(storageKey, merged)) {
              throw StateError('Could not save restored metadata');
            }
          } catch (_) {
            // SharedPreferences updates its in-memory cache before the write.
            await prefs.reload();
            rethrow;
          }
          return true;
        },
      );
    },
  );

  Future<_CategoryPlan> _plan<K, T>(
    Object? raw, {
    required T Function(Map<String, dynamic>) parse,
    required K? Function(T) keyOf,
    required Future<(Set<K>, Future<bool> Function())> Function(Map<K, T>)
    prepare,
  }) async {
    if (raw == null) return const _CategoryPlan(PortableRestoreCounts());
    if (raw is! List) {
      return const _CategoryPlan(
        PortableRestoreCounts(issue: PortableRestoreIssue.invalidSection),
      );
    }
    final incoming = <K, T>{};
    for (final row in raw) {
      if (row is! Map<String, dynamic>) continue;
      try {
        final item = parse(row);
        final key = keyOf(item);
        if (key != null) incoming[key] = item;
      } catch (_) {
        // One corrupt optional record must not invalidate the whole backup.
      }
    }
    if (incoming.isEmpty) {
      return _CategoryPlan(PortableRestoreCounts(skipped: raw.length));
    }
    try {
      final (localKeys, write) = await prepare(incoming);
      final replaced = incoming.keys.where(localKeys.contains).length;
      return _CategoryPlan(
        PortableRestoreCounts(
          added: incoming.length - replaced,
          replaced: replaced,
          skipped: raw.length - incoming.length,
        ),
        write,
      );
    } catch (_) {
      return _CategoryPlan(
        PortableRestoreCounts(
          skipped: raw.length,
          issue: PortableRestoreIssue.unreadableLocal,
        ),
      );
    }
  }

  Map<String, dynamic> _decodeRoot(String rawJson) {
    final decoded = jsonDecode(rawJson);
    if (decoded is! Map) {
      throw const FormatException('Backup root must be a JSON object');
    }
    final root = Map<String, dynamic>.from(decoded);
    if (root['kind'] != kind) {
      throw const FormatException(
        'This file is not a Hiraukan portable backup',
      );
    }
    final version = (root['schemaVersion'] as num?)?.toInt();
    if (version != schemaVersion) {
      throw FormatException(
        'Unsupported backup schema version: ${version ?? 'unknown'}',
      );
    }
    return root;
  }
}
