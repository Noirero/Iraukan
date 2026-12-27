import '../models/audio_track.dart';
import '../models/download_task.dart';
import '../sources/unified_source_models.dart';
import '../utils/local_file_url.dart';

// Keep only logical identifiers and timings. The current DownloadService
// must supply the validated file path on each open, including History.
Map<String, dynamic>? downloadChapters(List<AudioTrack> tracks, String hash) {
  final parts = tracks.where((t) => t.hash == hash && t.isSegmented).toList();
  if (parts.length < 2 || parts.any((t) => t.url != parts.first.url)) return null;
  return {
    'source': parts.first.sourceKey,
    'work': parts.first.sourceWorkId,
    'media': hash,
    'rows': [
      for (final part in parts)
        {
          'id': part.sourceTrackId,
          'title': part.title,
          'start': part.segmentStart.inMilliseconds,
          if (part.segmentEnd != null) 'end': part.segmentEnd!.inMilliseconds,
        },
    ],
  };
}

List<AudioTrack> localChapters(DownloadTask task, String path, {String? detailUrl}) {
  final data = task.chapters;
  final source = data?['source'];
  final work = data?['work'];
  final rows = data?['rows'];
  if (task.status != DownloadStatus.completed ||
      path.isEmpty ||
      work is! String ||
      work.isEmpty ||
      rows is! List ||
      (rows.length < 2 && !(task.isHls && rows.length == 1)) ||
      !UnifiedSourceKind.values.any(
        (s) => s.id == source && s.canDownload && s.canPlay && s != UnifiedSourceKind.asmrOne,
      ) ||
      task.hash?.startsWith('$source:${task.workId}:') != true) {
    return const [];
  }
  final tracks = <AudioTrack>[];
  final ids = <String>{};
  for (final row in rows) {
    if (row is! Map) return const [];
    final id = row['id'];
    final title = row['title'];
    final start = row['start'];
    final end = row['end'];
    if (id is! String ||
        id.isEmpty ||
        !ids.add(id) ||
        title is! String ||
        title.isEmpty ||
        start is! int ||
        start < 0 ||
        (end != null && (end is! int || end <= start)) ||
        (tracks.isEmpty ? start != 0 : tracks.last.segmentEnd?.inMilliseconds != start)) {
      return const [];
    }
    tracks.add(
      AudioTrack(
        id: '$source:$work:$id',
        sourceKey: source,
        sourceWorkId: work,
        sourceTrackId: id,
        workId: task.workId,
        title: title,
        album: task.workTitle,
        sourcePath: detailUrl,
        hash: task.hash,
        url: LocalFileUrl.fromPath(path),
        startOffset: rows.length == 1 ? null : Duration(milliseconds: start),
        duration: rows.length == 1 && task.hls?['duration'] is int
            ? Duration(milliseconds: task.hls!['duration'] as int) : null,
        endOffset: end == null ? null : Duration(milliseconds: end),
      ),
    );
  }
  return tracks;
}
