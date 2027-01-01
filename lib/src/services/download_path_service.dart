import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

import '../models/download_task.dart';
import 'download_service.dart';
import 'local_work_metadata_service.dart';
import 'storage_service.dart';

class DownloadPathService {
  static const String _customPathKey = 'custom_download_path';
  static const _journal = 'download_location_move';
  static const _detached = 'download_unavailable_origin';
  static bool _moving = false;
  static bool get moving => _moving;
  static int? _blockedWork;
  static int? get blockedWork => _blockedWork;

  // After an explicit switch without copying, a scan of a different volume
  // cannot establish that the originals were deleted.
  static bool get canPrune {
    final origin = StorageService.getString(_detached);
    return origin == null || origin == getCustomPath();
  }

  static Future<Directory> getDownloadDirectory() async {
    final path = getCustomPath();
    if (path == null || path.isEmpty) return _getDefaultDownloadDirectory();
    final dir = Directory(path);
    if (!await dir.exists()) throw const FileSystemException('Download location unavailable');
    return dir;
  }

  static Future<Directory> readableDirectory() async {
    final root = await getDownloadDirectory();
    // Opening an existing directory can still fail when a grant has expired.
    await root.list(followLinks: false).isEmpty;
    return root;
  }

  static Future<Directory> _getDefaultDownloadDirectory() async {
    final appDir = await getApplicationDocumentsDirectory();
    final downloadDir = Directory(p.join(appDir.path, 'downloads'));
    if (!await downloadDir.exists()) {
      await downloadDir.create(recursive: true);
    }
    return downloadDir;
  }

  static String? getCustomPath() => StorageService.getString(_customPathKey);
  static bool hasCustomPath() => getCustomPath()?.isNotEmpty == true;

