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
  restoreBlocked,
  changedLocal,
  writeFailed,
}

class PortableRestoreCounts {
  const PortableRestoreCounts({
    this.added = 0,
    this.replaced = 0,
    this.skipped = 0,
    this.rewound = 0,
    this.changedTrack = 0,
    this.statuses,
    this.issue,
  });

  final int added;
  final int replaced;
  final int skipped;
  final int rewound;
  final int changedTrack;
  final PortableRestoreCounts? statuses;
  final PortableRestoreIssue? issue;

  bool get hasChanges => added + replaced > 0;

  PortableRestoreCounts skipChanges(PortableRestoreIssue reason) =>
      PortableRestoreCounts(
        skipped: added + replaced + skipped,
        issue: reason,
        statuses: statuses?.skipChanges(reason),
      );
}

typedef PortableRestoreSummary =
    Map<PortableBackupCategory, PortableRestoreCounts>;

extension PortableRestoreSummaryStatus on PortableRestoreSummary {
  bool get isBlocked => values.any(
    (counts) => counts.issue == PortableRestoreIssue.unreadableLocal,
  );
}

class PortableRestorePlan {
  PortableRestorePlan._(this._rawJson, this._categories);

  final String _rawJson;
  final Map<PortableBackupCategory, _CategoryPlan> _categories;

  PortableRestoreSummary get summary {
    final result = {
      for (final entry in _categories.entries) entry.key: entry.value.counts,
    };
    if (!result.isBlocked) return result;
    return result.map(
      (category, counts) => MapEntry(
        category,
        counts.hasChanges
            ? counts.skipChanges(PortableRestoreIssue.restoreBlocked)
            : counts,
      ),
    );
  }

  bool get hasChanges => summary.values.any((counts) => counts.hasChanges);
}

class _CategoryPlan {
  const _CategoryPlan(this.counts, [this.write]);

  final PortableRestoreCounts counts;
  final Future<bool> Function()? write;
}

