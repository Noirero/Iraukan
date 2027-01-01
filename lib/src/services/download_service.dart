import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show ValueNotifier, visibleForTesting;
import 'package:flutter/services.dart' show MethodChannel, PlatformException;
import 'package:path/path.dart' as p;

import '../models/download_task.dart';
import '../models/audio_track.dart';
import '../models/work.dart';
import '../sources/unified_source_service.dart';
import '../sources/unified_source_registry.dart';
import 'hls_transfer.dart';
import '../sources/unified_source_models.dart';
import '../utils/file_icon_utils.dart';
import '../utils/source_request_headers.dart';
import '../utils/string_utils.dart' show formatBytes, formatDuration;
import 'audio_file_url_resolver.dart';
import 'browser_transfer.dart';
import 'kikoflu_notification_service.dart';
import 'cache_service.dart';
import 'storage_service.dart';
import 'kikoeru_api_service.dart';
import 'download_path_service.dart';
import 'download_file_path_service.dart';
import 'ero_voice_file.dart';
import 'local_work_metadata_service.dart';
import 'log_service.dart';
import 'vpn_route.dart';

part 'hls_queue.dart';

final _log = LogService.instance;

typedef ArchiveProgress = ({String state, int value});

enum EnqueueResult {
  added, retried, pending, downloading, available, paused, unavailable;

  bool get queued => this == added || this == retried;
}

class DownloadService {
  static DownloadService? _instance;
  static DownloadService get instance => _instance ??= DownloadService._();

  DownloadService._();
  late final HlsQueue _hls = HlsQueue._(this);
  HlsQueue get hls => _hls;

  @visibleForTesting
  static DownloadService resetForTesting(HttpClientAdapter adapter, {bool autoExtract = false}) {
    final service = DownloadService._();
    service._autoExtract = autoExtract;
    service._dio.httpClientAdapter = adapter;
    return _instance = service;
  }

  final Map<String, CancelToken> _cancelTokens = {};
  // The user's original ad page is useful for a retry, never for persistence.
  final Map<String, String> _browserPages = {};
  final Map<String, MethodChannel> _approvedTabs = {};
  String? browserPage(DownloadTask task) => _browserPages[task.id];
  final Map<String, Future<void>> _runningDownloads = {};
  // Prevent two rapid addTask calls for the same file from both passing the
  // duplicate check while either call is waiting on the cache/filesystem.
  final Map<String, Future<EnqueueResult>> _pendingTaskAdds = {};
  final StreamController<List<DownloadTask>> _tasksController =
      StreamController<List<DownloadTask>>.broadcast();
  final List<DownloadTask> _tasks = [];
  final Dio _dio = Dio();
  final LocalWorkMetadataService _localMetadataService =
      const LocalWorkMetadataService();

  // 并发下载控制
  static const int _maxConcurrentDownloads = 20;
  int _activeDownloadCount = 0;
  bool _isProcessingQueue = false;
  bool _isDisposing = false;
  Future<void>? _initialization;
  bool _initialized = false;
  Uri? _server;
  String _token = '';
  final Set<String> _waitingForConnection = {};
  final Set<String> _restoredPending = {};

  // 用于延迟保存任务，避免频繁 I/O 操作
  Timer? _saveTimer;
  bool _needsSave = false;

  Stream<List<DownloadTask>> get tasksStream => _tasksController.stream;
  List<DownloadTask> get tasks => List.unmodifiable(_tasks);

  // 获取正在下载或等待下载的任务数量
  int get activeDownloadCount => _tasks
      .where(
        (task) =>
            task.status == DownloadStatus.downloading ||
            task.status == DownloadStatus.pending,
      )
      .length;

  // 检查是否有任务正在下载
  bool get hasActiveDownloads => activeDownloadCount > 0;

  static const String _tasksKey = 'download_tasks';

  Future<void> initialize() => _initialization ??= _initialize();

  bool _deferredStartup = false;
  bool get waitingForStorage => _deferredStartup;
  bool _scanning = false;
  int _fileOperations = 0;
  int _diskRevision = 0;
  int get diskRevision => _diskRevision;

  Future<void> _initialize() async {
    try {
      await DownloadPathService.recoverMove();
    } on Object {
      // The saved location remains authoritative even if cleanup must wait.
      _log.warning('Download move cleanup deferred', tag: 'Download');
    }
    try {
      await DownloadPathService.readableDirectory();
    } on FileSystemException {
      _deferredStartup = true;
      await _loadTasks();
      _emitTasks();
      return;
    }
    await _restoreQueue();
    try {
      await reloadMetadataFromDisk();
    } catch (e) {
      _log.error('Startup scan failed: ${e.runtimeType}', tag: 'Download');
    }
    _initialized = true;
    await _processQueue();
  }

  Future<void> _restoreQueue() async {
    await recoverMigration();
    await clearMigrationStages();
    _deferredStartup = false;
    await _loadTasks();
    // 恢复未完成的下载任务
    for (final task in _tasks.toList()) {
      if (task.isHls && task.status == DownloadStatus.downloading) {
        _updateTask(task.copyWith(status: DownloadStatus.pending));
      } else if (task.needsBrowser) {
        // Persisted progress is throttled. Recover the actual offset even
        // after an upgrade while the app was in the middle of a transfer.
        int? bytes;
        if (task.partialValidator != null) {
          try {
            final part = await _partial(task);
            if (await FileSystemEntity.type(part.path, followLinks: false) == FileSystemEntityType.file) {
              final length = await part.length();
              if (length > 0) bytes = length;
            }
          } on FileSystemException {
            // Storage may be temporarily unavailable. Keep the last progress.
          }
        }
        if (_tasks.any((current) => identical(task, current))) {
          _updateTask(task.copyWith(status: DownloadStatus.failed, downloadedBytes: bytes));
        }
      } else if (task.status == DownloadStatus.downloading) {
        _updateTask(task.copyWith(status: DownloadStatus.paused));
      } else if (task.status == DownloadStatus.pending) {
        _restoredPending.add(task.id);
      }
    }
  }

  bool get locationBusy => (!_deferredStartup && hasActiveDownloads) ||
      _scanning || _fileOperations > 0 || _extracting || _hls._adding.isNotEmpty ||
      _pendingTaskAdds.isNotEmpty || _runningDownloads.isNotEmpty;

  bool get migrationBusy => DownloadPathService.moving || locationBusy;

  Future<bool> get importPending async {
    final prefs = await StorageService.getPrefs();
    return prefs.containsKey(_migrationKey) || prefs.containsKey(_stagesKey);
  }

  // A transfer may be killed between directory renames and the queue write.
  // The durable queue fingerprint tells startup which generation to keep.
  static const _migrationKey = 'hiraukan_pending_work_swap';
  static const _stagesKey = 'hiraukan_import_stages';
  static final _stageName = RegExp(r'^\.transfer-[a-zA-Z0-9]+$');

  // Remember only directories allocated by this import. Never sweep a
  // user-selected download root by glob after a crash.
  Future<void> trackMigrationStages(Directory root, Iterable<Directory> stages) async {
    final prefs = await StorageService.getPrefs();
    if (DownloadPathService.moving || prefs.containsKey(_migrationKey) || prefs.containsKey(_stagesKey) ||
        !await prefs.setStringList(_stagesKey, [
          root.path, for (final stage in stages) p.basename(stage.path),
        ])) {
      throw const FileSystemException('Migration journal');
    }
  }

  Future<void> clearMigrationStages({Directory? originalRoot}) async {
    final prefs = await StorageService.getPrefs();
    final names = prefs.getStringList(_stagesKey);
    if (names == null || prefs.containsKey(_migrationKey)) return;
    final root = Directory(names.first);
    if (!await root.exists() || await FileSystemEntity.isLink(root.path) ||
        (originalRoot ?? await getDownloadDirectory()).path != root.path) {
      return;
    }
    for (final name in names.skip(1)) {
      if (!_stageName.hasMatch(name)) throw const FileSystemException('Unsafe stage');
      final stage = Directory(p.join(root.path, name));
      if (await FileSystemEntity.isLink(stage.path)) throw const FileSystemException('Unsafe stage');
      if (await stage.exists()) await stage.delete(recursive: true);
    }
    if (!await prefs.remove(_stagesKey)) throw const FileSystemException('Migration journal');
  }

  Future<void> recoverMigration() async {
    final prefs = await StorageService.getPrefs();
    final raw = prefs.getString(_migrationKey);
    if (raw == null) return;
    final record = jsonDecode(raw);
    final root = Directory(record['root'] as String);
    final name = record['stage'] as String;
    final target = record['target'] as String;
    if (!await root.exists() || root.path != (await getDownloadDirectory()).path || !_stageName.hasMatch(name) ||
        p.basename(target) != target || target == '.' || target == '..') {
      throw const FileSystemException('Migration storage unavailable');
    }
    final stage = Directory(p.join(root.path, name));
    final old = Directory(p.join(stage.path, 'old'));
    final next = Directory(p.join(stage.path, 'new'));
    final dir = Directory(p.join(root.path, target));
    for (final folder in [root, stage, old, next, dir]) {
      if (await FileSystemEntity.isLink(folder.path)) throw const FileSystemException('Unsafe folder');
    }
    final current = prefs.getString(_tasksKey) ?? '[]';
    final saved = sha256.convert(utf8.encode(current)).toString() == record['queue'];
    if (!await stage.exists()) throw const FileSystemException('Missing migration stage');
    if (!saved || await next.exists()) {
      if (!await next.exists() && await dir.exists()) await dir.rename(next.path);
      if (await old.exists()) await old.rename(dir.path);
    }
    if (!await prefs.remove(_migrationKey)) throw const FileSystemException('Migration journal');
    if (await stage.exists()) await stage.delete(recursive: true);
  }

  Future<void> installMigratedWork(Directory stage, Directory dir, int workId,
      List<DownloadTask> additions, List<DownloadTask> expected, {required bool replacing}) async {
    final prefs = await StorageService.getPrefs();
    final root = await getDownloadDirectory();
    final next = Directory(p.join(stage.path, 'new'));
    final before = _tasks.where((t) => t.workId == workId).toList();
    if (migrationBusy || prefs.containsKey(_migrationKey) ||
        root.path != stage.parent.path || root.path != dir.parent.path ||
        before.length != expected.length || !before.every(expected.contains) ||
        before.any((t) => t.status != DownloadStatus.completed)) {
      throw StateError('Downloads changed');
    }
    final merged = [..._tasks.where((t) => t.workId != workId), ...additions];
    final queue = jsonEncode(merged);
    if (!await prefs.setString(_migrationKey, jsonEncode({
      'stage': p.basename(stage.path), 'target': p.basename(dir.path), 'root': root.path,
      'queue': sha256.convert(utf8.encode(queue)).toString(),
    }))) {
      await prefs.reload();
      throw const FileSystemException('Migration journal');
    }
    try {
      if (migrationBusy || await dir.exists() != replacing || await FileSystemEntity.isLink(dir.path) ||
          await FileSystemEntity.isLink(stage.path) || await FileSystemEntity.isLink(next.path)) {
        throw StateError('Downloads changed');
      }
      if (replacing) await dir.rename(p.join(stage.path, 'old'));
      await next.rename(dir.path);
      if (!await prefs.setString(_tasksKey, queue)) throw const FileSystemException('Queue write');
      _tasks..clear()..addAll(merged);
      _emitTasks();
    } finally {
      await prefs.reload();
      await recoverMigration();
    }
  }

  // Storage is loaded before Riverpod restores the optional account. A null
  // server closes the gate during restoration, offline mode or loss of network.
  void updateSession({required String? host, String? token}) {
    _server = _serverUri(host);
    _token = token ?? '';
    if (_server != null) {
      _waitingForConnection.clear();
      unawaited(_processQueue());
    }
  }

  static Uri? _serverUri(String? host) => host == null || host.trim().isEmpty
      ? null
      : _httpUri(AudioFileUrlResolver.normalizeMediaHost(host.trim()));