  /// 选择自定义下载目录
  /// 返回 null 表示用户取消选择
  /// 返回路径字符串表示成功
  static Future<String?> pickCustomDirectory() async {
    // 根据平台不同处理
    if (Platform.isAndroid) {
      return await _pickDirectoryAndroid();
    } else if (Platform.isIOS) {
      return await _pickDirectoryIOS();
    } else if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
      return await _pickDirectoryDesktop();
    }
    return null;
  }

  /// Android 平台选择目录
  static Future<String?> _pickDirectoryAndroid() async {
    // Android 11+ 需要 MANAGE_EXTERNAL_STORAGE 权限
    if (await _requestStoragePermission()) {
      final result = await FilePicker.platform.getDirectoryPath();
      return result;
    }
    return null;
  }

  /// iOS 平台选择目录
  static Future<String?> _pickDirectoryIOS() async {
    // iOS 使用文档选择器
    final result = await FilePicker.platform.getDirectoryPath();
    return result;
  }

  /// 桌面平台选择目录
  static Future<String?> _pickDirectoryDesktop() async {
    final result = await FilePicker.platform.getDirectoryPath();
    return result;
  }

  /// 请求存储权限（Android）
  static Future<bool> _requestStoragePermission() async {
    if (!Platform.isAndroid) return true;

    // Android 13+ (API 33+) 使用新的权限模型
    if (Platform.version.contains('13') ||
        Platform.version.contains('14') ||
        Platform.version.contains('15')) {
      // Android 13+ 不再需要 MANAGE_EXTERNAL_STORAGE
      // 使用 scoped storage
      return true;
    }

    // Android 11-12 需要 MANAGE_EXTERNAL_STORAGE
    var status = await Permission.manageExternalStorage.status;
    if (!status.isGranted) {
      status = await Permission.manageExternalStorage.request();
    }

    if (!status.isGranted) {
      // 如果没有获得权限，尝试基本的存储权限
      var storageStatus = await Permission.storage.status;
      if (!storageStatus.isGranted) {
        storageStatus = await Permission.storage.request();
      }
      return storageStatus.isGranted;
    }

    return status.isGranted;
  }

  static bool isPlatformSupported() =>
      Platform.isWindows || Platform.isMacOS || Platform.isAndroid || Platform.isLinux;

  static Future<MigrationResult> setCustomPath(String newPath, {bool withoutMove = false}) =>
      _change(newPath, withoutMove);

  static Future<MigrationResult> migrateToDefaultPath({bool withoutMove = false}) =>
      _change(null, withoutMove);

  @visibleForTesting
  static Future<MigrationResult> moveWithCopy(String path, Future<File> Function(File, String) copy) =>
      _change(path, false, copyFile: copy);

  static Future<void> _savePath(String? path) async {
    final prefs = await StorageService.getPrefs();
    // SharedPreferences changes its cache even on a failed platform write.
    try {
      final saved = path == null
          ? await prefs.remove(_customPathKey)
          : await prefs.setString(_customPathKey, path);
      if (!saved) throw const FileSystemException('Location not saved');
    } finally {
      await prefs.reload();
    }
    if (getCustomPath() != path) throw const FileSystemException('Location not saved');
  }

  static Future<MigrationResult> _change(String? path, bool withoutMove, {
    Future<File> Function(File, String)? copyFile,
  }) async {
    final queue = DownloadService.instance;
    if (_moving || queue.locationBusy) return MigrationResult.busy;
    _moving = true;
    _blockedWork = null;
    Directory? scratch;
    try {
      final prefs = await StorageService.getPrefs();
      if (await queue.importPending) return MigrationResult.busy;
      await recoverMove();
      final before = getCustomPath();
      Directory? source;
      try {
        source = await readableDirectory();
      } on FileSystemException {
        if (!withoutMove || before == null) return MigrationResult.unavailable;
      }
      if (withoutMove && source != null) return MigrationResult.retry;
      final target = path == null ? await _getDefaultDownloadDirectory() : Directory(path);
      if (!p.isAbsolute(target.path) || await FileSystemEntity.isLink(target.path)) {
        return MigrationResult.failed;
      }
      await target.list(followLinks: false).isEmpty;
      final destination = await target.resolveSymbolicLinks();
      final origin = source == null ? before! : await source.resolveSymbolicLinks();
      if (source != null && p.equals(origin, destination)) {
        if (before != path) await _savePath(path);
        return MigrationResult.moved;
      }
      if (p.isWithin(origin, destination) || p.isWithin(destination, origin) ||
          p.equals(origin, destination)) {
        return MigrationResult.overlap;
      }

      final originalQueue = prefs.getString('download_tasks');
      final tasks = [
        for (final row in jsonDecode(originalQueue ?? '[]') as List)
          DownloadTask.fromJson(row as Map<String, dynamic>),
      ];
      final folders = source == null ? <String, Directory>{} : await _folders(source);
      final slots = <int, String>{};
      for (final name in folders.keys) {
        final id = _id(name);
        if (id == null) continue;
        _blockedWork = id;
        if (slots.containsKey(id)) return MigrationResult.conflict;
        if (id < 0) {
          await _checkOwnership(folders[name]!, tasks.where((t) => t.workId == id));
        }
        slots[id] = name;
      }
      await for (final entry in target.list(followLinks: false)) {
        final name = p.basename(entry.path);
        final id = _id(name);
        if (id == null) continue;
        if (slots.containsKey(id) && slots[id] != name ||
            !slots.containsKey(id) && tasks.any((t) => t.workId == id) &&
                (path == null || prefs.getString(_detached) != path)) {
          _blockedWork = id;
          return MigrationResult.conflict;
        }
      }

      final stage = await target.createTemp('.hiraukan-move-');
      scratch = stage;
      final digests = <String, String>{};
      Future<void> journal() async {
        if (!await prefs.setString(_journal, jsonEncode({
          'source': origin, 'target': destination, 'path': path,
          'stage': p.basename(stage.path), 'verified': digests,
        }))) {
          throw const FileSystemException('Move journal');
        }
      }

      await journal();
      for (final entry in folders.entries) {
        final name = entry.key;
        _blockedWork = _id(name);
        final work = entry.value;
        final copy = Directory(p.join(stage.path, name));
        final existing = Directory(p.join(target.path, name));
        final type = await FileSystemEntity.type(existing.path, followLinks: false);
        if (type != FileSystemEntityType.notFound && type != FileSystemEntityType.directory) {
          return MigrationResult.conflict;
        }
        final digest = await _fingerprint(
          work,
          copy: type == FileSystemEntityType.notFound ? copy : null,
          copyFile: copyFile,
        );
        if (await _fingerprint(type == FileSystemEntityType.notFound ? copy : existing) != digest) {
          return type == FileSystemEntityType.notFound ? MigrationResult.failed : MigrationResult.conflict;
        }
        digests[name] = digest;
      }
      // All copies are ready. A crash between renames leaves the old root
      // complete. Retry can reuse a published folder only after byte checks.
      await journal();
      for (final name in folders.keys) {
        _blockedWork = _id(name);
        final copy = Directory(p.join(stage.path, name));
        final finalPath = p.join(target.path, name);
        if (await copy.exists()) {
          if (await FileSystemEntity.type(finalPath, followLinks: false) != FileSystemEntityType.notFound) {
            return MigrationResult.conflict;
          }
          await copy.rename(finalPath);
        }
      }
      for (final entry in folders.entries) {
        final digest = digests[entry.key];
        if (await _fingerprint(Directory(p.join(target.path, entry.key))) != digest ||
            await _fingerprint(entry.value) != digest) {
          return MigrationResult.failed;
        }
      }
      if (source != null && (await source.resolveSymbolicLinks() != origin ||
              (await _folders(source)).length != folders.length) ||
          await target.resolveSymbolicLinks() != destination ||
          getCustomPath() != before || prefs.getString('download_tasks') != originalQueue ||
          queue.locationBusy || await queue.importPending) {
        return MigrationResult.busy;
      }
      if (source == null && !prefs.containsKey(_detached) &&
          !await prefs.setString(_detached, origin)) {
        return MigrationResult.failed;
      }
      await _savePath(path);
      _blockedWork = null;
      scratch = null;
      try {
        if (path != null && prefs.getString(_detached) == path) await prefs.remove(_detached);
        if (!await recoverMove()) return MigrationResult.retained;
      } on Object {
        return MigrationResult.retained;
      }
      return source == null ? MigrationResult.switched : MigrationResult.moved;
    } on MigrationResult catch (reason) {
      return reason;
    } on Object {
      return MigrationResult.failed;
    } finally {
      if (scratch != null) {
        try {
          if (!await FileSystemEntity.isLink(scratch.path) && await scratch.exists()) {
            await scratch.delete(recursive: true);
          }
          final prefs = await StorageService.getPrefs();
          if (getCustomPath() != path) await prefs.remove(_journal);
        } on Object {
          // Retry cleanup from the journal when storage is accessible.
        }
      }
      _moving = false;
    }
  }

  static int? _id(String name) => RegExp(r'^-[1-9]\d*$').hasMatch(name)
      ? int.tryParse(name) : LocalWorkMetadataService.parseWorkIdFromName(name);

  static Future<Map<String, Directory>> _folders(Directory root) async {
    final folders = <String, Directory>{};
    await for (final entry in root.list(followLinks: false)) {
      final name = p.basename(entry.path);
      if (entry is Directory && RegExp(r'^-\d').hasMatch(name) && int.tryParse(name)?.toString() != name) {
        throw MigrationResult.unowned;
      }
      if (name != 'subtitle_library' && _id(name) == null) continue;
      if (entry is Link) throw MigrationResult.conflict;
      if (entry is Directory) folders[name] = entry;
    }
    return folders;
  }

  static Future<void> _checkOwnership(Directory work, Iterable<DownloadTask> claims) async {
    final owned = <String>{};
    for (final task in claims) {
      final name = task.fileName.replaceAll('\\', '/');
      if (!DownloadService.isExtensionTask(task) || p.posix.isAbsolute(name) ||
          name.split('/').any((s) => s.isEmpty || s == '.' || s == '..') ||
          !owned.add(name)) {
        throw MigrationResult.unowned;
      }
    }
    if (owned.isEmpty) throw MigrationResult.unowned;
    var matched = false;
    await for (final entry in work.list(recursive: true, followLinks: false)) {
      if (entry is Directory) continue;
      if (entry is! File) throw MigrationResult.conflict;
      final file = p.split(p.relative(entry.path, from: work.path)).join('/');
      if (file == LocalWorkMetadataService.metadataFileName) {
        final dynamic metadata;
        try {
          metadata = jsonDecode(await entry.readAsString());
        } on FormatException {
          throw MigrationResult.unowned;
        }
        if (metadata is! Map || metadata['id'] != null && '${metadata['id']}' != p.basename(work.path)) {
          throw MigrationResult.unowned;
        }
        continue;
      }
      if (file == 'cover.jpg') continue;
      final name = file.replaceFirst(
        RegExp(r'(?:\.browser|\.mux|\.hls(?:\.\d+)?|(?<=\.m4a)\.vtt)?\.downloading$'), '',
      );
      if (owned.contains(name)) {
        matched = true;
      } else if (!claims.any((t) => t.isHls && p.posix.setExtension(t.fileName, '.vtt') == file)) {
        throw MigrationResult.unowned;
      }
    }
    if (!matched) throw MigrationResult.unowned;
  }

  // Include empty directories and relative names. Never follow a link or
  // accept a file just because it has the same byte count.
  static Future<String> _fingerprint(Directory dir, {
    Directory? copy,
    Future<File> Function(File, String)? copyFile,
  }) async {
    if (await FileSystemEntity.isLink(dir.path)) throw MigrationResult.conflict;
    if (copy != null) await copy.create();
    final contents = <String, String>{};
    await for (final entry in dir.list(recursive: true, followLinks: false)) {
      final name = p.relative(entry.path, from: dir.path);
      if (entry is Directory) {
        contents[name] = '';
        if (copy != null) await Directory(p.join(copy.path, name)).create(recursive: true);
      } else if (entry is File && (await entry.stat()).type == FileSystemEntityType.file) {
        contents[name] = (await sha256.bind(entry.openRead()).first).toString();
        if (copy != null) {
          final file = File(p.join(copy.path, name));
          await file.create(recursive: true, exclusive: true);
          if (copyFile == null) {
            await entry.copy(file.path);
          } else {
            await copyFile(entry, file.path);
          }
        }
      } else {
        throw MigrationResult.conflict;
      }
    }
    final names = contents.keys.toList()..sort();
    return sha256.convert(utf8.encode(jsonEncode([for (final name in names) [name, contents[name]]]))).toString();
  }

  // The persisted preference is the commit point. Until then only the
  // private staging directory is disposable, never a published folder.
  static Future<bool> recoverMove() async {
    final prefs = await StorageService.getPrefs();
    final raw = prefs.getString(_journal);
    if (raw == null) return true;
    final record = jsonDecode(raw);
    final target = Directory(record['target'] as String);
    final source = Directory(record['source'] as String);
    final stage = record['stage'] as String;
    if (!RegExp(r'^\.hiraukan-move-[a-zA-Z0-9]+$').hasMatch(stage) ||
        !p.isAbsolute(target.path) || !p.isAbsolute(source.path) ||
        p.equals(source.path, target.path) || p.isWithin(source.path, target.path) ||
        p.isWithin(target.path, source.path)) {
      throw const FileSystemException('Invalid move journal');
    }
    if (!await target.exists() || await target.resolveSymbolicLinks() != target.path) {
      // Never delete through a missing or retargeted mount.
      return false;
    }
    final scratch = Directory(p.join(target.path, stage));
    if (await FileSystemEntity.isLink(scratch.path)) throw MigrationResult.conflict;
    if (await scratch.exists()) await scratch.delete(recursive: true);
    var complete = true;
    if (getCustomPath() == record['path'] &&
        await (await getDownloadDirectory()).resolveSymbolicLinks() == target.path) {
      for (final entry in (record['verified'] as Map<String, dynamic>).entries) {
        final name = entry.key;
        if (p.basename(name) != name || (_id(name) == null && name != 'subtitle_library')) {
          throw const FileSystemException('Invalid move source');
        }
        if (!await source.exists() || await source.resolveSymbolicLinks() != source.path) return false;
        final old = Directory(p.join(source.path, name));
        if (!await old.exists()) continue;
        if (await _fingerprint(Directory(p.join(target.path, name))) != entry.value ||
            await _fingerprint(old) != entry.value) {
          complete = false;
          continue;
        }
        await old.delete(recursive: true);
      }
    }
    if (!await prefs.remove(_journal)) throw const FileSystemException('Move journal');
    return complete;
  }
}

enum MigrationResult {
  moved, switched, retained, unavailable, retry, overlap, busy, conflict, unowned, failed;

  bool get success => this == moved || this == switched || this == retained;
}
