import 'local_download_work.dart';
import 'work.dart';

enum LocalMarkStatus { marked, listening, listened, replay, postponed }

/// Hiraukan-owned personal state for a work.
///
/// This is intentionally local and source-independent. It must never be
/// presented as a rating/favorite mutation on a provider that does not expose
/// that capability.
class LocalWorkMark {
  const LocalWorkMark({
    required this.key,
    required this.work,
    required this.isFavorite,
    required this.updatedAt,
    this.rating,
    this.status,
    this.favoritedAt,
  });

  final String key;
  final Work work;
  final bool isFavorite;
  final int? rating;
  final LocalMarkStatus? status;
  bool get hasValue => isFavorite || rating != null || status != null;
  final DateTime updatedAt;
  final DateTime? favoritedAt;

  LocalWorkMark copyWith({
    Work? work,
    bool? isFavorite,
    int? rating,
    bool clearRating = false,
    LocalMarkStatus? status,
    DateTime? updatedAt,
    DateTime? favoritedAt,
  }) {
    return LocalWorkMark(
      key: key,
      work: work ?? this.work,
      isFavorite: isFavorite ?? this.isFavorite,
      rating: clearRating ? null : rating ?? this.rating,
      status: status ?? this.status,
      updatedAt: updatedAt ?? this.updatedAt,
      favoritedAt: favoritedAt ?? this.favoritedAt,
    );
  }

  factory LocalWorkMark.fromJson(Map<String, dynamic> json) {
    final rawWork = json['work'];
    if (rawWork is! Map) {
      throw const FormatException('Local work mark is missing its work');
    }
    final rating = (json['rating'] as num?)?.toInt();
    return LocalWorkMark(
      key: json['key']?.toString() ?? '',
      work: LocalDownloadWork.restore(Map<String, dynamic>.from(rawWork)),
      isFavorite: json['isFavorite'] == true,
      favoritedAt: DateTime.tryParse(json['favoritedAt']?.toString() ?? ''),
      rating: rating != null && rating >= 1 && rating <= 5 ? rating : null,
      status: LocalMarkStatus.values.where((s) => s.name == json['status']).firstOrNull,
      updatedAt: DateTime.fromMillisecondsSinceEpoch(
        (json['updatedAt'] as num?)?.toInt() ?? 0,
      ),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'key': key,
        'work': work.toJson(),
        'isFavorite': isFavorite,
        if (favoritedAt != null) 'favoritedAt': favoritedAt!.toIso8601String(),
        if (rating != null) 'rating': rating,
        if (status != null) 'status': status!.name,
        'updatedAt': updatedAt.millisecondsSinceEpoch,
      };
}