  static Uri? _httpUri(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || !['http', 'https'].contains(uri.scheme) ||
        uri.host.isEmpty || uri.userInfo.isNotEmpty || uri.host.contains('%') ||
        uri.port <= 0 || uri.port > 65535) {
      return null;
    }
    return uri;
  }

  // The old picker appended account tokens even to public CDN links. Check
  // every decoded key, including duplicates, before accepting a replacement.
  static Iterable<String> _credentials(Uri uri) {
    const keys = {'token', 'access_token', 'auth_token', 'authorization', 'cookie'};
    return uri.queryParametersAll.entries
        .where((entry) => keys.contains(entry.key.toLowerCase()))
        .expand((entry) => entry.value);
  }

  bool _allowedOrigin(Uri uri, Uri? server, {Uri? previous}) {
    if (uri.origin == server?.origin) return true;
    if (uri.path.startsWith('/api/media/')) return false;
    try {
      if (_credentials(uri).isNotEmpty) return false;
      // A different query key must not make a copied account token public.
      final values = uri.queryParametersAll.values.expand((values) => values).toSet();
      if (_token.isNotEmpty && values.contains(_token)) return false;
      return previous == null ||
          !_credentials(previous).any((value) => value.isNotEmpty && values.contains(value));
    } on FormatException {
      return false;
    }
  }

  bool needsUrlRefresh(DownloadTask task, {String? host}) {
    final server = _server ?? _serverUri(host);
    final uri = _httpUri(task.downloadUrl);
    if (server == null || uri == null || uri.origin == server.origin) return false;
    try {
      return _credentials(uri).isNotEmpty;
    } on FormatException {
      return true;
    }
  }

  // Unified links are public resources. Never turn an extension URL into an
  // authenticated server request, even if it points back to the account host.
  bool acceptsPublicUrl(String url, {String? host}) {
    final uri = AudioFileUrlResolver.httpUri(url);
    return !_isDisposing && uri != null &&
        uri.origin != _server?.origin && uri.origin != _serverUri(host)?.origin &&
        _allowedOrigin(uri, null);
  }

  bool _eroVoice(String? hash) => hash?.startsWith('ero_voice:') == true;

  // The provider prefix survives a restart and a change of account.
  static bool isExtensionTask(DownloadTask task) => UnifiedSourceKind.values.any(
    (source) => source != UnifiedSourceKind.asmrOne &&
        task.hash?.startsWith('${source.id}:') == true,
  );

  Uri? _requestUri(DownloadTask task) {
    final server = _server;
    if (task.fromBrowser) {
      final uri = _httpUri(task.downloadUrl);
      return uri != null && EroVoiceFile.fileHost(uri) && acceptsPublicUrl(task.downloadUrl) ? uri : null;
    }
    if (server == null) return null;
    final url = task.downloadUrl;
    if (isExtensionTask(task)) {
      return acceptsPublicUrl(url) ? Uri.parse(url) : null;
    }
    final uri = url.startsWith('/api/media/')
        ? server.resolve(url)
        : _httpUri(url);
    if (uri == null || !_allowedOrigin(uri, server)) return null;
    if (uri.origin != server.origin) return uri;
    try {
      final query = uri.queryParametersAll;
      if (_token.isEmpty) {
        return query['token']?.any((value) => value.isNotEmpty) == true ? null : uri;
      }
      if (!query.containsKey('token') && !uri.path.startsWith('/api/media/')) return uri;
      return uri.replace(queryParameters: {...query, 'token': _token});
    } on FormatException {
      return null;
    }
  }

  // Native redirects can copy cookies to a subdomain. Check each hop and
  // never add credentials to an initially public CDN request.
  Future<void> _downloadFile(
    Uri source,
    String path, {
    bool publicFile = false,
    String? eroFile,
    CancelToken? cancelToken,
    ProgressCallback? onReceiveProgress,
  }) async {
    final server = _server;
    final headers = !publicFile && source.origin == server?.origin
        ? StorageService.serverCookieHeaders
        : null;
    var uri = source;
    for (var redirects = 0; ; redirects++) {
      try {
        final response = await _dio.download(
          uri.toString(),
          path,
          options: Options(
            headers: publicFile
                ? (redirects == 0 ? hentaiAsmrMediaHeaders(uri) : null)
                : (uri.origin == source.origin ? headers : null),
            followRedirects: false,
            receiveDataWhenStatusError: false,
          ),
          cancelToken: cancelToken,
          onReceiveProgress: onReceiveProgress,
        );
        if (cancelToken?.isCancelled == true) return;
        VpnRoute.requireOpen();
        final length = response.headers.value('content-encoding') == null
            ? int.tryParse(response.headers.value('content-length') ?? '')
            : null;
        if (response.statusCode == 206 || (length != null && await File(path).length() != length)) {
          throw const FormatException('Incomplete download');
        }
        if (publicFile && cancelToken?.isCancelled != true) {
          // An interstitial can return 200 even though no file was served.
          final type = response.headers
              .value('content-type')
              ?.split(';')
              .first
              .trim()
              .toLowerCase();
          final file = File(path);
          const rejected = {
            'text/html',
            'application/xhtml+xml',
            'application/json',
            'application/vnd.apple.mpegurl',
            'application/x-mpegurl',
          };
          if (rejected.contains(type) ||
              await file.length() == 0 ||
              (eroFile != null &&
                  (response.statusCode != 200 ||
                      !await EroVoiceFile.valid(
                        file,
                        eroFile,
                        expectedBytes: response.headers.value('content-encoding') == null
                            ? int.tryParse(response.headers.value('content-length') ?? '')
                            : null,
                      )))) {
            await file.delete();
            throw const FormatException('No downloadable resource');
          }
        }
        return;
      } on DioException catch (error) {
        final response = error.response;
        if (redirects >= 5 || !const {301, 302, 303, 307, 308}.contains(response?.statusCode)) {
          rethrow;
        }
        final location = response?.headers.value('location');
        if (location == null || location.isEmpty) rethrow;
        final next = Uri.tryParse(location);
        if (next == null) rethrow;
        final target = _httpUri(uri.resolveUri(next).toString());
        if (target == null ||
            (eroFile != null && uri.scheme == 'https' && target.scheme != 'https') ||
            (publicFile && !acceptsPublicUrl(target.toString())) ||
            !_allowedOrigin(target, server, previous: source)) {
          rethrow;
        }
        uri = target;
      }
    }
  }

  Future<Directory> _getDownloadDirectory() async {
    // 使用 DownloadPathService 获取下载目录（支持自定义路径）
    return await DownloadPathService.getDownloadDirectory();
  }

  // 公开方法，用于获取下载根目录
  Future<Directory> getDownloadDirectory() async {
    return _getDownloadDirectory();
  }

  Future<String> _getWorkDownloadDirectory(int workId) async {
    final downloadDir = await _getDownloadDirectory();
    final workDir = Directory(p.join(downloadDir.path, workId.toString()));
    if (!await workDir.exists()) {
      await workDir.create();
    }
    return workDir.path;
  }

  File _workMetadataFile(Directory workDir) {
    return File(
      p.join(workDir.path, LocalWorkMetadataService.metadataFileName),
    );
  }

  Directory _workDirectoryForMetadata(
    Directory downloadDir,
    int workId,
    Map<String, dynamic>? metadata,
  ) {
    final localDirName =
        metadata?[LocalWorkMetadataService.localWorkDirNameKey];
    if (localDirName is String && localDirName.trim().isNotEmpty) {
      final relativeDir = DownloadFilePathService.normalizeRelativePath(
        localDirName,
      );
      if (relativeDir.isNotEmpty) {
        return Directory(
          DownloadFilePathService.localPathForRelativePath(
            rootPath: downloadDir.path,
            relativePath: relativeDir,
          ),
        );
      }
    }

    return Directory(p.join(downloadDir.path, workId.toString()));
  }

  Future<Directory> getWorkDirectory(
    int workId, {
    Map<String, dynamic>? metadata,
  }) async {
    final downloadDir = await _getDownloadDirectory();
    if (metadata != null) {
      return _workDirectoryForMetadata(downloadDir, workId, metadata);
    }

    final loadedMetadata = await _loadWorkMetadata(workId);
    return _workDirectoryForMetadata(downloadDir, workId, loadedMetadata);
  }

  String? localCoverPathForMetadata(
    Directory workDir,
    Map<String, dynamic>? metadata,
  ) {
    final relativeCoverPath = metadata?['localCoverPath'];
    if (relativeCoverPath is! String || relativeCoverPath.trim().isEmpty) {
      return null;
    }

    return DownloadFilePathService.localPathForRelativePath(
      rootPath: workDir.path,
      relativePath: relativeCoverPath,
    );
  }

  Future<void> _ensureDirectoryWritable(Directory directory) async {
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }

    final probe = File(
      p.join(
        directory.path,
        '.kikoflu_write_test_${DateTime.now().microsecondsSinceEpoch}',
      ),
    );
    try {
      await probe.writeAsString('ok', flush: true);
      await probe.delete();
    } catch (e) {
      throw FileSystemException(
        '无法写入下载目录，请检查外置存储权限或重新选择下载路径',
        directory.path,
        e is FileSystemException ? e.osError : null,
      );
    }
  }

  // 下载封面图片到本地
  Future<String?> _downloadCoverImage(
    int workId,
    String coverUrl, {
    String? workDirPath,
  }) async {
    try {
      final workDir = workDirPath ?? await _getWorkDownloadDirectory(workId);
      final coverFile = File(
        DownloadFilePathService.localPathForRelativePath(
          rootPath: workDir,
          relativePath: 'cover.jpg',
        ),
      );

      // 如果已存在则不重复下载
      if (await coverFile.exists()) {
        return coverFile.path;
      }

      // 下载图片
      final uri = _httpUri(coverUrl);
      if (uri == null || uri.origin != _server?.origin) return null;
      await _downloadFile(uri, coverFile.path);
      return coverFile.path;
    } catch (_) {
      _log.error('下载封面图片失败: workId=$workId', tag: 'Download');
      return null;
    }
  }

  // 保存作品元数据到硬盘。元数据先落盘，封面再后台补齐，避免封面请求影响离线详情。
  Future<void> _saveWorkMetadata(
    int workId,
    Map<String, dynamic> metadata,
    String? coverUrl,
  ) async {
    try {
      final workDir = Directory(await _getWorkDownloadDirectory(workId));
      final metadataToSave = Map<String, dynamic>.from(metadata);
      if (_metadataIdAsPositiveInt(metadataToSave['id']) == null) {
        metadataToSave['id'] = workId;
      }
      metadataToSave[LocalWorkMetadataService.localWorkDirNameKey] = p.basename(
        workDir.path,
      );

      final metadataFile = _workMetadataFile(workDir);
      await metadataFile.writeAsString(jsonEncode(metadataToSave), flush: true);
      _log.debug(
        '已保存作品元数据: workId=$workId, path=${metadataFile.path}, '
        'children=${(metadataToSave['children'] as List?)?.length ?? 0}',
        tag: 'Download',
      );

      if (coverUrl != null && coverUrl.isNotEmpty) {
        unawaited(
          _saveCoverForMetadata(
            workId: workId,
            workDir: workDir,
            coverUrl: coverUrl,
            metadata: metadataToSave,
          ),
        );
      }
    } catch (e) {
      _log.error('保存作品元数据失败: ${e.runtimeType}', tag: 'Download');
    }
  }

  Future<void> _saveCoverForMetadata({
    required int workId,
    required Directory workDir,
    required String coverUrl,
    required Map<String, dynamic> metadata,
  }) async {
    final localCoverPath = await _downloadCoverImage(
      workId,
      coverUrl,
      workDirPath: workDir.path,
    );
    if (localCoverPath == null) return;

    try {
      final updatedMetadata = Map<String, dynamic>.from(metadata)
        ..['localCoverPath'] = 'cover.jpg';
      await _workMetadataFile(
        workDir,
      ).writeAsString(jsonEncode(updatedMetadata), flush: true);
      _log.debug('已更新作品封面元数据: workId=$workId', tag: 'Download');
    } catch (e) {
      _log.error('更新作品封面元数据失败: ${e.runtimeType}', tag: 'Download');
    }
  }

  // 从硬盘读取作品元数据
  Future<Map<String, dynamic>?> _loadWorkMetadata(int workId) async {
    try {
      final workDir = await _findExistingWorkDirectory(workId);
      if (workDir == null) {
        _log.warning('未找到作品目录，无法加载元数据: workId=$workId', tag: 'Download');
        return null;
      }

      final metadataFile = _workMetadataFile(workDir);

      if (await metadataFile.exists()) {
        final content = await metadataFile.readAsString();
        final metadata = jsonDecode(content) as Map<String, dynamic>;
        if (_metadataIdAsPositiveInt(metadata['id']) == null) {
          metadata['id'] = workId;
        }
        metadata[LocalWorkMetadataService.localWorkDirNameKey] = p.basename(
          workDir.path,
        );
        _log.debug(
          '已从磁盘加载元数据: workId=$workId, dir=${p.basename(workDir.path)}, '
          'metadataId=${metadata['id']}, sourceId=${metadata['source_id']}, '
          'children=${(metadata['children'] as List?)?.length ?? 0}',
          tag: 'Download',
        );

        // 迁移旧的绝对路径为相对路径
        if (metadata.containsKey('localCoverPath')) {
          final coverPath = metadata['localCoverPath'] as String?;
          if (coverPath != null && p.isAbsolute(coverPath)) {
            // 如果包含路径分隔符，说明是绝对路径，转换为相对路径
            metadata['localCoverPath'] = 'cover.jpg';
            // 保存更新后的元数据
            await metadataFile.writeAsString(jsonEncode(metadata));
            _log.info('已迁移作品 $workId 的封面路径为相对路径', tag: 'Download');
          }
        }

        return metadata;
      }
      _log.warning(
        '作品目录存在但缺少 work_metadata.json: workId=$workId, dir=${workDir.path}',
        tag: 'Download',
      );
    } catch (e) {
      _log.error('读取作品元数据失败: ${e.runtimeType}', tag: 'Download');
    }
    return null;
  }

  Future<Directory?> _findExistingWorkDirectory(int workId) async {
    final downloadDir = await _getDownloadDirectory();
    if (workId < 0) {
      if (!_tasks.any((t) => t.workId == workId && isExtensionTask(t))) return null;
      final dir = Directory(p.join(downloadDir.path, '$workId'));
      return await FileSystemEntity.type(dir.path, followLinks: false) == FileSystemEntityType.directory
          ? dir : null;
    }
    if (!await downloadDir.exists()) {
      _log.warning('下载根目录不存在: ${downloadDir.path}', tag: 'Download');
      return null;
    }

    Directory? fallback;
    await for (final entity in downloadDir.list(followLinks: false)) {
      if (entity is! Directory) continue;

      final parsed = _localMetadataService.parseWorkFolder(entity);
      if (parsed?.id != workId) continue;

      if (p.basename(entity.path) == workId.toString()) {
        _log.debug(
          '匹配作品目录: workId=$workId, dir=${entity.path}, exact=true',
          tag: 'Download',
        );
        return entity;
      }
      fallback ??= entity;
    }

    if (fallback != null) {
      _log.debug(
        '匹配作品目录: workId=$workId, dir=${fallback.path}, exact=false',
        tag: 'Download',
      );
    }
    return fallback;
  }

  int? _metadataIdAsPositiveInt(dynamic value) {
    final parsed = value is int ? value : int.tryParse(value?.toString() ?? '');
    if (parsed == null || parsed <= 0) return null;
    return parsed;
  }

  // 获取作品元数据（公共方法，优先从内存读取，否则从硬盘读取）
  Future<Map<String, dynamic>?> getWorkMetadata(int workId) async {
    // 先尝试从任务中获取
    final task = _tasks.firstWhere(
      (t) => t.workId == workId && t.workMetadata != null,
      orElse: () => DownloadTask(
        id: '',
        workId: 0,
        workTitle: '',
        fileName: '',
        downloadUrl: '',
        createdAt: DateTime.now(),
      ),
    );

    if (task.id.isNotEmpty && task.workMetadata != null) {
      _log.debug(
        '从内存任务获取元数据: workId=$workId, task=${task.id}, '
        'metadataId=${task.workMetadata?['id']}, sourceId=${task.workMetadata?['source_id']}',
        tag: 'Download',
      );
      return task.workMetadata;
    }

    // 如果内存中没有，从硬盘读取
    _log.info('内存任务无元数据，尝试从磁盘恢复: workId=$workId', tag: 'Download');
    return await _loadWorkMetadata(workId);
  }

  String _taskIdentity({
    required int workId,
    required String? hash,
    required String fileName,
  }) {
    return DownloadTask.createId(
      workId: workId,
      hash: hash,
      fileName: fileName,
    );
  }

  String _taskIdentityForTask(DownloadTask task) {
    return _taskIdentity(
      workId: task.workId,
      hash: task.hash,
      fileName: task.fileName,
    );
  }

  DownloadTask? _findTask({
    required int workId,
    required String? hash,
    required String fileName,
  }) {
    final identity = _taskIdentity(
      workId: workId,
      hash: hash,
      fileName: fileName,
    );
    for (final task in _tasks) {
      if (_taskIdentityForTask(task) == identity) return task;
    }
    return null;
  }

  // 添加下载任务
  Future<EnqueueResult> addBrowserDownload({
    required int workId,
    required String workTitle,
    required String name,
    required String url,
    String? page,
    int? size,
    MethodChannel? approvedTab,
  }) async {
    final uri = AudioFileUrlResolver.httpUri(url);
    if (uri == null || !EroVoiceFile.fileHost(uri) || !acceptsPublicUrl(url) ||
        !EroVoiceFile.supportedName(name) || VpnRoute.blocked) {
      return EnqueueResult.unavailable;
    }
    final key = EroVoiceFile.key(uri);
    final hash = 'ero_voice:browser:$key';
    final existing = _tasks.where((t) => t.workId == workId && t.hash == hash).firstOrNull;
    final fileName = existing?.fileName ?? _eroPath(key, name);
    if (EroVoiceFile.extension(fileName) != EroVoiceFile.extension(name)) {
      return EnqueueResult.unavailable;
    }
    final id = _taskIdentity(workId: workId, hash: hash, fileName: fileName);
    if (approvedTab != null && !_pendingTaskAdds.containsKey(id) &&
        (existing == null || existing.status == DownloadStatus.failed || existing.status == DownloadStatus.paused)) {
      _approvedTabs[id] = approvedTab;
    }
    final result = await addTask(
      workId: workId,
      workTitle: workTitle,
      fileName: fileName,
      hash: hash,
      downloadUrl: url,
      totalBytes: size ?? existing?.totalBytes,
    );
    if (result == EnqueueResult.unavailable || result == EnqueueResult.available) _approvedTabs.remove(id);
    if (page != null && result != EnqueueResult.unavailable) {
      final task = _tasks.where((t) => t.workId == workId && t.hash == hash).firstOrNull;
      if (task != null && task.status != DownloadStatus.completed) _browserPages[task.id] = page;
    }
    if (result == EnqueueResult.paused && existing != null) {
      await resumeTask(existing.id);
      return EnqueueResult.retried;
    }
    return result;
  }

  Future<int?> availableBytes() async {
    try {
      return await freeSpace((await _getDownloadDirectory()).path);
    } on FileSystemException {
      return null;
    }
  }

  Future<void> restartBrowserTask(DownloadTask task) async {
    if (!task.fromBrowser || task.needsBrowser || task.error != 'restart') return;
    await _waitForRunningDownload(task.id);
    final part = await _partial(task);
    if (!_tasks.any((t) => identical(t, task))) return;
    if (part.existsSync()) part.deleteSync();
    _updateTask(task.copyWith(status: DownloadStatus.paused, downloadedBytes: 0, partialValidator: 'none'));
    await resumeTask(task.id);
  }

  Future<File> _partial(DownloadTask task) async => File(
    '${DownloadFilePathService.localPathForRelativePath(
      rootPath: await _getWorkDownloadDirectory(task.workId), relativePath: task.fileName,
    )}.browser.downloading',
  );

  String _eroPath(String key, String name) =>
      'EroVoice/${DownloadFilePathService.safePathSegment('${key.substring(0, 16)}-$name')}';

  // Reserve the name without overwriting an existing orphan or a second
  // transfer. Only the short publication step runs on the caller's isolate.
  void _publishNew(File copy, File file) {
    file.createSync(exclusive: true);
    try {
      copy.renameSync(file.path);
    } on FileSystemException {
      file.deleteSync();
      rethrow;
    }
  }

  // Copy rather than move the user's file. Only the validated private copy
  // becomes a completed task. A renamed copy has the same content identity.
  Future<EnqueueResult> importEroVoice({
    required int workId,
    required String workTitle,
    required String name,
    required File source,
    required int size,
    void Function(DownloadTask)? onReady,
  }) async {
    if (DownloadPathService.moving || _deferredStartup) return EnqueueResult.unavailable;
    _fileOperations++;
    try {
      return await _importEroVoice(workId, workTitle, name, source, size, onReady);
    } on FileSystemException {
      return EnqueueResult.unavailable;
    } finally {
      _fileOperations--;
    }
  }

  Future<EnqueueResult> _importEroVoice(int workId, String workTitle, String name,
      File source, int size, void Function(DownloadTask)? onReady) async {
    if (_isDisposing || !EroVoiceFile.supportedName(name) || size <= 0 ||
        !await EroVoiceFile.valid(source, name, expectedBytes: size, incoming: true)) {
      return EnqueueResult.unavailable;
    }
    final root = await _getWorkDownloadDirectory(workId);
    final folder = Directory(p.join(root, 'EroVoice'));
    await folder.create(recursive: true);
    final scratch = await folder.createTemp('.import-');
    try {
      final copy = await source.copy(p.join(scratch.path, 'file.downloading'));
      if (!await EroVoiceFile.valid(copy, name, expectedBytes: size, incoming: true)) {
        return EnqueueResult.unavailable;
      }
      final key = (await sha256.bind(copy.openRead()).first).toString();
      final hash = 'ero_voice:import:$key';
      final path = _eroPath(key, name);
      final file = File(p.join(root, path));
      for (final task in tasks) {
        if (task.workId != workId || !_eroVoice(task.hash) ||
            task.status != DownloadStatus.completed || task.totalBytes != size) {
          continue;
        }
        final local = await getDownloadedFilePath(workId, task.hash);
        if (local != null && (task.hash == hash ||
            (await sha256.bind(File(local).openRead()).first).toString() == key)) {
          onReady?.call(task);
          return EnqueueResult.available;
        }
      }
      if (await file.exists() || _isDisposing || _tasks.any((t) =>
          t.workId == workId && (t.hash == hash || t.fileName == path))) {
        return EnqueueResult.unavailable;
      }
      final task = DownloadTask(
        id: DownloadTask.createId(workId: workId, hash: hash, fileName: path),
        workId: workId, workTitle: workTitle, hash: hash, fileName: path,
        downloadUrl: '', status: DownloadStatus.completed,
        totalBytes: size, downloadedBytes: size,
        createdAt: DateTime.now(), completedAt: DateTime.now(),
      );
      _publishNew(copy, file);
      _tasks.add(task);
      if (_autoExtract && task.canExtract) queueExtraction(task);
      _emitTasks();
      await _saveTasks();
      onReady?.call(task);
      return EnqueueResult.added;
    } finally {
      await scratch.delete(recursive: true);
    }
  }

  bool _extracting = false, _cancelExtraction = false;
  bool _autoExtract = Platform.isAndroid;
  final _archives = <String, ValueNotifier<ArchiveProgress>>{};
  Future<void> _unpacking = Future.value();

  ValueNotifier<ArchiveProgress>? archiveProgress(DownloadTask task) => _archives[task.id];

  // Both the picker and the transfer queue hand off to this worker. A route
  // can be closed or replaced without losing progress or owning the job.
  void queueExtraction(DownloadTask task) {
    if (_isDisposing || !task.canExtract || !_tasks.contains(task)) return;
    final job = _archives.putIfAbsent(task.id, () => ValueNotifier<ArchiveProgress>((state: 'new', value: 0)));
    if (const {'queued', 'running'}.contains(job.value.state)) return;
    job.value = (state: 'queued', value: 0);
    _emitTasks();
    _unpacking = _unpacking.then((_) async {
      if (_isDisposing || _archives[task.id] != job || !_tasks.contains(task)) return;
      try {
        final free = await availableBytes();
        if (free != null && free <= storageReserve) throw PlatformException(code: 'space');
        if (_isDisposing || _archives[task.id] != job || !_tasks.contains(task)) return;
        job.value = (state: 'running', value: 0);
        final added = await extractAudio(task, (bytes) => job.value = (state: 'running', value: bytes));
        job.value = (state: 'done', value: added);
      } catch (e) {
        job.value = (state: e is PlatformException ? e.code : e is FileSystemException ? 'storage' : 'invalid', value: 0);
      }
    });
  }

  Future<void> cancelExtraction() async {
    if (!_extracting) return;
    _cancelExtraction = true;
    try {
      await downloadTools.invokeMethod<void>('cancel');
    } catch (_) {
      // The Dart publication guard still rejects the staged results.
    }
  }

  Future<int?> importEroVoiceFolder({
    required int workId,
    required String workTitle,
    required void Function(int) progress,
  }) {
    // Don't launch a picker after the user has left the requesting screen.
    if (_extracting || _archives.values.any((job) => job.value.state == 'queued')) {
      return Future.error(PlatformException(code: 'busy'));
    }
    final result = _unpacking.then((_) => _stageResources(workId, workTitle, progress));
    // Failure is reported to the picker, not to subsequent archive jobs.
    _unpacking = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<int> extractAudio(DownloadTask archive, void Function(int) progress) async {
    if (!archive.canExtract || !_tasks.contains(archive)) throw const FormatException();
    return (await _stageResources(archive.workId, archive.workTitle, progress, archive: archive))!;
  }

  Future<int?> _stageResources(int workId, String workTitle, void Function(int) progress, {
    DownloadTask? archive,
  }) async {
    if (_extracting || DownloadPathService.moving || _deferredStartup) throw PlatformException(code: 'busy');
    _extracting = true;
    _cancelExtraction = false;
    Directory? scratch;
    void check() {
      if (_cancelExtraction || _isDisposing || (archive != null && !_tasks.contains(archive))) {
        throw PlatformException(code: 'cancelled');
      }
    }
    try {
      check();
      final source = archive == null ? null : await getDownloadedFilePath(workId, archive.hash);
      if (archive != null && source == null) throw PlatformException(code: 'storage');
      final root = await _getWorkDownloadDirectory(workId);
      final folder = Directory(p.join(root, 'EroVoice'));
      await folder.create(recursive: true);
      if (await FileSystemEntity.isLink(folder.path)) throw PlatformException(code: 'unsafe');
      scratch = await folder.createTemp('.unpack-');
      downloadTools.setMethodCallHandler((call) async {
        if (call.method == 'progress') progress(call.arguments as int);
      });
      check();
      final files = await downloadTools.invokeMapMethod<String, String>(
        archive == null ? 'pickFolder' : 'extract', {if (source != null) 'source': source, 'temp': scratch.path},
      );
      check();
      if (archive == null && files == null) return null;
      if (files == null || files.isEmpty || files.length > 4096) throw const FormatException();
      final pending = <DownloadTask, File>{};
      final restoredPaths = <DownloadTask, String>{};
      final known = <String>{};
      var audioFound = false;
      // Preserve the first archive member's identity on duplicate content.
      final entries = files.entries.toList();
      if (archive == null) entries.sort((a, b) => a.value.compareTo(b.value));
      for (final entry in entries) {
        check();
        if (!RegExp(r'^\d+\.downloading$').hasMatch(entry.key) ||
            !EroVoiceFile.resource(entry.value)) {
          throw PlatformException(code: 'unsafe');
        }
        final name = entry.value.split('/').last;
        final audio = EroVoiceFile.audio.contains(EroVoiceFile.extension(name));
        final file = File(p.join(scratch.path, entry.key));
        if (await FileSystemEntity.type(file.path, followLinks: false) != FileSystemEntityType.file) {
          throw PlatformException(code: 'unsafe');
        }
        if (!await EroVoiceFile.valid(file, name, incoming: true, localResource: true)) {
          if (!audio) continue; // A non-previewable bonus cannot invalidate the tracks.
          throw PlatformException(code: 'audio');
        }
        if (audio) audioFound = true;
        final size = await file.length();
        final digest = await sha256.bind(file.openRead().map((chunk) {
          check();
          return chunk;
        })).first;
        final key = digest.toString();
        if (!known.add(key)) continue;
        final hash = 'ero_voice:import:$key';
        var duplicate = false;
        for (final task in tasks) {
          if (task.workId != workId || !_eroVoice(task.hash) ||
              task.totalBytes != size || task.status != DownloadStatus.completed) {
            continue;
          }
          if (task.hash != hash && task.hash!.startsWith('ero_voice:import:')) continue;
          final local = await getDownloadedFilePath(task.workId, task.hash);
          if (local != null && await sha256.bind(File(local).openRead().map((chunk) {
                check();
                return chunk;
              })).first == digest) {
            duplicate = true;
            if (task.hash == hash && task.resourcePath == null) restoredPaths[task] = entry.value;
            break;
          }
        }
        if (duplicate) continue;
        final path = _eroPath(key, name.replaceAll(RegExp(r'[?&#=]'), '_'));
        pending[DownloadTask(
          id: DownloadTask.createId(workId: workId, hash: hash, fileName: path),
          workId: workId, workTitle: workTitle, fileName: path, resourcePath: entry.value,
          hash: hash, downloadUrl: '', totalBytes: size, downloadedBytes: size,
          createdAt: DateTime.now(), completedAt: DateTime.now(), status: DownloadStatus.completed,
        )] = file;
      }
      check();
      if (!audioFound) throw PlatformException(code: 'empty');
      if (restoredPaths.keys.any((t) => !_tasks.contains(t))) throw PlatformException(code: 'cancelled');
      // Publish only after every member passed. Never replace an existing file.
      final published = <File>[];
      try {
        for (final entry in pending.entries) {
          final task = entry.key;
          if (_tasks.any((t) => t.id == task.id ||
              (t.workId == task.workId && t.fileName == task.fileName))) {
            throw const FormatException();
          }
          final output = File(p.join(root, task.fileName));
          _publishNew(entry.value, output);
          published.add(output);
        }
      } catch (_) {
        for (final output in published) {
          output.deleteSync();
        }
        rethrow;
      }
      for (final entry in restoredPaths.entries) {
        final index = _tasks.indexOf(entry.key);
        _tasks[index] = _tasks[index].copyWith(resourcePath: entry.value);
      }
      _tasks.addAll(pending.keys);
      _emitTasks();
      // Don't offer to delete the original if the offline index didn't persist.
      await _saveTasks(requireSuccess: true);
      return pending.keys.where((t) => EroVoiceFile.audio.contains(EroVoiceFile.extension(t.fileName))).length;
    } finally {
      downloadTools.setMethodCallHandler(null);
      _extracting = false;
      if (scratch != null) await scratch.delete(recursive: true);
    }
  }

  Future<EnqueueResult> addTask({
    required int workId,
    required String workTitle,
    required String fileName,
    required String downloadUrl,
    required String? hash,
    String? sourceHost,
    int? totalBytes,
    Map<String, dynamic>? workMetadata,
    String? coverUrl,
    String? relativePath, // 相对路径，用于按文件树组织
    Map<String, dynamic>? chapters,
  }) {
    hash = hash?.trim();
    if (_isDisposing || DownloadPathService.moving || _deferredStartup || hash == null || hash.isEmpty) {
      return Future.value(EnqueueResult.unavailable);
    }
    final safeFileName = relativePath != null && relativePath.isNotEmpty
        ? '${DownloadFilePathService.safeRelativePath(relativePath)}/'
              '${DownloadFilePathService.safePathSegment(fileName)}'
        : DownloadFilePathService.safeRelativePath(fileName);

    final identity = _taskIdentity(
      workId: workId,
      hash: hash,
      fileName: safeFileName,
    );
    final inFlight = _pendingTaskAdds[identity];
    if (inFlight != null) {
      return inFlight.then((result) {
        if (!result.queued) return result;
        final current = _tasks.where((t) => t.id == identity).firstOrNull;
        return _existingResult(current?.status);
      });
    }

    final operation = _addTaskInternal(
      workId: workId,
      workTitle: workTitle,
      fileName: safeFileName,
      downloadUrl: downloadUrl,
      chapters: chapters,
      hash: hash,
      sourceHost: sourceHost,
      totalBytes: totalBytes,
      workMetadata: workMetadata,
      coverUrl: coverUrl,
    ).onError<FileSystemException>((error, _) {
      _log.warning('Could not prepare local file for work $workId', tag: 'Download');
      return EnqueueResult.unavailable;
    });
    _pendingTaskAdds[identity] = operation;
    unawaited(
      operation.then<void>(
        (_) {
          if (identical(_pendingTaskAdds[identity], operation)) {
            _pendingTaskAdds.remove(identity);
          }
        },
        onError: (Object error, StackTrace stackTrace) {
          if (identical(_pendingTaskAdds[identity], operation)) {
            _pendingTaskAdds.remove(identity);
          }
        },
      ),
    );
    return operation;
  }

  EnqueueResult _existingResult(DownloadStatus? status) => switch (status) {
    DownloadStatus.pending => EnqueueResult.pending,
    DownloadStatus.downloading => EnqueueResult.downloading,
    DownloadStatus.paused => EnqueueResult.paused,
    DownloadStatus.completed => EnqueueResult.available,
    _ => EnqueueResult.unavailable,
  };

  Future<EnqueueResult> _addTaskInternal({
    Map<String, dynamic>? chapters,
    required int workId,
    required String workTitle,
    required String fileName,
    required String downloadUrl,
    required String hash,
    required String? sourceHost,
    int? totalBytes,
    Map<String, dynamic>? workMetadata,
    String? coverUrl,
  }) async {
    // 检查是否已存在
    final existingTask = _findTask(workId: workId, hash: hash, fileName: fileName);
    final uri = _httpUri(downloadUrl);
    final ero = _eroVoice(hash);
    final validUrl =
        uri != null &&
        (!ero || acceptsPublicUrl(downloadUrl, host: sourceHost)) &&
        _allowedOrigin(
          uri,
          _server ?? _serverUri(sourceHost),
          previous: existingTask == null ? null : _httpUri(existingTask.downloadUrl),
        );

    if (existingTask != null) {
      if (existingTask.status == DownloadStatus.completed) {
        if (await getDownloadedFilePath(workId, hash) != null) {
          if (existingTask.workMetadata == null && workMetadata != null) {
            _updateTask(existingTask.copyWith(workMetadata: workMetadata), immediate: true);
            await _saveWorkMetadata(workId, workMetadata, coverUrl);
          }
          return EnqueueResult.available;
        }
      } else if (existingTask.status == DownloadStatus.pending ||
          existingTask.status == DownloadStatus.paused) {
        final missingUrl =
            _httpUri(existingTask.downloadUrl) == null &&
            !existingTask.downloadUrl.startsWith('/api/media/');
        if (missingUrl ||
            needsUrlRefresh(existingTask, host: sourceHost) ||
            (ero && downloadUrl != existingTask.downloadUrl)) {
          if (!validUrl) return EnqueueResult.unavailable;
          _updateTask(existingTask.copyWith(downloadUrl: downloadUrl), immediate: true);
          if (existingTask.status == DownloadStatus.pending) {
            _waitingForConnection.remove(existingTask.id);
            unawaited(_processQueue());
          }
        }
        return _existingResult(existingTask.status);
      } else if (existingTask.status != DownloadStatus.failed) {
        return _existingResult(existingTask.status);
      } else if (!validUrl && needsUrlRefresh(existingTask, host: sourceHost)) {
        return EnqueueResult.unavailable;
      }
    }

    // Existing pending/paused rows can refresh their URL without disk I/O.
    // Check storage before a new transfer or cache copy can replace a row.
    await DownloadPathService.readableDirectory();
    // EroVoice has no streaming cache. Only a verified download can complete it.
    final cachedPath = ero
        ? null
        : await CacheService.getCachedAudioFile(hash) ??
              await CacheService.getCachedFileResource(
                workId: workId,
                hash: hash,
                fileType: fileName.split('.').last.toLowerCase(),
              );
    int? cachedBytes;
    if (cachedPath != null) {
      final cached = File(cachedPath);
      final target = File(DownloadFilePathService.localPathForRelativePath(
        rootPath: await _getWorkDownloadDirectory(workId),
        relativePath: fileName,
      ));
      final length = await cached.length();
      if (length > 0) {
        if (await target.exists()) return EnqueueResult.unavailable;
        await target.parent.create(recursive: true);
        final temp = await cached.copy('${target.path}.downloading');
        if (await temp.length() != length) return EnqueueResult.unavailable;
        await temp.rename(target.path);
        cachedBytes = length;
      }
    }
    // Resume or Delete can win while checking the cache. Never replace a
    // newer state with the stale failed/completed snapshot.
    final current = _findTask(workId: workId, hash: hash, fileName: fileName);
    if (!identical(current, existingTask)) return _existingResult(current?.status);
    if (cachedBytes == null && !validUrl) {
      return EnqueueResult.unavailable;
    }

    final task = DownloadTask(
      id: _taskIdentity(
        workId: workId,
        hash: hash,
        fileName: fileName,
      ),
      workId: workId,
      workTitle: workTitle,
      fileName: fileName,
      downloadUrl: downloadUrl,
      hash: hash,
      totalBytes: cachedBytes ?? totalBytes,
      partialValidator: existingTask?.partialValidator,
      downloadedBytes: cachedBytes ?? (existingTask?.fromBrowser == true ? existingTask!.downloadedBytes : 0),
      status: cachedBytes == null ? DownloadStatus.pending : DownloadStatus.completed,
      completedAt: cachedBytes == null ? null : DateTime.now(),
      createdAt: existingTask?.createdAt ?? DateTime.now(),
      workMetadata: workMetadata ?? existingTask?.workMetadata,
      chapters: chapters ?? existingTask?.chapters,
    );

    if (existingTask == null) {
      _tasks.add(task);
    } else {
      _tasks[_tasks.indexOf(existingTask)] = task;
    }
    _emitTasks();

    // 添加任务后立即保存
    await _saveTasks();

    // 保存作品元数据到硬盘
    if (workMetadata != null) {
      await _saveWorkMetadata(workId, workMetadata, coverUrl);
    }

    if (cachedBytes != null) return EnqueueResult.available;
    unawaited(_processQueue());
    return existingTask?.status == DownloadStatus.failed
        ? EnqueueResult.retried
        : EnqueueResult.added;
  }

  /// 处理下载队列：确保活跃下载数不超过上限
  Future<void> _processQueue() async {
    if (VpnRoute.blocked || !_initialized || _isDisposing || _isProcessingQueue ||
        DownloadPathService.moving) return;
    _isProcessingQueue = true;
    try {
      // 获取所有等待中的任务
      final pendingTasks = _tasks
          .where((t) => t.status == DownloadStatus.pending)
          .toList();

      if (pendingTasks.isNotEmpty) {
        final custom = DownloadPathService.getCustomPath();
        if (custom != null && custom.isNotEmpty && !Directory(custom).existsSync()) return;
        _log.debug(
          '调度下载队列: ${pendingTasks.length} 个等待中, $_activeDownloadCount/$_maxConcurrentDownloads 个进行中',
          tag: 'Download',
        );
      }

      for (final task in pendingTasks) {
        if (_activeDownloadCount >= _maxConcurrentDownloads) break;
        if (_runningDownloads.containsKey(task.id) ||
            _waitingForConnection.contains(task.id) ||
            (task.isHls ? !_hls.ready : _requestUri(task) == null)) {
          continue;
        }
        _activeDownloadCount++;
        final download = task.isHls ? _hls.start(task) : _startDownload(task);
        _runningDownloads[task.id] = download;
        unawaited(_finishDownload(task.id, download));
      }
    } finally {
      _isProcessingQueue = false;
    }
  }

  Future<void> _finishDownload(String taskId, Future<void> download) async {
    try {
      await download;
    } catch (e) {
      // _startDownload normally records its own failures. This also covers
      // setup errors that occur before its main try/catch block.
      _log.error('下载任务异常退出: ${e.runtimeType}', tag: 'Download');
      final task = _tasks.cast<DownloadTask?>().firstWhere(
        (candidate) => candidate?.id == taskId,
        orElse: () => null,
      );
      if (task?.status == DownloadStatus.downloading) {
        _updateTask(
          task!.copyWith(status: DownloadStatus.failed, error: task.fromBrowser ? 'storage' : e.runtimeType.toString()),
          immediate: true,
        );
      }
    } finally {
      if (identical(_runningDownloads[taskId], download)) {
        _runningDownloads.remove(taskId);
      }
      _activeDownloadCount--;
      if (!_isDisposing) {
        unawaited(_processQueue()); // 完成后继续调度
      }
    }
  }

  Future<void> _waitForRunningDownload(String taskId) async {
    final download = _runningDownloads[taskId];
    if (download == null) return;
    try {
      await download;
    } catch (_) {
      // The download service records the failure; resume can still retry it.
    }
  }

  void _markTaskFailedIfCurrent(String taskId, Object error) {
    final currentTask = _tasks.cast<DownloadTask?>().firstWhere(
      (candidate) => candidate?.id == taskId,
      orElse: () => null,
    );
    if (currentTask?.status == DownloadStatus.downloading) {
      _updateTask(
        currentTask!.copyWith(
          status: DownloadStatus.failed,
          error: error.toString(),
        ),
        immediate: true,
      );
    }
  }

  Future<void> _startDownload(DownloadTask task) async {
    final currentTask = _tasks.cast<DownloadTask?>().firstWhere(
      (candidate) => candidate?.id == task.id,
      orElse: () => null,
    );
    if (currentTask == null || currentTask.status != DownloadStatus.pending) {
      return;
    }
    task = currentTask;
    final approvedTab = _approvedTabs.remove(task.id);

    if (!task.fromBrowser) {
      _log.info('开始下载: ${task.fileName} (workId: ${task.workId})', tag: 'Download');
    }

    _updateTask(
      task.copyWith(status: DownloadStatus.downloading),
      immediate: true,
    );

    final workDir = await _getWorkDownloadDirectory(task.workId);
    await _ensureDirectoryWritable(Directory(workDir));
    // 使用fileName中的路径信息（如果包含/）
    final filePath = DownloadFilePathService.localPathForRelativePath(
      rootPath: workDir,
      relativePath: task.fileName,
    );
    final tempFilePath = task.fromBrowser
        ? '$filePath.browser.downloading'
        : '$filePath.downloading';
    final file = File(filePath);
    final tempFile = File(tempFilePath);

    if (!task.fromBrowser) {
      _log.debug('下载路径: filePath=$filePath, tempFile=$tempFilePath', tag: 'Download');
    }

    // 确保父目录存在
    await file.parent.create(recursive: true);

    final latestTask = _tasks.cast<DownloadTask?>().firstWhere(
      (candidate) => candidate?.id == task.id,
      orElse: () => null,
    );
    if (latestTask == null || latestTask.status != DownloadStatus.downloading) {
      return;
    }

    final cancelToken = CancelToken();
    _cancelTokens[task.id] = cancelToken;

    var keepPart = task.partialValidator != null;
    var createdPart = false;
    try {
      if (task.fromBrowser && (await file.exists() || _tasks.any((t) =>
          t.id != task.id && t.workId == task.workId && t.fileName == task.fileName))) {
        throw const FileSystemException('Destination occupied');
      }
      if (task.fromBrowser) {
        if (task.downloadedBytes > 0 && (!await tempFile.exists() || await tempFile.length() == 0)) {
          throw TransferFailure.restart;
        }
        if (!keepPart || !await tempFile.exists()) {
          await tempFile.create(exclusive: true);
          createdPart = true;
        } else if (await FileSystemEntity.type(tempFile.path, followLinks: false) != FileSystemEntityType.file) {
          throw const FileSystemException('Invalid partial');
        }
      }
      // 先检查缓存中是否已有此文件
      if (!_eroVoice(task.hash) && task.hash != null && task.hash!.isNotEmpty) {
        final fileType = task.fileName.split('.').last.toLowerCase();
        final cachedPath = await CacheService.getCachedFileResource(
          workId: task.workId,
          hash: task.hash!,
          fileType: fileType,
        );

        if (cachedPath != null) {
          // 缓存存在,直接复制文件
          _log.info('从缓存复制文件: $cachedPath -> $filePath', tag: 'Download');
          final cachedFile = File(cachedPath);
          if (await cachedFile.exists() && await cachedFile.length() > 0) {
            if (cancelToken.isCancelled) return;
            await cachedFile.copy(filePath);

            final completedTask = task.copyWith(
              status: DownloadStatus.completed,
              completedAt: DateTime.now(),
              downloadedBytes: await file.length(),
              totalBytes: await file.length(),
            );
            if (!cancelToken.isCancelled) _updateTask(completedTask, immediate: true);
            return;
          }
        }
      }

      // 缓存不存在,从网络下载
      // 节流：限制进度更新频率
      int lastUpdateTime = 0;
      final elapsed = Stopwatch();
      int offset = 0;
      const updateInterval = 500; // 500ms 更新一次
      int? firstReportedTotal; // 记录首次收到的total，用于诊断进度跳变

      if (cancelToken.isCancelled) return;
      final uri = _requestUri(task);
      if (uri == null) {
        _updateTask(task.copyWith(status: DownloadStatus.pending), immediate: true);
        return;
      }

      // 下载到临时文件，完成后再重命名
      void reportProgress(int received, int total) {
          if (total != -1 || task.fromBrowser) {
            // 诊断：检测服务器报告的总大小是否变化（可能导致进度条跳变）
            if (firstReportedTotal == null) {
              firstReportedTotal = total;
              if (!task.fromBrowser && task.totalBytes != null &&
                  task.totalBytes! > 0 &&
                  task.totalBytes != total) {
                _log.warning(
                  '服务器报告的文件大小($total)与任务记录的大小(${task.totalBytes})不一致: ${task.fileName}',
                  tag: 'Download',
                );
              }
            } else if (!task.fromBrowser && firstReportedTotal != total) {
              _log.warning(
                '下载过程中文件总大小发生变化: $firstReportedTotal -> $total (${task.fileName})',
                tag: 'Download',
              );
              firstReportedTotal = total;
            }

            final now = DateTime.now().millisecondsSinceEpoch;
            // 只在间隔足够时才更新，避免过于频繁的更新
            if (now - lastUpdateTime > updateInterval || received == total) {
              lastUpdateTime = now;
              final currentTask = _tasks.cast<DownloadTask?>().firstWhere(
                (candidate) => candidate?.id == task.id,
                orElse: () => null,
              );
              if (currentTask?.status == DownloadStatus.downloading) {
                _updateTask(
                  currentTask!.copyWith(
                    downloadedBytes: received,
                    totalBytes: total > 0 ? total : null,
                    bytesPerSecond: elapsed.elapsedMilliseconds < 1000
                        ? null : (received - offset) * 1000 ~/ elapsed.elapsedMilliseconds,
                  ),
                ); // 不立即保存，使用延迟保存
              }
            }
          }
      }
      if (task.fromBrowser) {
        offset = tempFile.lengthSync();
        elapsed.start();
        await transferBrowserFile(
          client: _dio, source: uri, file: tempFile, name: task.fileName,
          approvedTab: approvedTab,
          expected: task.totalBytes, validator: task.partialValidator,
          allowed: acceptsPublicUrl, cancel: cancelToken, progress: reportProgress,
          saveValidator: (tag) {
            keepPart = true;
            final current = _tasks.where((t) => t.id == task.id).firstOrNull;
            if (current != null && !cancelToken.isCancelled) {
              _updateTask(current.copyWith(partialValidator: tag), immediate: true);
            }
          },
        );
      } else {
        await _downloadFile(
          uri, tempFilePath, publicFile: isExtensionTask(task),
          eroFile: _eroVoice(task.hash) ? task.fileName : null,
          cancelToken: cancelToken, onReceiveProgress: reportProgress,
        );
      }

      // 下载完成，重命名临时文件为最终文件
      if (cancelToken.isCancelled) return;
      VpnRoute.requireOpen();
      if (task.fromBrowser) {
        if ((task.totalBytes ?? 0) > 0 && tempFile.lengthSync() != task.totalBytes) {
          throw const FormatException('File size changed');
        }
        _publishNew(tempFile, file);
      } else {
        await tempFile.rename(filePath);
      }
      final localBytes = task.fromBrowser ? file.lengthSync() : await file.length();
      if (cancelToken.isCancelled) return;

      if (!task.fromBrowser) _log.info('下载完成: ${task.fileName}', tag: 'Download');

      // 从 _tasks 获取当前版本以保留进度数据
      final currentTask = _tasks.firstWhere(
        (t) => t.id == task.id,
        orElse: () => task,
      );
      final completedTask = currentTask.copyWith(
        downloadUrl: task.fromBrowser ? '' : null,
        status: DownloadStatus.completed,
        completedAt: DateTime.now(),
        downloadedBytes: localBytes,
        totalBytes: localBytes,
      );
      _updateTask(completedTask, immediate: true); // 完成时立即保存
      if (_autoExtract && completedTask.canExtract) queueExtraction(completedTask);
    } catch (e) {
      if (task.fromBrowser && !(e is DioException && e.type == DioExceptionType.cancel)) {
        if (cancelToken.isCancelled) return;
        final failure = switch (e) {
          TransferFailure failure => failure,
          FileSystemException() => TransferFailure.storage,
          PlatformException() => TransferFailure.route,
          _ => TransferFailure.interrupted,
        };
        final current = _tasks.where((t) => t.id == task.id).firstOrNull;
        if (current?.status == DownloadStatus.downloading) {
          final bytes = keepPart ? tempFile.statSync().size : -1;
          _updateTask(current!.copyWith(
            status: DownloadStatus.failed,
            downloadedBytes: bytes > 0 ? bytes : null,
            downloadUrl: failure == TransferFailure.expired ? '' : null,
            error: failure.name,
          ), immediate: true);
        }
      } else if (e is DioException && e.type == DioExceptionType.cancel) {
        if (!task.fromBrowser) _log.info('下载已取消: ${task.fileName}', tag: 'Download');
        final currentTask = _tasks.cast<DownloadTask?>().firstWhere(
          (candidate) => candidate?.id == task.id,
          orElse: () => null,
        );
        // A pause/resume or delete may have changed the state while Dio was
        // unwinding. Do not overwrite that newer state with a stale snapshot.
        if (currentTask?.status == DownloadStatus.downloading) {
          _updateTask(
            currentTask!.copyWith(status: DownloadStatus.paused),
            immediate: true,
          );
        }
      } else if (e is DioException) {
        if (cancelToken.isCancelled) return;
        // A network interface can come up before DNS or the account does.
        // Wait for a readiness signal or Resume, not the worker's own refill.
        if (_restoredPending.contains(task.id) &&
            !(_eroVoice(task.hash) && const {401, 403}.contains(e.response?.statusCode)) &&
            (e.type == DioExceptionType.connectionError ||
                e.type == DioExceptionType.connectionTimeout ||
                e.type == DioExceptionType.receiveTimeout ||
                const {401, 403, 502, 503, 504}.contains(e.response?.statusCode))) {
          _waitingForConnection.add(task.id);
          _updateTask(task.copyWith(status: DownloadStatus.pending), immediate: true);
        } else {
          // Adapter messages can echo the full URL, including credentials.
          _markTaskFailedIfCurrent(task.id, e.response?.statusCode == null
              ? e.type.name
              : 'HTTP ${e.response!.statusCode}');
        }
      } else {
        _log.error('下载失败: workId=${task.workId}, ${e.runtimeType}', tag: 'Download');
        _markTaskFailedIfCurrent(task.id, e.runtimeType);
      }
    } finally {
      if (identical(_cancelTokens[task.id], cancelToken)) {
        _cancelTokens.remove(task.id);
      }
      if (createdPart && !keepPart && await tempFile.exists()) await tempFile.delete();
    }
  }

  Future<void> pauseTask(String taskId) async {
    final task = _tasks.cast<DownloadTask?>().firstWhere(
      (candidate) => candidate?.id == taskId,
      orElse: () => null,
    );
    if (task == null ||
        (task.status != DownloadStatus.downloading &&
            task.status != DownloadStatus.pending)) {
      return;
    }

    // Mark pending tasks as paused as well, otherwise the queue can start
    // them after the user has requested a pause.
    _updateTask(task.copyWith(status: DownloadStatus.paused), immediate: true);
    final token = _cancelTokens[taskId];
    if (token != null) {
      token.cancel();
    }
  }

  Future<void> pauseTasks(Iterable<String> taskIds) async {
    final ids = taskIds.toSet();
    var changed = false;
    for (final task in _tasks.where((task) => ids.contains(task.id)).toList()) {
      if (task.status != DownloadStatus.downloading &&
          task.status != DownloadStatus.pending) {
        continue;
      }

      _updateTask(task.copyWith(status: DownloadStatus.paused));
      _cancelTokens[task.id]?.cancel();
      changed = true;
    }

    if (changed) {
      _saveTimer?.cancel();
      _saveTimer = null;
      _needsSave = false;
      await _saveTasks();
    }
  }

  Future<void> resumeTask(String taskId) => resumeTasks([taskId]);

  // Resume has no picker URL. Only use the original public link if the
  // cached API tree corroborates both the file identity and the old suffix.
  String? _originalCdnUrl(DownloadTask task, List<dynamic> tracks) {
    for (final item in tracks.whereType<Map>()) {
      final children = item['children'];
      if (children is List) {
        final nested = _originalCdnUrl(task, children);
        if (nested != null) return nested;
        continue;
      }
      final url = item['mediaStreamUrl'];
      if (url is! String || item['hash'] != task.hash) continue;
      final uri = _httpUri(url);
      if (uri == null || !_allowedOrigin(uri, _server, previous: _httpUri(task.downloadUrl))) {
        continue;
      }
      final separator = uri.hasQuery ? '&' : '?';
      final prefix = '$url${separator}token=';
      if (task.downloadUrl.startsWith(prefix) &&
          !task.downloadUrl.substring(prefix.length).contains('&')) {
        return url;
      }
    }
    return null;
  }

  Future<void> resumeTasks(Iterable<String> taskIds) async {
    if (DownloadPathService.moving || _deferredStartup) return;
    final ids = taskIds.toSet();
    final selected = _tasks.where((task) =>
        ids.contains(task.id) &&
        !task.needsBrowser &&
        (task.status == DownloadStatus.paused ||
            task.status == DownloadStatus.failed ||
            task.status == DownloadStatus.pending)).toList();
    if (selected.isEmpty) return;
    await Future.wait([
      for (final task in selected)
        if (_runningDownloads.containsKey(task.id)) _waitForRunningDownload(task.id),
      for (final task in selected)
        if (_pendingTaskAdds[task.id] case final add?) add.then<void>((_) {}),
    ]);
    final tracks = <int, List<dynamic>>{};
    for (final task in selected) {
      if (!needsUrlRefresh(task) || tracks.containsKey(task.workId)) continue;
      final json = await CacheService.getCachedWorkTracks(task.workId);
      try {
        final items = json == null ? null : jsonDecode(json);
        tracks[task.workId] = items is List ? items : const [];
      } on FormatException {
        tracks[task.workId] = const [];
      }
    }
    if (DownloadPathService.moving) return;
    var changed = false;
    for (final task in selected) {
      if (!_tasks.any((current) => identical(task, current))) continue;
      String? replacement;
      if (needsUrlRefresh(task)) {
        if (task.hash == null || task.hash!.trim().isEmpty) continue;
        replacement = _originalCdnUrl(task, tracks[task.workId] ?? const []);
        if (replacement == null) continue;
      }
      _waitingForConnection.remove(task.id);
      if (task.status == DownloadStatus.pending && replacement == null) continue;
      if (task.status != DownloadStatus.pending) _restoredPending.remove(task.id);
      _updateTask(task.copyWith(status: DownloadStatus.pending, downloadUrl: replacement));
      changed = true;
    }

    if (changed) {
      _saveTimer?.cancel();
      _saveTimer = null;
      _needsSave = false;
      await _saveTasks();
    }
    unawaited(_processQueue());
  }

  Future<void> deleteTask(String taskId) async {
    if (DownloadPathService.moving || _deferredStartup) return;
    _fileOperations++;
    try {
      await _deleteTask(taskId);
    } finally {
      _fileOperations--;
    }
  }

  Future<void> _deleteTask(String taskId) async {
    final task = _tasks.cast<DownloadTask?>().firstWhere(
      (candidate) => candidate?.id == taskId,
      orElse: () => null,
    );
    if (task == null) return;
    final workId = task.workId;

    if (task.isHls) {
      await pauseTask(taskId);
      await _waitForRunningDownload(taskId);
      if (task.status != DownloadStatus.completed &&
          _tasks.any((t) => t.id == taskId && t.status == DownloadStatus.completed)) {
        return;
      }
      await _hls.clean(task);
      final prior = task.hls!['prior'];
      if (task.status != DownloadStatus.completed && prior is Map<String, dynamic>) {
        _updateTask(DownloadTask.fromJson(prior), immediate: true);
        return;
      }
    }
    if (_archives[task.id]?.value.state == 'running') await cancelExtraction();
    // A cancellation during directory setup must also stop the worker
    // before it has created its CancelToken.
    if (task.fromBrowser && task.status == DownloadStatus.downloading) {
      _updateTask(task.copyWith(status: DownloadStatus.paused));
    }
    // 取消下载
    final token = _cancelTokens[taskId];
    if (token != null) {
      token.cancel();
      _cancelTokens.remove(taskId);
    }
    if (task.fromBrowser && task.status != DownloadStatus.completed) {
      await _waitForRunningDownload(taskId);
      if (task.partialValidator != null) {
        final partial = await _partial(task);
        if (await partial.exists()) await partial.delete();
      }
      if (_tasks.any((t) => t.id == taskId && t.status == DownloadStatus.completed)) return;
      if (Platform.isAndroid) await KikoFluNotificationService.instance.clearBrowserTask(task.id);
    }

    // 删除文件
    if (task.status == DownloadStatus.completed) {
      final workDir = await _getWorkDownloadDirectory(workId);
      final file = File(
        DownloadFilePathService.localPathForRelativePath(
          rootPath: workDir,
          relativePath: task.fileName,
        ),
      );
      if (await file.exists()) {
        await file.delete();
      }
    }

    // 从任务列表中移除
    _tasks.removeWhere((t) => t.id == taskId);
    _browserPages.remove(taskId);
    _approvedTabs.remove(taskId);
    _archives.remove(taskId);
    if (task.status == DownloadStatus.completed && _eroVoice(task.hash) && !task.canExtract) {
      // A previous success is no longer proof that all audio still exists.
      for (final archive in _tasks.where((t) => t.workId == workId && t.canExtract)) {
        if (_archives[archive.id]?.value.state == 'done') _archives.remove(archive.id);
      }
    }
    _waitingForConnection.remove(taskId);
    _restoredPending.remove(taskId);

    // 检查该作品是否还有其他任务
    final remainingTasks = _tasks.where((t) => t.workId == workId).toList();
    if (remainingTasks.isEmpty && !task.fromBrowser && !task.isHls && task.hash?.startsWith('ero_voice:import:') != true) {
      // 如果没有其他任务了，删除整个作品文件夹
      try {
        final workDir = await _getWorkDownloadDirectory(workId);
        final dir = Directory(workDir);
        if (await dir.exists()) {
          await dir.delete(recursive: true);
          _log.info('已删除作品文件夹: $workDir', tag: 'Download');
        }
      } catch (e) {
        _log.error('删除作品文件夹失败: $e', tag: 'Download');
      }
    }

    await _saveTasks();
    _emitTasks();
  }

  /// 删除单个文件（用于离线详情页）
  /// 删除后会清理空文件夹并同步任务列表
  Future<void> deleteFile(
    int workId,
    String relativePath, {
    String? workDirPath,
  }) async {
    if (DownloadPathService.moving || _deferredStartup) throw const FileSystemException('Location busy');
    _fileOperations++;
    try {
      final workDir = workDirPath ?? await _getWorkDownloadDirectory(workId);
      final file = File(
        DownloadFilePathService.localPathForRelativePath(
          rootPath: workDir,
          relativePath: relativePath,
        ),
      );

      if (!await file.exists()) {
        throw Exception('文件不存在');
      }

      // 删除文件
      await file.delete();
      _log.info('已删除文件: $relativePath', tag: 'Download');

      // 清理空文件夹
      await _cleanEmptyDirectories(file.parent, workDir);

      // 从任务列表中移除对应的任务
      _tasks.removeWhere(
        (t) =>
            t.workId == workId &&
            t.fileName == relativePath &&
            t.status == DownloadStatus.completed,
      );

      // 检查该作品是否还有其他文件
      final workDirObj = Directory(workDir);
      if (await workDirObj.exists()) {
        final contents = await workDirObj.list().toList();
        // 只剩下 metadata 和 cover 文件时，删除整个作品文件夹
        final hasOtherFiles = contents.any((entity) {
          final name = entity.path.split(Platform.pathSeparator).last;
          return !LocalWorkMetadataService.shouldSkipMetadataFile(
            name,
            isRoot: true,
          );
        });

        if (!hasOtherFiles) {
          await workDirObj.delete(recursive: true);
          _log.info('作品文件夹已空，已删除: $workDir', tag: 'Download');
          // 删除所有相关任务
          _tasks.removeWhere((t) => t.workId == workId);
        }
      }

      await _saveTasks();
      _emitTasks();
    } catch (e) {
      _log.error('删除文件失败: $e', tag: 'Download');
      rethrow;
    } finally {
      _fileOperations--;
    }
  }

  /// 递归清理空文件夹
  Future<void> _cleanEmptyDirectories(Directory dir, String workDir) async {
    try {
      // 不要删除作品根目录
      if (dir.path == workDir) {
        return;
      }

      // 检查目录是否为空
      final contents = await dir.list().toList();
      if (contents.isEmpty) {
        _log.debug('清理空文件夹: ${dir.path}', tag: 'Download');
        await dir.delete();

        // 递归检查父目录
        await _cleanEmptyDirectories(dir.parent, workDir);
      }
    } catch (e) {
      _log.error('清理空文件夹失败: $e', tag: 'Download');
    }
  }

  Future<List<DownloadTask>> getWorkTasks(int workId) async {
    return _tasks.where((t) => t.workId == workId).toList();
  }

  Future<String?> getDownloadedFilePath(int workId, String? hash) async {
    if (hash == null || hash.trim().isEmpty) return null;

    final task = _tasks.where((t) =>
        t.workId == workId &&
        t.hash?.trim() == hash.trim() &&
        t.status == DownloadStatus.completed).singleOrNull;
    if (task == null || task.fileName.endsWith('.downloading')) return null;

    Directory workDir;
    try {
      workDir = _workDirectoryForMetadata(await _getDownloadDirectory(), workId, task.workMetadata);
    } on FileSystemException {
      return null;
    }
    // Restored task names may use different separators or ./ for one file.
    String destination(DownloadTask item) => DownloadFilePathService.localPathForRelativePath(
      rootPath: workDir.path, relativePath: item.fileName,
    );
    final file = File(destination(task));
    if (!_tasks.contains(task) || _tasks.any((other) =>
        other.workId == workId && other.id != task.id && destination(other) == file.path)) {
      return null;
    }
    return await _completeFile(file, task) ? file.path : null;
  }

  // Downloads also supports imported files without a remote hash. Index the
  // exact relative paths in this work, never a display title or basename.
  Future<bool> Function(String) offlineFileCheck(int workId, String workDir) {
    return _offlineFileCheck(_tasks.where((t) => t.workId == workId), workDir);
  }

  // Index all claims once for a library refresh, including unfinished tasks
  // which may conflict with a completed download.
  Future<bool> Function(String) Function(int, String) libraryFileChecks() {
    final byWork = <int, List<DownloadTask>>{};
    for (final task in _tasks) {
      (byWork[task.workId] ??= []).add(task);
    }
    return (id, root) => _offlineFileCheck(byWork[id] ?? const [], root, requireTask: true);
  }

  Future<bool> Function(String) _offlineFileCheck(
    Iterable<DownloadTask> tasks, String workDir, {bool requireTask = false}
  ) {
    final byPath = <String, DownloadTask?>{};
    for (final task in tasks) {
      final path = DownloadFilePathService.localPathForRelativePath(
        rootPath: workDir, relativePath: task.fileName,
      );
      // A shared destination cannot establish which provider owns the bytes.
      byPath[path] = byPath.containsKey(path) ? null : task;
    }
    return (path) async {
      if (path.endsWith('.downloading')) return File(path).exists();
      final task = byPath[path];
      if (task == null && (requireTask || byPath.containsKey(path))) return false;
      return _completeFile(File(path), task);
    };
  }

  Future<bool> _completeFile(File file, DownloadTask? task) async {
    if (task != null && task.status != DownloadStatus.completed) return false;
    final stat = await file.stat();
    if (stat.type != FileSystemEntityType.file ||
        stat.size <= 0 ||
        await File('${file.path}.downloading').exists()) {
      return false;
    }
    if (task == null) return true;
    final expected = task.totalBytes ?? task.downloadedBytes;
    if (expected > 0 && stat.size != expected) return false;
    if (task.isHls) return _hls.valid(file, task);
    return !_eroVoice(task.hash) ||
        await EroVoiceFile.valid(file, task.fileName, expectedBytes: task.totalBytes,
            localResource: task.resourcePath != null && task.hash!.startsWith('ero_voice:import:'));
  }

  void _updateTask(DownloadTask updatedTask, {bool immediate = false}) {
    final index = _tasks.indexWhere((t) => t.id == updatedTask.id);
    if (index != -1) {
      if (updatedTask.status == DownloadStatus.completed ||
          updatedTask.status == DownloadStatus.failed) {
        _restoredPending.remove(updatedTask.id);
      }
      if (updatedTask.status != DownloadStatus.pending && _tasks[index].status != updatedTask.status) {
        _approvedTabs.remove(updatedTask.id);
      }
      _tasks[index] = updatedTask;
      if (updatedTask.status == DownloadStatus.completed) _browserPages.remove(updatedTask.id);
      if (updatedTask.fromBrowser && Platform.isAndroid) {
        unawaited(KikoFluNotificationService.instance.browserTask(updatedTask));
      }
      _emitTasks();

      // 对于下载进度更新，使用延迟保存避免频繁 I/O
      if (immediate) {
        _saveTasks();
      } else {
        _scheduleDelayedSave();
      }
    }
  }

  // 延迟保存，避免频繁的 I/O 操作
  void _scheduleDelayedSave() {
    _needsSave = true;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(seconds: 2), () {
      if (_needsSave) {
        _saveTasks();
        _needsSave = false;
      }
    });
  }

  // 升级旧版本的作品文件夹（尝试从 API 获取元数据）
  Future<void> _upgradeOldWorkFolders(Map<int, Directory> workFolders) async {
    for (final entry in workFolders.entries) {
      final workId = entry.key;
      final workDir = entry.value;

      // 检查是否已有元数据文件
      final metadataFile = _workMetadataFile(workDir);
      if (await metadataFile.exists()) {
        continue; // 已有元数据，跳过
      }

      // An external download is not a legacy native package. Let the disk
      // scan build its tree locally rather than fetching a native mirror.
      final tasks = _tasks.where((task) => task.workId == workId);
      if (tasks.isNotEmpty && tasks.every(isExtensionTask)) continue;

      _log.info('发现本地作品文件夹，尝试补全元数据: RJ$workId', tag: 'Download');

      try {
        // 创建 API 服务实例尝试获取元数据
        final apiService = KikoeruApiService();

        // 获取作品详情
        final workData = await apiService.getWork(workId);

        // 获取文件树
        final tracks = await apiService.getWorkTracks(workId);

        // 将 tracks 转换为 children 格式并添加到 workData
        workData['children'] = tracks;

        // 保存元数据（使用相对路径）
        workData[LocalWorkMetadataService.localWorkDirNameKey] = p.basename(
          workDir.path,
        );
        workData['localCoverPath'] = 'cover.jpg';
        await metadataFile.writeAsString(jsonEncode(workData));
        _log.info('已保存作品元数据: RJ$workId', tag: 'Download');

        // 下载封面（使用高清封面 URL）
        final host = StorageService.getString('server_host') ?? '';
        final token = StorageService.getString('auth_token') ?? '';

        if (host.isNotEmpty) {
          String normalizedHost = host;
          if (!host.startsWith('http://') && !host.startsWith('https://')) {
            normalizedHost = 'https://$host';
          }

          final coverUrl = token.isNotEmpty
              ? '$normalizedHost/api/cover/$workId?token=$token'
              : '$normalizedHost/api/cover/$workId';

          await _downloadCoverImage(
            workId,
            coverUrl,
            workDirPath: workDir.path,
          );
          _log.info('已下载作品封面: RJ$workId', tag: 'Download');
        }

        // 尝试组织文件树结构
        await _organizeFilesIntoTree(workId, workDir, tracks);

        _log.info('作品升级成功: RJ$workId', tag: 'Download');
      } catch (e) {
        _log.warning('在线补全作品元数据失败，改用本地基础元数据 RJ$workId: ${e.runtimeType}', tag: 'Download');
        try {
          final importedMetadata = await _localMetadataService
              .loadImportedMetadata(workDir: workDir, workId: workId);
          final fallbackMetadata = await _localMetadataService
              .buildFallbackMetadata(
                workId: workId,
                workDir: workDir,
                directoryName: p.basename(workDir.path),
                existingMetadata: importedMetadata,
              );
          await metadataFile.writeAsString(jsonEncode(fallbackMetadata));
          _log.info('已生成本地作品基础元数据: RJ$workId', tag: 'Download');
        } catch (fallbackError) {
          _log.error(
            '生成本地作品基础元数据失败 RJ$workId: ${fallbackError.runtimeType}',
            tag: 'Download',
          );
        }
      }
    }
  }

  // 将扁平的文件结构组织成树形结构
  Future<void> _organizeFilesIntoTree(
    int workId,
    Directory workDir,
    List<dynamic> tracks,
  ) async {
    try {
      // 构建文件树映射：hash -> 相对路径
      final Map<String, String> hashToPath = {};

      void buildPathMap(List<dynamic> items, String parentPath) {
        for (final item in items) {
          final type = item['type'] as String?;
          final title =
              item['title'] as String? ?? item['name'] as String? ?? '';
          final hash = item['hash'] as String?;

          if (type == 'folder') {
            // 文件夹，递归处理子项
            final folderPath = parentPath.isEmpty
                ? title
                : '$parentPath/$title';
            final children = item['children'] as List<dynamic>?;
            if (children != null) {
              buildPathMap(children, folderPath);
            }
          } else if (hash != null) {
            // 文件，记录路径映射
            final filePath = parentPath.isEmpty ? title : '$parentPath/$title';
            hashToPath[hash] = filePath;
          }
        }
      }

      buildPathMap(tracks, '');

      // 扫描工作目录中的所有文件
      await for (final entity in workDir.list()) {
        if (entity is File) {
          final fileName = entity.path.split(Platform.pathSeparator).last;

          // 跳过元数据和封面文件
          if (fileName == 'work_metadata.json' || fileName == 'cover.jpg') {
            continue;
          }

          // 尝试从文件树中找到对应的路径
          String? targetPath;
          for (final entry in hashToPath.entries) {
            final expectedFileName = entry.value.split('/').last;
            if (expectedFileName == fileName) {
              targetPath = entry.value;
              break;
            }
          }

          // 如果找到了对应路径且包含目录，则移动文件
          if (targetPath != null && targetPath.contains('/')) {
            final targetFile = File(
              DownloadFilePathService.localPathForRelativePath(
                rootPath: workDir.path,
                relativePath: DownloadFilePathService.safeRelativePath(
                  targetPath,
                ),
              ),
            );

            // 创建目标目录
            await targetFile.parent.create(recursive: true);

            // 移动文件
            try {
              await entity.rename(targetFile.path);
              _log.info('文件已重新组织: $fileName -> $targetPath', tag: 'Download');
            } catch (e) {
              // 如果 rename 失败（跨文件系统），尝试复制后删除
              await entity.copy(targetFile.path);
              await entity.delete();
              _log.info(
                '文件已复制并重新组织: $fileName -> $targetPath',
                tag: 'Download',
              );
            }
          }
        }
      }

      _log.info('文件树结构组织完成: RJ$workId', tag: 'Download');
    } catch (e) {
      _log.error('组织文件树失败 RJ$workId: $e', tag: 'Download');
      // 失败不影响继续运行
    }
  }

  /// 同步磁盘文件到 work_metadata.json 的 children 文件树
  /// 确保手动添加的文件也能在离线浏览器中正确显示
  Future<void> _syncFileTreeWithDisk(int workId, Directory workDir) async {
    // 1. 收集磁盘上所有实际文件的相对路径
    final diskFiles = <String, File>{};

    Future<void> collectFiles(Directory dir, String relativePath) async {
      await for (final entity in dir.list()) {
        if (entity is File) {
          final fileName = entity.path.split(Platform.pathSeparator).last;
          // 跳过元数据、封面和临时下载文件
          if (LocalWorkMetadataService.shouldSkipMetadataFile(
            fileName,
            isRoot: relativePath.isEmpty,
          )) {
            continue;
          }
          final fullName = relativePath.isEmpty
              ? fileName
              : '$relativePath/$fileName';
          diskFiles[fullName] = entity;
        } else if (entity is Directory) {
          final dirName = entity.path.split(Platform.pathSeparator).last;
          final subPath = relativePath.isEmpty
              ? dirName
              : '$relativePath/$dirName';
          await collectFiles(entity, subPath);
        }
      }
    }

    await collectFiles(workDir, '');
    if (diskFiles.isEmpty) return;

    // 2. 加载现有元数据
    final metadataFile = _workMetadataFile(workDir);
    Map<String, dynamic>? metadata;

    if (await metadataFile.exists()) {
      try {
        metadata =
            jsonDecode(await metadataFile.readAsString())
                as Map<String, dynamic>;
      } catch (e) {
        _log.error('读取元数据失败: RJ$workId, ${e.runtimeType}', tag: 'Download');
      }
    }

    bool metadataCreated = false;
    bool metadataChanged = false;
    if (metadata == null) {
      // 没有任何元数据，创建基础元数据
      metadata = await _localMetadataService.buildFallbackMetadata(
        workId: workId,
        workDir: workDir,
        directoryName: p.basename(workDir.path),
      );
      metadataCreated = true;
    } else {
      if (_metadataIdAsPositiveInt(metadata['id']) == null) {
        metadata['id'] = workId;
        metadataChanged = true;
      }
      if (metadata[LocalWorkMetadataService.localWorkDirNameKey] !=
          p.basename(workDir.path)) {
        metadata[LocalWorkMetadataService.localWorkDirNameKey] = p.basename(
          workDir.path,
        );
        metadataChanged = true;
      }

      final detectedCover = await _localMetadataService.detectCoverRelativePath(
        workDir,
        metadata['localCoverPath'],
      );
      if (detectedCover != null &&
          metadata['localCoverPath'] != detectedCover) {
        metadata['localCoverPath'] = detectedCover;
        metadataChanged = true;
      }
    }

    // 3. 收集已有文件树中所有文件的相对路径
    final existingChildren = (metadata['children'] as List<dynamic>?) ?? [];
    final knownPaths = <String>{};

    void collectKnownPaths(List<dynamic> items, String parentPath) {
      for (final item in items) {
        if (item is! Map<String, dynamic>) continue;
        final type = item['type'] as String? ?? '';
        if (type == 'folder') {
          final folderPath = DownloadFilePathService.localRelativePathForItem(
            item,
            parentPath,
          );
          final children = item['children'] as List<dynamic>?;
          if (children != null) {
            collectKnownPaths(children, folderPath);
          }
        } else {
          knownPaths.add(
            DownloadFilePathService.localRelativePathForItem(item, parentPath),
          );
        }
      }
    }

    collectKnownPaths(existingChildren, '');

    // 4. 找出磁盘上有但文件树中没有的文件
    final newFiles = <String, File>{};
    for (final entry in diskFiles.entries) {
      if (!knownPaths.contains(entry.key)) {
        newFiles[entry.key] = entry.value;
      }
    }

    if (newFiles.isEmpty && !metadataCreated && !metadataChanged) return;

    // 5. 将新文件添加到 children 树中的正确位置
    final mutableChildren = List<dynamic>.from(existingChildren);

    for (final entry in newFiles.entries) {
      final relativePath = entry.key;
      final file = entry.value;
      final parts = relativePath.split('/');

      final fileType = FileIconUtils.inferFileType(parts.last);
      final syntheticHash = 'local:$relativePath';

      int? fileSize;
      try {
        fileSize = await file.length();
      } catch (_) {}

      final fileEntry = <String, dynamic>{
        'type': fileType,
        'title': parts.last,
        'hash': syntheticHash,
        'localRelativePath': relativePath,
        'relativePath': relativePath,
        if (fileSize != null) 'size': fileSize,
      };

      if (parts.length == 1) {
        // 根级别文件
        mutableChildren.add(fileEntry);
      } else {
        // 嵌套文件，确保父文件夹存在
        var currentLevel = mutableChildren;
        for (var i = 0; i < parts.length - 1; i++) {
          final folderName = parts[i];
          // 查找或创建文件夹
          Map<String, dynamic>? folder;
          for (final item in currentLevel) {
            if (item is Map<String, dynamic> &&
                item['type'] == 'folder' &&
                item['title'] == folderName) {
              folder = item;
              break;
            }
          }

          if (folder == null) {
            folder = <String, dynamic>{
              'type': 'folder',
              'title': folderName,
              'localRelativePath': parts.take(i + 1).join('/'),
              'children': <dynamic>[],
            };
            currentLevel.add(folder);
          } else if (folder['children'] == null) {
            folder['children'] = <dynamic>[];
          }
          currentLevel = folder['children'] as List<dynamic>;
        }
        currentLevel.add(fileEntry);
      }

      _log.info('添加手动文件到文件树: $relativePath (RJ$workId)', tag: 'Download');
    }

    if (newFiles.isNotEmpty || metadataCreated || metadataChanged) {
      metadata['children'] = mutableChildren;
      await metadataFile.writeAsString(jsonEncode(metadata));
      _log.info(
        '已更新作品文件树: RJ$workId, 新增 ${newFiles.length} 个文件',
        tag: 'Download',
      );
    }
  }

  Future<void> _loadTasks() async {
    try {
      final prefs = await StorageService.getPrefs();
      final tasksJson = prefs.getString(_tasksKey);
      if (tasksJson != null) {
        final List<dynamic> tasksList = jsonDecode(tasksJson);
        var taskIdsMigrated = false;
        final sensitiveError = RegExp(r'https?://|token\s*=|authorization:|cookie:', caseSensitive: false);
        final loadedTasks = tasksList.map((json) {
          final taskJson = Map<String, dynamic>.from(json as Map);
          // Older transports persisted raw exceptions, sometimes including
          // the request URL. Never replay these in the Downloads screen.
          final error = taskJson['error'];
          if (error is String && sensitiveError.hasMatch(error)) {
            taskJson['error'] = null;
          }
          final task = DownloadTask.fromJson(taskJson);
          if (taskJson['id'] != task.id) taskIdsMigrated = true;
          return task;
        }).toList();
        final uniqueTasks = <String, DownloadTask>{};
        for (final task in loadedTasks) {
          final identity = _taskIdentityForTask(task);
          final existing = uniqueTasks[identity];
          if (existing == null ||
              _taskStatusPriority(task.status) >
                  _taskStatusPriority(existing.status)) {
            uniqueTasks[identity] = task;
          }
        }

        _tasks
          ..clear()
          ..addAll(uniqueTasks.values);
        if (!_deferredStartup && (taskIdsMigrated || uniqueTasks.length != loadedTasks.length)) {
          await _saveTasks();
          _log.info(
            '已迁移下载任务身份并清理重复项: '
            '${loadedTasks.length - uniqueTasks.length} 个重复任务',
            tag: 'Download',
          );
        }
      }
    } catch (e) {
      _log.error('加载下载任务失败: ${e.runtimeType}', tag: 'Download');
    }
  }

  int _taskStatusPriority(DownloadStatus status) {
    switch (status) {
      case DownloadStatus.completed:
        return 4;
      case DownloadStatus.downloading:
        return 3;
      case DownloadStatus.pending:
        return 2;
      case DownloadStatus.paused:
        return 1;
      case DownloadStatus.failed:
        return 0;
    }
  }

  // 从硬盘加载元数据并补充到任务中
  /// 公开方法：从硬盘完全同步下载任务
  /// 扫描硬盘文件系统，删除不存在的任务，添加新发现的文件
  /// 用于手动刷新，确保下载完成界面与硬盘文件完全一致
  Future<void> reloadMetadataFromDisk() async {
    if (_scanning || DownloadPathService.moving) throw const FileSystemException('Location busy');
    _scanning = true;
    try {
      final downloadDir = await DownloadPathService.readableDirectory();
      final original = await downloadDir.resolveSymbolicLinks();
      if (_deferredStartup) {
        await _restoreQueue();
        _initialized = true;
      }

      // 扫描硬盘上所有的作品文件夹
      final workFolders = <int, Directory>{};
      var ignoredDirectoryCount = 0;
      await for (final entity in downloadDir.list(followLinks: false)) {
        if (entity is! Directory) continue;

        final folder = _localMetadataService.parseWorkFolder(entity);
        if (folder != null) {
          workFolders[folder.id] = entity;
        } else {
          ignoredDirectoryCount++;
          _log.debug('忽略无法识别为作品的目录: ${entity.path}', tag: 'Download');
        }
      }

      _log.info(
        '发现 ${workFolders.length} 个作品文件夹，忽略 $ignoredDirectoryCount 个目录',
        tag: 'Download',
      );

      // 第一步：删除硬盘上不存在的已完成任务
      final tasksToRemove = <DownloadTask>[];
      for (final task in _tasks.toList()) {
        if (task.status == DownloadStatus.completed && DownloadPathService.canPrune) {
          // Provider-local/BJ/VJ identities have negative IDs. Verify only
          // the exact queued path; never import arbitrary negative folders.
          final workDir = task.workId < 0 && isExtensionTask(task)
              ? Directory(p.join(downloadDir.path, task.workId.toString()))
              : workFolders[task.workId];
          if (workDir == null) {
            // 作品文件夹不存在，删除任务
            tasksToRemove.add(task);
          } else {
            // 检查文件是否存在
            final file = File(
              DownloadFilePathService.localPathForRelativePath(
                rootPath: workDir.path,
                relativePath: task.fileName,
              ),
            );
            if (!await file.exists() && await _confirmedMissing(downloadDir, file)) {
              tasksToRemove.add(task);
            }
          }
        }
      }

      // 第二步：检查并升级旧版本文件（没有元数据的文件）
      await _upgradeOldWorkFolders(workFolders);

      // 第三步：同步磁盘文件到文件树（确保手动添加的文件能正确显示）
      for (final entry in workFolders.entries) {
        try {
          await _syncFileTreeWithDisk(entry.key, entry.value);
        } catch (e) {
          _log.error('同步文件树失败 RJ${entry.key}: $e', tag: 'Download');
        }
      }

      // 第四步：扫描硬盘上的所有文件，添加新发现的任务
      final newTasks = <DownloadTask>[];
      for (final entry in workFolders.entries) {
        final workId = entry.key;
        final workDir = entry.value;

        // 加载元数据（现在可能已经通过升级创建了）
        final metadata = await _loadWorkMetadata(workId);
        final workTitle = metadata?['title'] as String? ?? 'RJ$workId';
        if (metadata == null) {
          _log.warning(
            '扫描作品文件时未加载到元数据，将创建无详情任务: workId=$workId, dir=${workDir.path}',
            tag: 'Download',
          );
        }

        // 递归扫描文件夹中的所有文件
        Future<void> scanDirectory(Directory dir, String relativePath) async {
          await for (final entity in dir.list(followLinks: false)) {
            if (entity is File) {
              final fileName = entity.path.split(Platform.pathSeparator).last;

              // 跳过元数据、封面和临时下载文件
              if (LocalWorkMetadataService.shouldSkipMetadataFile(
                fileName,
                isRoot: relativePath.isEmpty,
              )) {
                continue;
              }

              // 构建相对路径下的文件名
              final fullFileName = relativePath.isEmpty
                  ? fileName
                  : '$relativePath/$fileName';

              // 检查该文件是否已有对应的任务
              final existingTask = _tasks.firstWhere(
                (t) => t.workId == workId && t.fileName == fullFileName,
                orElse: () => DownloadTask(
                  id: '',
                  workId: 0,
                  workTitle: '',
                  fileName: '',
                  downloadUrl: '',
                  createdAt: DateTime.now(),
                ),
              );

              if (existingTask.id.isEmpty) {
                // 发现新文件，创建任务
                final newTask = DownloadTask(
                  id: DownloadTask.createId(
                    workId: workId,
                    hash: null,
                    fileName: fullFileName,
                  ),
                  workId: workId,
                  workTitle: workTitle,
                  fileName: fullFileName,
                  downloadUrl: '', // 硬盘扫描的任务没有下载URL
                  status: DownloadStatus.completed,
                  totalBytes: await entity.length(),
                  downloadedBytes: await entity.length(),
                  createdAt: entity.statSync().modified,
                  completedAt: entity.statSync().modified,
                  workMetadata: metadata,
                );
                newTasks.add(newTask);
                _log.info('发现新文件: $fullFileName ($workTitle)', tag: 'Download');
              }
            } else if (entity is Directory) {
              // 递归扫描子目录
              final dirName = entity.path.split(Platform.pathSeparator).last;
              final subPath = relativePath.isEmpty
                  ? dirName
                  : '$relativePath/$dirName';
              await scanDirectory(entity, subPath);
            }
          }
        }

        await scanDirectory(workDir, '');
      }

      // Do not apply a partial listing if storage disappeared mid-scan.
      if (await (await DownloadPathService.readableDirectory()).resolveSymbolicLinks() != original) {
        throw const FileSystemException('Download location changed');
      }
      _tasks.removeWhere(tasksToRemove.contains);
      // 添加新任务
      if (newTasks.isNotEmpty) {
        _tasks.addAll(newTasks);
        _log.info('添加了 ${newTasks.length} 个新任务', tag: 'Download');
      }

      // 第五步：为所有已完成任务更新元数据（包含新同步的文件树）
      for (var i = 0; i < _tasks.length; i++) {
        final task = _tasks[i];
        if (task.status == DownloadStatus.completed && !task.isHls) {
          final metadata = await _loadWorkMetadata(task.workId);
          if (metadata != null) {
            _tasks[i] = task.copyWith(workMetadata: metadata);
          } else {
            _log.warning(
              '完成任务仍缺少元数据: workId=${task.workId}, task=${task.id}, '
              'file=${task.fileName}',
              tag: 'Download',
            );
          }
        }
      }

      // 通知更新并保存
      _diskRevision++;
      _emitTasks();
      await _saveTasks();
      if (_initialized) await _processQueue();

      _log.info(
        '同步完成：删除 ${tasksToRemove.length} 个，新增 ${newTasks.length} 个',
        tag: 'Download',
      );
    } catch (e) {
      _diskRevision++;
      _emitTasks();
      _log.error('Download scan failed: ${e.runtimeType}', tag: 'Download');
      rethrow;
    } finally {
      _scanning = false;
    }
  }

  // exists() also returns false on permission errors. Require a readable
  // parent listing before treating a missing component as a deletion.
  Future<bool> _confirmedMissing(Directory root, File file) async {
    var parent = root;
    for (final part in p.split(p.relative(file.path, from: root.path))) {
      final path = p.join(parent.path, part);
      if (!await parent.list(followLinks: false).any((e) => p.equals(e.path, path))) return true;
      if (await FileSystemEntity.isLink(path)) return false;
      parent = Directory(path);
    }
    return false;
  }

  void _emitTasks() {
    if (_isDisposing || _tasksController.isClosed) return;
    _tasksController.add(List<DownloadTask>.from(_tasks));
  }

  Future<void> _saveTasks({bool requireSuccess = false}) async {
    try {
      final prefs = await StorageService.getPrefs();
      final tasksJson = jsonEncode(_tasks.map((t) => t.toJson()).toList());
      final saved = await prefs.setString(_tasksKey, tasksJson);
      if (!saved && requireSuccess) throw PlatformException(code: 'storage');
    } catch (e) {
      _log.error('保存下载任务失败: ${e.runtimeType}', tag: 'Download');
      if (requireSuccess) throw PlatformException(code: 'storage');
    }
  }

  Future<void> dispose() async {
    if (_isDisposing) return;
    _isDisposing = true;
    _hls.dispose();
    _approvedTabs.clear();
    if (_extracting) await cancelExtraction();
    await _unpacking;
    _saveTimer?.cancel();
    _saveTimer = null;

    for (final token in _cancelTokens.values) {
      token.cancel();
    }
    _cancelTokens.clear();

    // Let cancelled downloads unwind before closing the stream they may emit
    // through. New queue work is blocked by _isDisposing.
    final running = _runningDownloads.values.toList(growable: false);
    if (running.isNotEmpty) {
      await Future.wait(
        running.map((download) async {
          try {
            await download;
          } catch (_) {
            // Download failures are already recorded by the worker.
          }
        }),
      );
    }

    if (_needsSave) {
      _needsSave = false;
      await _saveTasks();
    }
    await _tasksController.close();
  }
}
