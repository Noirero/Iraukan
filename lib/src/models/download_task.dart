import 'package:equatable/equatable.dart';

enum DownloadStatus {
  pending,
  downloading,
  completed,
  failed,
  paused,
}

class DownloadTask extends Equatable {
  final String id; // 作品内资源身份，用于下载调度和状态更新
  final int workId;
  final String workTitle;
  final String fileName;
  // For display only. Archive/provider names never select a filesystem path.
  final String? resourcePath;
  final String downloadUrl;
  bool get fromBrowser => hash?.startsWith('ero_voice:browser:') == true;
  bool get canExtract => status == DownloadStatus.completed &&
      hash?.startsWith('ero_voice:') == true &&
      RegExp(r'\.(zip|rar)$', caseSensitive: false).hasMatch(fileName);
  bool get needsBrowser =>
      fromBrowser && downloadUrl.isEmpty && status != DownloadStatus.completed;
  final String? hash;
  // Logical cue sheet belongs to this file, never to another mirror of the work.
  final Map<String, dynamic>? chapters;
  // Public work identity and committed segment counts only. The actual
  // playlist, request headers and key material live in a transfer session.
  final Map<String, dynamic>? hls;
  bool get isHls => hls != null;
  int get hlsPercent => status == DownloadStatus.completed
      ? 100 : (hls!['done'] as int) * 100 ~/ (hls!['count'] as int);
  final int? totalBytes;
  final int downloadedBytes;
  final int? bytesPerSecond; // Current transfer only. Never restore a stale rate.
  final DownloadStatus status;
  final String? error;
  // Digest only: a raw ETag can identify a browser session.
  final String? partialValidator;
  final DateTime createdAt;
  final DateTime? completedAt;
  final Map<String, dynamic>? workMetadata; // 作品详情元数据，用于离线预览

  const DownloadTask({
    required this.id,
    required this.workId,
    required this.workTitle,
    required this.fileName,
    this.resourcePath,
    required this.downloadUrl,
    this.hash,
    this.chapters,
    this.hls,
    this.totalBytes,
    this.downloadedBytes = 0,
    this.bytesPerSecond,
    this.status = DownloadStatus.pending,
    this.error,
    this.partialValidator,
    required this.createdAt,
    this.completedAt,
    this.workMetadata,
  });

  static String createId({
    required int workId,
    required String? hash,
    required String fileName,
  }) {
    final normalizedHash = hash?.trim();
    if (normalizedHash != null && normalizedHash.isNotEmpty) {
      return '$workId:hash:$normalizedHash';
    }
    return '$workId:path:$fileName';
  }

  double get progress {
    if (isHls && status != DownloadStatus.completed) {
      return ((hls!['done'] as int) / (hls!['count'] as int)).clamp(0.0, 1.0);
    }
    if (totalBytes == null || totalBytes == 0) return 0.0;
    return downloadedBytes / totalBytes!;
  }

  DownloadTask copyWith({
    String? id,
    int? workId,
    String? workTitle,
    String? fileName,
    String? resourcePath,
    String? downloadUrl,
    Map<String, dynamic>? hls,
    String? hash,
    int? totalBytes,
    int? downloadedBytes,
    int? bytesPerSecond,
    DownloadStatus? status,
    String? error,
    String? partialValidator,
    DateTime? createdAt,
    DateTime? completedAt,
    Map<String, dynamic>? workMetadata,
  }) {
    return DownloadTask(
      id: id ?? this.id,
      workId: workId ?? this.workId,
      workTitle: workTitle ?? this.workTitle,
      fileName: fileName ?? this.fileName,
      resourcePath: resourcePath ?? this.resourcePath,
      downloadUrl: downloadUrl ?? this.downloadUrl,
      hash: hash ?? this.hash,
      chapters: chapters,
      hls: hls ?? this.hls,
      totalBytes: totalBytes ?? this.totalBytes,
      downloadedBytes: downloadedBytes ?? this.downloadedBytes,
      bytesPerSecond: (status ?? this.status) == DownloadStatus.downloading
          ? bytesPerSecond ?? this.bytesPerSecond : null,
      status: status ?? this.status,
      error: status == DownloadStatus.pending ? null : error ?? this.error,
      partialValidator: status == DownloadStatus.completed ? null : partialValidator ?? this.partialValidator,
      createdAt: createdAt ?? this.createdAt,
      completedAt: completedAt ?? this.completedAt,
      workMetadata: workMetadata ?? this.workMetadata,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'workId': workId,
      'workTitle': workTitle,
      'fileName': fileName,
      if (resourcePath != null) 'resourcePath': resourcePath,
      // Host links may grant access via the path as well as the query.
      'downloadUrl': fromBrowser || isHls ? '' : downloadUrl,
      if (isHls) 'hls': hls,
      'hash': hash,
      if (chapters != null) 'chapters': chapters,
      'totalBytes': totalBytes,
      'downloadedBytes': downloadedBytes,
      'status': status.name,
      'error': error,
      if (fromBrowser && partialValidator != null) 'partialValidator': partialValidator,
      'createdAt': createdAt.toIso8601String(),
      'completedAt': completedAt?.toIso8601String(),
      // workMetadata 不序列化到 SharedPreferences，会从硬盘的 work_metadata.json 加载
    };
  }

  factory DownloadTask.fromJson(Map<String, dynamic> json) {
    final workId = json['workId'] as int;
    final fileName = json['fileName'] as String;
    final hash = json['hash'] as String?;
    final hls = json['hls'] is Map<String, dynamic> ? json['hls'] as Map<String, dynamic> : null;
    return DownloadTask(
      id: createId(workId: workId, hash: hash, fileName: fileName),
      workId: workId,
      workTitle: json['workTitle'] as String,
      fileName: fileName,
      resourcePath: json['resourcePath'] is String ? json['resourcePath'] : null,
      downloadUrl: hls != null || hash?.startsWith('ero_voice:browser:') == true ? '' : json['downloadUrl'] as String,
      hls: hls,
      hash: hash,
      chapters: json['chapters'] is Map<String, dynamic> ? json['chapters'] : null,
      totalBytes: json['totalBytes'] as int?,
      downloadedBytes: json['downloadedBytes'] as int? ?? 0,
      status: DownloadStatus.values.firstWhere(
        (e) => e.name == json['status'],
        orElse: () => DownloadStatus.pending,
      ),
      error: json['error'] as String?,
      partialValidator: json['partialValidator'] as String?,
      createdAt: DateTime.parse(json['createdAt'] as String),
      completedAt: json['completedAt'] != null
          ? DateTime.parse(json['completedAt'] as String)
          : null,
      // workMetadata 不从 SharedPreferences 加载，会在启动时从硬盘同步
      workMetadata: hls?['metadata'] as Map<String, dynamic>?,
    );
  }

  @override
  List<Object?> get props => [
        id,
        workId,
        workTitle,
        fileName,
        resourcePath,
        downloadUrl,
        hash,
        chapters,
        hls,
        totalBytes,
        downloadedBytes,
        bytesPerSecond,
        status,
        error,
        partialValidator,
        createdAt,
        completedAt,
        workMetadata,
      ];
}
