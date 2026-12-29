import '../models/work.dart';
import 'audio_file_url_resolver.dart';
import 'download_file_path_service.dart';
import 'download_service.dart';

class OfflinePackageResult {
  const OfflinePackageResult(this.results);

  final List<EnqueueResult> results;
  int get queued => results.where((result) => result.queued).length;
  int get alreadyAvailable => results.where((r) => r == EnqueueResult.available).length;
  int get active =>
      results.where((r) => r == EnqueueResult.pending || r == EnqueueResult.downloading).length;
  int get paused => results.where((r) => r == EnqueueResult.paused).length;
  int get unavailable => results.where((r) => r == EnqueueResult.unavailable).length;
}

/// Bulk-download orchestration for a complete work.
///
/// This does not create a second offline format. Every file is queued through
/// [DownloadService], so metadata, cover persistence, cache reuse, queue limits,
/// pause/resume and the existing offline-work UI remain the source of truth.
class OfflinePackageService {
  OfflinePackageService._();

  static final OfflinePackageService instance = OfflinePackageService._();

  Future<OfflinePackageResult> makeAvailableOffline({
    required Work work,
    required String host,
    required String token,
    required String coverUrl,
    Set<String>? selectedHashes,
  }) async {
    final annotatedMetadata = _annotatedMetadata(work);
    final annotatedChildren = annotatedMetadata['children'] as List<dynamic>? ?? const <dynamic>[];
    final localPathsByHash = DownloadFilePathService.localRelativePathsByHash(annotatedChildren);
    final candidates = _collectFiles(work.children ?? const <AudioFile>[]);
    final downloadService = DownloadService.instance;
    final seen = <String>{};
    final results = <EnqueueResult>[];

    for (final candidate in candidates) {
      final file = candidate.file;
      if (selectedHashes != null && !selectedHashes.contains(file.hash)) continue;
      final hash = file.hash?.trim();
      if (hash == null || hash.isEmpty) {
        results.add(EnqueueResult.unavailable);
        continue;
      }
      if (!seen.add(hash)) continue;

      final downloadUrl = _downloadUrl(file: file, host: host, token: token);

      final fullFileName = candidate.relativePath.isEmpty
          ? file.title
          : '${candidate.relativePath}/${file.title}';
      final localFileName = localPathsByHash[file.hash];

      results.add(
        await downloadService.addTask(
          workId: work.id,
          workTitle: work.title,
          fileName: localFileName ?? fullFileName,
          downloadUrl: downloadUrl,
          hash: hash,
          sourceHost: host,
          totalBytes: file.size,
          workMetadata: annotatedMetadata,
          coverUrl: coverUrl,
        ),
      );
    }

    return OfflinePackageResult(List.unmodifiable(results));
  }

  Map<String, dynamic> _annotatedMetadata(Work work) {
    final metadata = Map<String, dynamic>.from(work.toJson());
    final children = metadata['children'];
    if (children is List) {
      final annotated = DownloadFilePathService.annotateFileTreeWithLocalPaths(
        List<dynamic>.from(children),
      );
      if (annotated.isNotEmpty) metadata['children'] = annotated;
    }
    return metadata;
  }

  List<_OfflineFileCandidate> _collectFiles(List<AudioFile> items) {
    final result = <_OfflineFileCandidate>[];

    void visit(List<AudioFile> children, String parentPath) {
      for (final item in children) {
        if (item.type == 'file') {
          result.add(_OfflineFileCandidate(file: item, relativePath: parentPath));
          continue;
        }
        final nested = item.children;
        if (nested == null || nested.isEmpty) continue;
        final folderPath = parentPath.isEmpty ? item.title : '$parentPath/${item.title}';
        visit(nested, folderPath);
      }
    }

    visit(items, '');
    return result;
  }

  String _downloadUrl({required AudioFile file, required String host, required String token}) {
    var downloadUrl = file.mediaDownloadUrl?.trim() ?? '';
    final normalizedHost = host.trim().isEmpty
        ? ''
        : AudioFileUrlResolver.normalizeMediaHost(host.trim());

    if (downloadUrl.isNotEmpty) {
      if (downloadUrl.startsWith('/') && normalizedHost.isNotEmpty) {
        downloadUrl = '$normalizedHost$downloadUrl';
      }
      final uri = Uri.tryParse(downloadUrl);
      final server = Uri.tryParse(normalizedHost);
      if (token.isNotEmpty &&
          uri != null &&
          server != null &&
          ['http', 'https'].contains(uri.scheme) &&
          uri.host.isNotEmpty &&
          server.host.isNotEmpty &&
          uri.origin == server.origin) {
        try {
          return uri
              .replace(queryParameters: {...uri.queryParametersAll, 'token': token})
              .toString();
        } on FormatException {
          return '';
        }
      }
      return downloadUrl;
    }

    final hash = file.hash?.trim();
    if (normalizedHost.isEmpty || hash == null || hash.isEmpty) return '';
    final encodedTitle = Uri.encodeComponent(file.title);
    final tokenQuery = token.isEmpty ? '' : '?token=${Uri.encodeQueryComponent(token)}';
    return '$normalizedHost/api/media/download/$hash/$encodedTitle$tokenQuery';
  }
}

class _OfflineFileCandidate {
  const _OfflineFileCandidate({required this.file, required this.relativePath});

  final AudioFile file;
  final String relativePath;
}
