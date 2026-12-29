import 'dart:convert';

import '../models/local_download_work.dart';
import '../models/local_work_mark.dart';
import '../models/work.dart';
import '../sources/source_html_parser.dart';
import '../sources/unified_source_registry.dart';
import '../sources/unified_source_models.dart';
import 'log_service.dart';
import 'storage_service.dart';

class LocalWorkMarkService {
  LocalWorkMarkService._();

  static final LocalWorkMarkService instance = LocalWorkMarkService._();
  static const String storageKey = 'hiraukan_local_work_marks_v1';

  String identityFor(Work work) {
    final sourceId = work.sourceId?.trim().toUpperCase();
    if (sourceId != null &&
        SourceHtmlParser.extractCanonicalId(sourceId) == sourceId) {
      final id = SourceHtmlParser.canonicalMatchKey(sourceId)!;
      return 'source:${id.substring(0, 2)}${id.substring(2).padLeft(6, '0')}';
    }
    // A provider's bare number is not a shared work code.
    final source = work is LocalDownloadWork ? work.source : UnifiedSourceRegistry.sourceForUrl(work.sourceUrl);
    if (source != null) return 'id:${source.id}:${work.id}';
    final uri = Uri.tryParse(work.sourceUrl ?? '');
    if (uri != null && uri.host.isNotEmpty && uri.host != 'www.dlsite.com' && uri.host != 'dlsite.com') {
      return 'id:${uri.host}:${work.id}:${uri.path}';
    }

    return 'id:${work.id}';
  }

  // Keep v1 keys on disk. Normalization is only for comparisons: a legacy
  // client still looks up the original code, including its padding.
  String _storedKey(Work work) {
    final code = work.sourceId?.trim().toUpperCase();
    return code != null && code.isNotEmpty ? 'source:$code' : 'id:${work.id}';
  }

  LocalWorkMark decode(Map<String, dynamic> row) {
    final mark = LocalWorkMark.fromJson(row);
    if (mark.key != _storedKey(mark.work) &&
        mark.key != 'id:${mark.work.id}' &&
        mark.key != identityFor(mark.work)) {
      throw const FormatException('Local mark identity mismatch');
    }
    return mark;
  }

  LocalWorkMark? find(Iterable<LocalWorkMark> current, Work work) {
    final key = identityFor(work);
    for (final mark in current) {
      if (identityFor(mark.work) == key) return mark;
    }
    return null;
  }

  Future<List<LocalWorkMark>> load() async {
    final raw = StorageService.getString(storageKey);
    if (raw == null || raw.trim().isEmpty) return const <LocalWorkMark>[];

    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const <LocalWorkMark>[];
      final byKey = <String, LocalWorkMark>{};
      for (final item in decoded) {
        if (item is! Map) continue;
        try {
          final mark = decode(Map<String, dynamic>.from(item));
          if (!mark.hasValue) continue;
          byKey.update(
            identityFor(mark.work),
            (other) => combineAliases(other, mark),
            ifAbsent: () => mark,
          );
        } catch (_) {
          // One malformed optional mark should not invalidate the collection.
        }
      }
      final result = byKey.values.toList()
        ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      return result;
    } catch (error, stack) {
      LogService.instance.error(
        'Failed to decode local work marks: $error\n$stack',
        tag: 'LocalWorkMarks',
      );
      return const <LocalWorkMark>[];
    }
  }

  LocalWorkMark combineAliases(LocalWorkMark a, LocalWorkMark b) {
    final (latest, older) = a.updatedAt.isBefore(b.updatedAt) ? (b, a) : (a, b);
    return latest.copyWith(
      isFavorite: a.isFavorite || b.isFavorite,
      favoritedAt: latest.favoritedAt ?? older.favoritedAt,
      rating: latest.rating ?? older.rating,
      status: latest.status ?? older.status,
    );
  }

  Future<List<LocalWorkMark>> setStatus(
    List<LocalWorkMark> current,
    Work work,
    LocalMarkStatus? status,
  ) => _upsert(current, work, status: status, replaceStatus: true);

  Future<void> save(List<LocalWorkMark> marks) async {
    final prefs = await StorageService.getPrefs();
    try {
      if (!await prefs.setString(storageKey, jsonEncode(marks))) {
        throw StateError('Could not save local marks');
      }
    } catch (_) {
      await prefs.reload();
      rethrow;
    }
  }

  Future<List<LocalWorkMark>> setFavorite(
    List<LocalWorkMark> current,
    Work work,
    bool isFavorite,
  ) {
    return _upsert(current, work, isFavorite: isFavorite);
  }

  Future<List<LocalWorkMark>> setRating(
    List<LocalWorkMark> current,
    Work work,
    int? rating,
  ) async {
    if (rating != null && (rating < 1 || rating > 5)) {
      throw ArgumentError.value(rating, 'rating', 'Rating must be from 1 to 5');
    }
    return _upsert(current, work, rating: rating, replaceRating: true);
  }

  Future<List<LocalWorkMark>> _upsert(
    List<LocalWorkMark> current,
    Work work, {
    bool? isFavorite,
    int? rating,
    bool replaceRating = false,
    LocalMarkStatus? status,
    bool replaceStatus = false,
  }) async {
    final key = identityFor(work);
    final existing = find(current, work);
    final nextFavorite = isFavorite ?? existing?.isFavorite ?? false;
    final nextRating = replaceRating ? rating : existing?.rating;
    final nextStatus = replaceStatus ? status : existing?.status;
    final next = current
        .where((item) => identityFor(item.work) != key)
        .toList(growable: true);

    if (nextFavorite || nextRating != null || nextStatus != null) {
      final now = DateTime.now();
      next.insert(
        0,
        LocalWorkMark(
          key: _storedKey(work),
          work: work,
          isFavorite: nextFavorite,
          rating: nextRating,
          status: nextStatus,
          updatedAt: now,
          favoritedAt: !nextFavorite ? null : existing?.isFavorite == true
              ? existing!.favoritedAt ?? existing.updatedAt : now,
        ),
      );
    }

    await save(next);
    return next;
  }
}