typedef _PreparedCategory<K> = ({
  Set<K> localKeys,
  Future<bool> Function() write,
  int rewound,
  int changedTrack,
});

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

    final metadata = <String, dynamic>{
      'history': history
          .map((item) => _sanitizer.sanitizeHistory(item.toMap()))
          .toList(growable: false),
      'localCollections': collections,
      'listeningMoments': moments,
      // Optional schema-v1 field: older backups remain valid while newer
      // backups preserve local favorites, personal ratings and Mark status.
      'localWorkMarks': localWorkMarks,
    };
    // Generated model maps can contain objects, whose fields only become
    // visible to the sanitizer after JSON serialization.
    final json = jsonDecode(jsonEncode(metadata)) as Map<String, dynamic>;
    return const JsonEncoder.withIndent('  ').convert({
      'kind': kind,
      'schemaVersion': schemaVersion,
      'createdAt': DateTime.now().toUtc().toIso8601String(),
      'containsCredentials': false,
      ..._sanitizer.sanitizeMap(json),
    });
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
    return PortableRestorePlan._(rawJson, {
      PortableBackupCategory.history: await _plan<int, HistoryRecord>(
        root['history'],
        parse: (row) => HistoryRecord.fromMap(_sanitizer.sanitizeHistory(row)),
        keyOf: (item) => item.work.id,
        prepare: (incoming) async {
          final db = HistoryDatabase.instance;
          final before = await db.getAllHistory();
          var rewound = 0;
          var changedTrack = 0;
          for (final local in before) {
            final replacement = incoming[local.work.id];
            if (replacement == null ||
                local.lastTrack == null ||
                (local.lastPositionMs <= 0 && local.playlistIndex <= 0)) {
              continue;
            }
            if (replacement.lastTrack == null) {
              rewound++;
            } else if (replacement.lastTrack!.id != local.lastTrack!.id) {
              changedTrack++;
            } else if (replacement.lastPositionMs < local.lastPositionMs) {
              rewound++;
            }
          }
          return (
            localKeys: before.map((item) => item.work.id).toSet(),
            write: () => db.restoreBackup(incoming.values, before),
            rewound: rewound,
            changedTrack: changedTrack,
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
      PortableBackupCategory.localWorkMarks: await _planMarks(
        root['localWorkMarks'],
        prefs,
      ),
    });
  }

  Future<_CategoryPlan> _planMarks(Object? raw, SharedPreferences prefs) async {
    final service = LocalWorkMarkService.instance;
    final total = raw is List
        ? raw.whereType<Map>().where((row) => row.containsKey('status')).length
        : 0;
    var added = 0;
    var replaced = 0;
    final invalid = <String>{};
    final plan = await _planPreferences<LocalWorkMark>(
      raw,
      prefs,
      LocalWorkMarkService.storageKey,
      parse: service.decode,
      parseIncoming: (row) {
        final mark = service.decode(row);
        if (!mark.hasValue) throw const FormatException('Empty local mark');
        final key = service.identityFor(mark.work);
        invalid.remove(key);
        if (row.containsKey('status') && mark.status == null) invalid.add(key);
        return mark;
      },
      // Preserve untouched local rows with an unfamiliar optional status.
      keyOf: (item) => service.identityFor(item.work),
      encode: (item) => item.toJson(),
      combineLocal: service.combineAliases,
      merge: (local, item) {
        if (item.status != null) {
          if (local?.status == null) {
            added++;
          } else {
            replaced++;
          }
          return item;
        }
        // A v1 row with no status cannot express a request to clear it.
        if (local == null) return item;
        if (invalid.contains(service.identityFor(item.work))) {
          return item.copyWith(
            isFavorite: local.isFavorite || item.isFavorite,
            rating: item.rating ?? local.rating,
            status: local.status,
          );
        }
        return item.copyWith(status: local.status);
      },
    );
    final counts = plan.counts;
    if (counts.issue != null) added = replaced = 0;
    return _CategoryPlan(
      PortableRestoreCounts(
        added: counts.added,
        replaced: counts.replaced,
        skipped: counts.skipped,
        issue: counts.issue,
        statuses: PortableRestoreCounts(
          added: added,
          replaced: replaced,
          skipped: total - added - replaced,
        ),
      ),
      plan.write,
    );
  }

  Future<PortableRestoreSummary> applyRestore(PortableRestorePlan plan) async {
    final result = plan.summary;
    if (result.isBlocked || !plan.hasChanges) return result;

    // Preflight all destinations again before the first write. The original
    // plan still owns the writes so changes since confirmation aren't accepted
    // implicitly.
    final preflight = (await previewRestore(plan._rawJson)).summary;
    if (preflight.isBlocked) return preflight;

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
    T Function(Map<String, dynamic>)? parseIncoming,
    T Function(T, T)? combineLocal,
    T Function(T?, T)? merge,
  }) => _plan<String, T>(
    raw,
    parse: (item) => (parseIncoming ?? parse)(_sanitizer.sanitizeMap(item)),
    keyOf: keyOf,
    prepare: (incoming) async {
      final before = prefs.getString(storageKey);
      final local = before == null
          ? const <dynamic>[]
          : jsonDecode(before) as List<dynamic>;
      final byKey = <String, Map<String, dynamic>>{};
      for (final item in local) {
        final row = item as Map<String, dynamic>;
        final itemValue = parse(row);
        final key = keyOf(itemValue);
        if (key == null || (byKey.containsKey(key) && combineLocal == null)) {
          throw const FormatException('Unreadable local backup category');
        }
        byKey[key] = byKey.containsKey(key)
            ? encode(combineLocal!(parse(byKey[key]!), itemValue))
            : row;
      }
      final localKeys = byKey.keys.toSet();
      for (final entry in incoming.entries) {
        final row = byKey[entry.key];
        byKey[entry.key] = encode(
          merge == null
              ? entry.value
              : merge(row == null ? null : parse(row), entry.value),
        );
      }
      final merged = jsonEncode(byKey.values.toList());
      return (
        localKeys: localKeys,
        rewound: 0,
        changedTrack: 0,
        write: () async {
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
    required Future<_PreparedCategory<K>> Function(Map<K, T>) prepare,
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
      final prepared = await prepare(incoming);
      final replaced = incoming.keys.where(prepared.localKeys.contains).length;
      return _CategoryPlan(
        PortableRestoreCounts(
          added: incoming.length - replaced,
          replaced: replaced,
          skipped: raw.length - incoming.length,
          rewound: prepared.rewound,
          changedTrack: prepared.changedTrack,
        ),
        prepared.write,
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
