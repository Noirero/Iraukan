import 'dart:io';

import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;

import '../models/audio_track.dart';
import '../models/lyric.dart';
import '../sources/asmr_hentai_net_source_adapter.dart';
import '../sources/unified_source_models.dart';
import '../utils/local_file_url.dart';

class SourceSubtitleResult {
  final List<LyricLine> lyrics;
  final String sourceUri;
  final bool aiGenerated;

  const SourceSubtitleResult({
    required this.lyrics,
    required this.sourceUri,
    required this.aiGenerated,
  });
}

/// Loads subtitles that are supplied by an external audio source itself.
///
/// A source subtitle failure is deliberately non-fatal: callers may continue
/// to the local library and ASR/Whisper fallback paths.
class SourceSubtitleService {
  SourceSubtitleService({Dio? dio}) : _dio = dio ?? Dio();

  static final SourceSubtitleService instance = SourceSubtitleService();

  final Dio _dio;

  Future<SourceSubtitleResult?> load(AudioTrack track, {CancelToken? cancelToken}) async {
    final path = LocalFileUrl.pathFromUrl(track.url);
    if (path != null && track.sourceKey != null && RegExp(r' - [a-f0-9]{8}\.m4a$').hasMatch(path) &&
        UnifiedSourceKind.values.any((s) => s.id == track.sourceKey && s.canPlay && s.canDownload &&
            p.basename(p.dirname(path)) == s.label)) {
      final file = File(p.setExtension(path, '.vtt'));
      if (await FileSystemEntity.type(file.path, followLinks: false) != FileSystemEntityType.file ||
          await file.length() > 8 * 1024 * 1024) {
        return null;
      }
      return SourceSubtitleResult(lyrics: LyricParser.parse(await file.readAsString()),
          sourceUri: file.uri.toString(), aiGenerated: false);
    }
    if (track.sourceKey != UnifiedSourceKind.asmrHentaiNet.id) {
      return null;
    }

    // Restored history can use a whole detail URL as its local identity.
    // Only the public work and media IDs belong in a transcript request.
    final localId = track.sourceWorkId?.trim() ?? '';
    final uri = Uri.tryParse(localId);
    final workId = uri != null && uri.hasScheme
        ? uri.pathSegments.where((part) => part.isNotEmpty).lastOrNull ?? ''
        : localId;
    final mediaId = track.sourceTrackId?.trim().replaceFirst(RegExp(r'#offset-\d+$'), '');
    if (!RegExp(r'^RJ\d{1,10}$', caseSensitive: false).hasMatch(workId) ||
        mediaId == null ||
        !AsmrHentaiApiParser.validMediaId(mediaId)) {
      return null;
    }

    final response = await _dio.post<List<int>>(
      '${AsmrHentaiNetSourceAdapter.apiBaseUrl}/Core/Transcript',
      cancelToken: cancelToken,
      data: AsmrHentaiApiCodec.encode(<String, dynamic>{'a': 'ja', 'b': workId, 'c': mediaId}),
      options: Options(
        responseType: ResponseType.bytes,
        followRedirects: false,
        headers: const <String, String>{
          'Content-Type': 'f/s',
          'Accept-Language': '',
          'User-Agent': 'Hiraukan/3.8 UnifiedSources',
        },
        validateStatus: (status) =>
            status != null && status >= 200 && status < 300,
      ),
    );

    final raw = response.data;
    if (raw == null || raw.isEmpty) return null;
    final decoded = AsmrHentaiApiCodec.decode(raw);
    if (decoded is! Map) return null;

    return parseAsmrHentaiTranscript(
      Map<String, dynamic>.from(decoded),
      track: track.copyWith(sourceWorkId: workId, sourceTrackId: mediaId),
    );
  }

  static SourceSubtitleResult? parseAsmrHentaiTranscript(
    Map<String, dynamic> payload, {
    required AudioTrack track,
  }) {
    final rawLines = payload['b'];
    if (rawLines is! List || rawLines.isEmpty) return null;

    final points = <({Duration start, String text})>[];
    final logicalDuration = track.segmentDuration ?? track.duration;
    for (final raw in rawLines) {
      if (raw is! Map) continue;
      final entry = Map<String, dynamic>.from(raw);
      final seconds = entry['a'] is num
          ? (entry['a'] as num).toDouble()
          : double.tryParse(entry['a']?.toString() ?? '');
      final text = entry['b'];
      if (seconds == null ||
          !seconds.isFinite ||
          seconds < 0 ||
          text is! String ||
          text.trim().isEmpty) {
        continue;
      }
      final start = Duration(milliseconds: (seconds * 1000).round()) - track.segmentStart;
      if (start.isNegative) continue;
      if (logicalDuration != null && start >= logicalDuration) continue;
      points.add((start: start, text: text.trim()));
    }
    if (points.isEmpty) return null;

    points.sort((a, b) => a.start.compareTo(b.start));
    final lyrics = <LyricLine>[];

    for (var index = 0; index < points.length; index++) {
      final current = points[index];
      Duration end;
      if (index + 1 < points.length) {
        end = points[index + 1].start;
      } else if (logicalDuration != null &&
          logicalDuration > current.start) {
        end = logicalDuration;
      } else {
        end = current.start + const Duration(seconds: 3);
      }
      if (end <= current.start) {
        end = current.start + const Duration(milliseconds: 500);
      }
      lyrics.add(
        LyricLine(
          startTime: current.start,
          endTime: end,
          text: current.text,
        ),
      );
    }

    final workId = track.sourceWorkId ?? 'unknown';
    final mediaId = track.sourceTrackId ?? track.id;
    final aiFlag = payload['a'];
    final aiGenerated =
        aiFlag == true || aiFlag == 1 || aiFlag?.toString() == '1';

    return SourceSubtitleResult(
      lyrics: List<LyricLine>.unmodifiable(lyrics),
      sourceUri:
          'source://asmr_hentai_net/${Uri.encodeComponent(workId)}/${Uri.encodeComponent(mediaId)}',
      aiGenerated: aiGenerated,
    );
  }
}
