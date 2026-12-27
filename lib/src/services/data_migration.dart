import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../models/download_task.dart';
import '../sources/source_html_parser.dart';
import '../sources/unified_source_registry.dart';
import 'browser_transfer.dart';
import 'download_chapters.dart';
import 'download_service.dart';
import 'local_work_metadata_service.dart';
import 'migration_metadata.dart';
import 'portable_backup_sanitizer.dart';
import 'portable_backup_service.dart';

// Fixed-size prefix, bounded UTF-8 manifest, then uncompressed file bodies in
// manifest order. No archive entry can create a link or supply an output root.
const _magic = 'HIRAU001';
const _chunk = 1024 * 1024;
const _maxHeader = 32 * _chunk;
const _meta = LocalWorkMetadataService.metadataFileName;

class MigrationDocument {
  Future<bool> pick(bool export) async =>
      await downloadTools.invokeMethod<bool>('migrationPick', export) ?? false;
  Future<int> space() async => await downloadTools.invokeMethod<int>('migrationSpace') ?? 0;
  Future<void> create() => downloadTools.invokeMethod('migrationCreate');
  Future<void> write(Uint8List bytes) => downloadTools.invokeMethod('migrationWrite', bytes);
  Future<void> rewind() => downloadTools.invokeMethod('migrationRewind');
  Future<Uint8List> read(int count) async =>
      (await downloadTools.invokeMethod<Uint8List>('migrationRead', count))!;
  Future<String> publish() async => (await downloadTools.invokeMethod<String>('migrationPublish'))!;
  Future<void> close() => downloadTools.invokeMethod('migrationClose');
}

enum MigrationPhase { scanning, copying, verifying, installing }

typedef MigrationProgress = void Function(MigrationPhase phase, String title, int bytes, int total);
typedef ResolveWork = Future<ConflictChoice> Function(String incoming, String existing, bool canCombine);

String? _identity(JsonMap metadata) {
  final code = (metadata['source_id'] as String?)?.trim().toUpperCase();
  if (code != null && SourceHtmlParser.extractCanonicalId(code) == code) {
    return SourceHtmlParser.canonicalMatchKey(code);
  }
  final url = metadata['source_url'] as String?;
  final uri = Uri.tryParse(url ?? '');
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.path.length < 2 ||
      UnifiedSourceRegistry.sourceForUrl(url) == null) {
    return null;
  }
  return '${uri.origin}${uri.path}${uri.hasQuery ? '?${uri.query}' : ''}';
}

const _textTypes = {
  '.txt',
  '.md',
  '.srt',
  '.vtt',
  '.lrc',
  '.ass',
  '.ssa',
  '.cue',
  '.csv',
  '.sub',
  '.idx',
  '.sbv',
  '.dfxp',
  '.ttml',
};
const _mediaTypes = {
  '.mp3',
  '.wav',
  '.flac',
  '.opus',
  '.m4a',
  '.ogg',
  '.aac',
  '.wma',
  '.alac',
  '.aif',
  '.aiff',
  '.mka',
  '.webm',
  '.mp4',
  '.mkv',
  '.avi',
  '.mov',
  '.m4v',
  '.jpg',
  '.jpeg',
  '.png',
  '.webp',
  '.bmp',
  '.avif',
  '.gif',
  '.heic',
  '.pdf',
  '.psd',
  '.epub',
  '.zip',
  '.rar',
  '.7z',
  '.bin',
  '.m4b',
  '.dsf',
  '.dff',
  '.ape',
  '.tif',
  '.tiff',
};
bool _supported(String path) {
  final ext = p.extension(path).toLowerCase();
  return _textTypes.contains(ext) || _mediaTypes.contains(ext);
}

bool _allowed(String path) {
  return _supported(path) &&
      !RegExp(
        r'(?:^|[/_. -])(wireguard|vpn|credentials?|cookies?|token|passwords?|pin|private[_ -]?key)(?:$|[/_. -])',
        caseSensitive: false,
      ).hasMatch(path) &&
      !containsMigrationSecret(path);
}

Future<void> _checkRoot(Directory dir) async {
  if (!p.isAbsolute(dir.path) || !await dir.exists()) throw MigrationIssue.storage;
  for (var current = dir; ; current = current.parent) {
    if (await FileSystemEntity.isLink(current.path)) throw MigrationIssue.unsafe;
    if (current.path == current.parent.path) break;
  }
}

Future<void> _regular(Directory parent, String relative) async {
  checkMigrationPath(relative);
  var path = parent.path;
  if (await FileSystemEntity.isLink(path)) throw MigrationIssue.unsafe;
  for (final segment in relative.split('/')) {
    path = p.join(path, segment);
    if (await FileSystemEntity.isLink(path)) throw MigrationIssue.unsafe;
  }
  if (await FileSystemEntity.type(path, followLinks: false) != FileSystemEntityType.file) {
    throw MigrationIssue.unsafe;
  }
}

Future<String> _hash(File file) async => (await sha256.bind(file.openRead()).first).toString();

Future<bool> _sensitiveText(File file) async {
  var tail = '';
  await for (final text in file.openRead().transform(const Utf8Decoder(allowMalformed: true))) {
    final block = tail + text.replaceAll('\x00', '');
    if (containsMigrationSecret(block)) return true;
    tail = block.substring(max(0, block.length - 256));
  }
  return false;
}

// No remote transfer URLs, session headers, partial validators or VPN flags.
JsonMap _taskFields(DownloadTask task) {
  final chapters = task.chapters;
  return const PortableBackupSanitizer().sanitizeMap({
    if (task.hash != null) 'hash': task.hash,
    if (task.resourcePath != null) 'resourcePath': task.resourcePath,
    if (chapters != null)
      'chapters': {
        for (final key in ['source', 'work', 'media']) key: chapters[key],
        'rows': [
          for (final row in chapters['rows'])
            {
              for (final key in ['id', 'title', 'start', 'end'])
                if (row[key] != null) key: row[key],
            },
        ],
      },
    if (task.isHls) 'duration': task.hls!['duration'],
  });
}

DownloadTask _task(JsonMap meta, JsonMap file) {
  final int id = meta['id'];
  final String path = file['path'];
  final String? hash = file['hash'];
  if (hash != null &&
      (hash.isEmpty || hash.length > 1024 || hash.contains('://') || containsMigrationSecret(hash))) {
    throw MigrationIssue.unsafe;
  }
  final task = DownloadTask(
    id: DownloadTask.createId(workId: id, hash: hash, fileName: path),
    workId: id,
    workTitle: meta['title'],
    fileName: path,
    hash: hash,
    downloadUrl: '',
    status: DownloadStatus.completed,
    createdAt: DateTime.now(),
    completedAt: DateTime.now(),
    totalBytes: file['bytes'],
    downloadedBytes: file['bytes'],
    workMetadata: meta,
    resourcePath: file['resourcePath'],
    chapters: file['chapters'],
    hls: file['duration'] == null
        ? null
        : {
            'metadata': meta,
            'digest': file['sha256'],
            'duration': file['duration'] as int,
            'count': 1,
            'done': 1,
          },
  );
  if (task.isHls || task.chapters != null) {
    if (localChapters(task, path).isEmpty) throw MigrationIssue.damaged;
  }
  return task;
}

class _Work {
  _Work(this.meta, this.files);
  final JsonMap meta;
  final List<JsonMap> files;
  int get id => meta['id'];
  String get title => meta['title'];
  int get size => files.fold(0, (sum, f) => sum + (f['bytes'] as int));
  Set<String> get paths => files.map((f) => f['path'] as String).toSet();
  JsonMap toJson() => {'metadata': meta, 'files': files};
  List<DownloadTask> tasks() => [
    for (final file in files)
      if ((id > 0 || file['hash'] != null) &&
          !LocalWorkMetadataService.shouldSkipMetadataFile(
            p.basename(file['path']),
            isRoot: !file['path'].contains('/'),
          ))
        _task(meta, file),
  ];
}

class DataMigration {
  DataMigration(this.root, this.document, this.progress, {this.space = freeSpace});
  final Directory root;
  final MigrationDocument document;
  final MigrationProgress progress;
  final Future<int?> Function(String) space;
  final report = MigrationReport();
  final queue = DownloadService.instance;
  int _done = 0, _total = 0;

  Future<void> _checkDestination() async {
    if (!await root.exists() || (await queue.getDownloadDirectory()).path != root.path) {
      throw MigrationIssue.changed;
    }
    await _checkRoot(root);
    if (queue.migrationBusy) throw MigrationIssue.busy;
  }

  Future<Map<int, Directory>> _directories() async {
    await _checkRoot(root);
    if (queue.migrationBusy) throw MigrationIssue.busy;
    final result = <int, Directory>{};
    await for (final entry in root.list(followLinks: false)) {
      if (entry is Link) throw MigrationIssue.unsafe;
      if (entry is! Directory) continue;
      final name = p.basename(entry.path);
      if (name.startsWith('.transfer-')) continue;
      final id = int.tryParse(name) ?? LocalWorkMetadataService.parseWorkIdFromName(name);
      if (id == null || id == 0) continue;
      if (result.containsKey(id)) throw MigrationIssue.unsafe;
      result[id] = entry;
    }
    return result;
  }

  Future<JsonMap> _metadata(int id, Directory dir) async {
    if (await FileSystemEntity.isLink(dir.path)) throw MigrationIssue.unsafe;
    final file = File(p.join(dir.path, _meta));
    final tasks = queue.tasks.where((t) => t.workId == id);
    if (await FileSystemEntity.isLink(file.path)) throw MigrationIssue.unsafe;
    if (await file.exists()) {
      if (await file.length() > _maxHeader) throw MigrationIssue.damaged;
      return cleanWork(jsonDecode(await file.readAsString()), id);
    }
    final first = tasks.firstOrNull;
    if (first == null) throw MigrationIssue.noMetadata;
    return cleanWork(first.workMetadata ?? {'id': id, 'title': first.workTitle}, id);
  }

  Future<_Work?> _scan(int id, Directory dir, {bool local = false, bool estimating = false}) async {
    final meta = await _metadata(id, dir);
    final files = <JsonMap>[];
    final tasks = <String, DownloadTask>{};
    for (final task in queue.tasks.where((t) => t.workId == id)) {
      // Never collapse a traversal segment into a different file's identity.
      final path = task.fileName.replaceAll('\\', '/');
      checkMigrationPath(path);
      if (tasks.containsKey(path)) throw MigrationIssue.unsafe;
      tasks[path] = task;
    }
    // Paused/failed tasks and leftover browser parts can share a work with
    // finished tracks. Never replace a destination containing either.
    final unfinished = {
      for (final entry in tasks.entries)
        if (entry.value.status != DownloadStatus.completed) entry.key,
    };
    if (local && unfinished.isNotEmpty) throw MigrationIssue.busy;
    final parts = <String>{};
    var excluded = false;
    await for (final entry in dir.list(recursive: true, followLinks: false)) {
      if (entry is Link) throw MigrationIssue.unsafe;
      if (entry is! File) continue;
      final relative = p.relative(entry.path, from: dir.path);
      if (relative == _meta) continue;
      if (relative.endsWith('.downloading')) {
        if (local) throw MigrationIssue.busy;
        final finalName = relative.replaceFirst(
          RegExp(r'(?:\.browser|\.mux|\.hls(?:\.\d+)?|(?<=\.m4a)\.vtt)?\.downloading$'),
          '',
        );
        parts.add(finalName);
        continue;
      }
      if (unfinished.contains(relative)) continue;
      if (!_allowed(relative)) {
        report.omit(id, _supported(relative) ? ExportOmission.privateFile : ExportOmission.format, relative);
        if (local) throw MigrationIssue.noCompleteFiles;
        tasks.remove(relative);
        excluded = true;
        continue;
      }
      await _regular(dir, relative);
      if (_textTypes.contains(p.extension(relative).toLowerCase()) && await _sensitiveText(entry)) {
        if (local) throw MigrationIssue.unsafe;
        tasks.remove(relative);
        excluded = true;
        report.omit(id, ExportOmission.privateFile, relative);
        continue;
      }
      // The manifest always stores 64 hex digits. Only real exports read and hash media.
      final digest = estimating ? '0' * 64 : await _hash(entry);
      final task = tasks[relative];
      final length = await entry.length();
      final expected = task?.totalBytes ?? task?.downloadedBytes ?? 0;
      if (length == 0 || (expected > 0 && expected != length)) throw MigrationIssue.damaged;
      if (!estimating && task?.isHls == true && task!.hls!['digest'] != digest) throw MigrationIssue.damaged;
      files.add({
        'path': relative,
        'bytes': length,
        'sha256': digest,
        if (task != null) ..._taskFields(task),
      });
    }
    files.sort((a, b) => (a['path'] as String).compareTo(b['path']));
    final work = _Work(meta, files);
    final paths = work.paths;
    if (local) {
      if (!paths.containsAll(tasks.keys)) throw MigrationIssue.missingFiles;
      if (files.isEmpty) throw MigrationIssue.noResources;
      return work;
    }
    for (final path in {...unfinished, ...parts}) {
      report.omit(id, ExportOmission.unfinished, path);
    }
    // A final file shadowed by its own part has ambiguous completion. Keep
    // the same protection as DownloadService._completeFile.
    if (parts.any(paths.contains)) throw MigrationIssue.partialConflict;
    final missing = tasks.keys.where(
      (path) => !unfinished.contains(path) && !parts.contains(path) && !paths.contains(path),
    );
    for (final path in missing) {
      report.omit(id, ExportOmission.missing, path);
    }
    if (files.isEmpty) {
      if (excluded || unfinished.isNotEmpty || parts.isNotEmpty) throw MigrationIssue.noCompleteFiles;
      if (tasks.isNotEmpty || (meta['children'] as List?)?.isNotEmpty == true) {
        throw MigrationIssue.missingFiles;
      }
      report.omit(id, ExportOmission.emptyFolder);
      report.skipped++;
      return null;
    }
    if (work.tasks().isEmpty) throw MigrationIssue.noResources;
    return work;
  }

  Future<({Map<int, Directory> dirs, List<_Work> works, JsonMap snapshot, Uint8List header, int bytes})>
  _prepare({required bool includeDownloads, required bool estimating}) async {
    final dirs = includeDownloads ? await _directories() : <int, Directory>{};
    final works = <_Work>[];
    for (final entry in dirs.entries) {
      progress(MigrationPhase.scanning, '#${entry.key}', 0, 0);
      try {
        final work = await _scan(entry.key, entry.value, estimating: estimating);
        if (work != null) works.add(work);
      } on MigrationIssue catch (e) {
        if (e == MigrationIssue.unsafe) rethrow;
        report.failures['#${entry.key}'] = e;
      }
    }
    final snapshot = await migrationSnapshot();
    rewriteTracks(
      snapshot['backup'],
      root.path,
      {for (final w in works) w.id: w.paths},
      exporting: true,
      metadataOnly: !includeDownloads,
      folders: dirs.map((id, d) => MapEntry(id, p.basename(d.path))),
    );
    final payload = jsonEncode({...snapshot, if (!includeDownloads) 'metadataOnly': true, 'works': works});
    if (containsMigrationSecret(payload)) throw MigrationIssue.unsafe;
    final header = utf8.encode(payload);
    if (header.length > _maxHeader) throw MigrationIssue.unsupported;
    final bytes = works.fold<int>(44 + header.length, (sum, w) => sum + w.size);
    return (dirs: dirs, works: works, snapshot: snapshot, header: header, bytes: bytes);
  }

  Future<int?> estimate({required bool includeDownloads}) async {
    // Preview omissions and counts must never affect the actual export report.
    final preview = DataMigration(root, document, (_, _, _, _) {});
    try {
      return (await preview._prepare(includeDownloads: includeDownloads, estimating: true)).bytes;
    } catch (_) {
      return null;
    }
  }

  Future<MigrationReport> export({bool includeDownloads = true}) async {
    final (:dirs, :works, :snapshot, :header, :bytes) = await _prepare(
      includeDownloads: includeDownloads,
      estimating: false,
    );
    _total = bytes - header.length - 44;
    if (await document.space() < bytes + storageReserve) throw MigrationIssue.space;
    await document.create();
    await document.write(
      Uint8List.fromList([
        ...ascii.encode(_magic),
        ...(ByteData(4)..setUint32(0, header.length)).buffer.asUint8List(),
        ...sha256.convert(header).bytes,
      ]),
    );
    for (var i = 0; i < header.length; i += _chunk) {
      await document.write(Uint8List.sublistView(header, i, min(i + _chunk, header.length)));
    }
    for (final w in works) {
      final dir = dirs[w.id]!;
      for (final f in w.files) {
        await _regular(dir, f['path']);
        final input = await File(p.join(dir.path, f['path'])).open();
        try {
          while (true) {
            final data = await input.read(_chunk);
            if (data.isEmpty) break;
            await document.write(data);
            _done += data.length;
            if (_done > _total) throw MigrationIssue.changed;
            progress(MigrationPhase.copying, w.title, _done, _total);
          }
        } finally {
          await input.close();
        }
      }
    }
    await _consume(expected: sha256.convert(header));
    report.document = await document.publish();
    report.copied = works.length;
    report.settings = (snapshot['settings'] as Map).length;
    for (final c in PortableBackupCategory.values) {
      report.records += (snapshot['backup'][c.name] as List).length;
    }
    return report;
  }

  Future<Uint8List> _read(int size) async {
    final result = Uint8List(size);
    for (var i = 0; i < size; i += _chunk) {
      final n = min(size - i, _chunk);
      final data = await document.read(n);
      if (data.length != n) throw MigrationIssue.damaged;
      result.setRange(i, i + n, data);
    }
    return result;
  }

  List<_Work> _parse(JsonMap data) {
    final seen = <int>{};
    final identities = <String>{};
    final works = <_Work>[];
    _total = 0;
    for (final JsonMap raw in data['works']) {
      final int id = raw['metadata']['id'];
      final meta = cleanWork(raw['metadata'], id);
      final identity = _identity(meta);
      if (id == 0 || !seen.add(id) || (identity != null && !identities.add(identity))) {
        throw MigrationIssue.damaged;
      }
      final paths = <String>{};
      final files = <JsonMap>[];
      for (final JsonMap f in raw['files']) {
        final String path = f['path'];
        checkMigrationPath(path);
        if (!_allowed(path) || !paths.add(path.toLowerCase())) throw MigrationIssue.unsafe;
        final int length = f['bytes'];
        if (length <= 0 ||
            length > 1 << 44 ||
            _total > 1 << 50 ||
            !RegExp(r'^[a-f0-9]{64}$').hasMatch(f['sha256'])) {
          throw MigrationIssue.damaged;
        }
        _total += length;
        final sanitized = const PortableBackupSanitizer().sanitizeMap(f);
        if (sanitized['path'] != path) throw MigrationIssue.unsafe;
        files.add(sanitized);
      }
      final w = _Work(meta, files);
      final tasks = w.tasks();
      if (tasks.isEmpty ||
          tasks.map((t) => t.id).toSet().length != tasks.length ||
          (id < 0 && tasks.any((t) => !DownloadService.isExtensionTask(t)))) {
        throw MigrationIssue.unsupported;
      }
      works.add(w);
    }
    return works;
  }

  Future<MigrationReport> import({
    required ResolveWork resolve,
    required Future<ConflictChoice> Function(int count) metadata,
  }) async {
    try {
      await _consume(resolve: resolve, decide: metadata);
    } on FormatException {
      throw MigrationIssue.damaged;
    } on TypeError {
      throw MigrationIssue.damaged;
    }
    return report;
  }

  Future<void> _consume({
    Digest? expected,
    ResolveWork? resolve,
    Future<ConflictChoice> Function(int)? decide,
  }) async {
    await document.rewind();
    final prefix = await _read(44);
    final size = ByteData.sublistView(prefix).getUint32(8);
    if (ascii.decode(prefix.sublist(0, 8)) != _magic || size > _maxHeader) throw MigrationIssue.damaged;
    final header = await _read(size);
    final digest = sha256.convert(header);
    if (digest != Digest(prefix.sublist(12)) || expected != null && expected != digest) {
      throw MigrationIssue.damaged;
    }
    final payload = utf8.decode(header);
    if (containsMigrationSecret(payload)) throw MigrationIssue.unsafe;
    final JsonMap data = jsonDecode(payload);
    if (data.containsKey('metadataOnly') && data['metadataOnly'] is! bool) throw MigrationIssue.damaged;
    report.metadataOnly = data['metadataOnly'] == true;
    if (report.metadataOnly && (data['works'] as List).isNotEmpty) throw MigrationIssue.damaged;
    final works = _parse(data);
    final verify = expected != null;
    final folders = verify || report.metadataOnly ? <int, Directory>{} : await _directories();
    final locations = <String, int>{};
    if (!verify) {
      await _checkDestination();
      for (final entry in folders.entries) {
        try {
          final key = _identity(await _metadata(entry.key, entry.value));
          if (key != null) locations[key] = entry.key;
        } on MigrationIssue catch (e) {
          if (e == MigrationIssue.unsafe) rethrow;
        }
      }
      if (data['settings'] is! JsonMap ||
          data['backup'] is! JsonMap ||
          PortableBackupCategory.values.any((c) => data['backup'][c.name] is! List)) {
        throw MigrationIssue.damaged;
      }
      final preview = await PortableBackupService.instance.previewRestore(jsonEncode(data['backup']));
      if (preview.summary.values.any((v) => v.issue != null || v.skipped > 0)) throw MigrationIssue.metadata;
      if ((await space(root.path) ?? 0) < _total + size + storageReserve) throw MigrationIssue.space;
    }
    _done = 0;
    final stages = <int, Directory>{};
    final accepted = <int, Set<String>>{};
    final rejected = <int>{};
    if (!verify && works.isNotEmpty) {
      for (final work in works) {
        stages[work.id] = await root.createTemp('.transfer-');
      }
      await queue.trackMigrationStages(root, stages.values);
    }
    try {
      for (final work in works) {
        Directory? next;
        if (!verify) {
          final stage = stages[work.id]!;
          if (await FileSystemEntity.isLink(stage.path)) throw MigrationIssue.unsafe;
          next = await Directory(p.join(stage.path, 'new')).create();
        }
        for (final f in work.files) {
          final file = next == null ? null : File(p.join(next.path, f['path']));
          if (file != null) {
            await file.parent.create(recursive: true);
            await file.create(exclusive: true);
            await _regular(next!, f['path']);
          }
          final output = await file?.open(mode: FileMode.writeOnly);
          Stream<List<int>> chunks() async* {
            int left = f['bytes'];
            while (left > 0) {
              final block = await _read(min(_chunk, left));
              await output?.writeFrom(block);
              left -= block.length;
              _done += block.length;
              progress(verify ? MigrationPhase.verifying : MigrationPhase.copying, work.title, _done, _total);
              yield block;
            }
          }

          try {
            if ((await sha256.bind(chunks()).first).toString() != f['sha256']) throw MigrationIssue.damaged;
            await output?.flush();
          } finally {
            await output?.close();
          }
          if (file != null) {
            progress(MigrationPhase.verifying, work.title, _done, _total);
            if (await _hash(file) != f['sha256']) throw MigrationIssue.damaged;
            if (_textTypes.contains(p.extension(file.path).toLowerCase()) && await _sensitiveText(file)) {
              throw MigrationIssue.unsafe;
            }
          }
        }
      }
      if ((await document.read(1)).isNotEmpty) throw MigrationIssue.damaged;
      if (verify) return;
      for (final w in works) {
        progress(MigrationPhase.installing, w.title, _done, _total);
        final stage = stages[w.id]!;
        try {
          final identity = _identity(w.meta);
          if (identity != null && locations[identity] != null && locations[identity] != w.id) {
            throw MigrationIssue.changed;
          }
          if (await _install(w, stage, folders[w.id], resolve!)) {
            accepted[w.id] = w.paths;
          } else {
            rejected.add(w.id);
          }
        } catch (e) {
          rejected.add(w.id);
          report.failures['${w.title} (#${w.id})'] = e is MigrationIssue ? e : MigrationIssue.storage;
        }
      }
      rewriteTracks(
        data['backup'],
        root.path,
        accepted,
        exporting: false,
        metadataOnly: report.metadataOnly,
        folders: folders.map((id, d) => MapEntry(id, p.basename(d.path))),
      );
      await _checkDestination();
      await restoreMigrationMetadata(data, rejected, report, (count) async {
        final choice = await decide!(count);
        await _checkDestination();
        return choice;
      });
    } finally {
      if (stages.isNotEmpty) await queue.clearMigrationStages(originalRoot: root);
    }
  }

  Future<bool> _install(_Work w, Directory stage, Directory? old, ResolveWork resolve) async {
    final dir = old ?? Directory(p.join(root.path, '${w.id}'));
    final next = Directory(p.join(stage.path, 'new'));
    final before = queue.tasks.where((t) => t.workId == w.id).toList();
    final tasks = w.tasks();
    final incomingPaths = w.paths;
    if (old != null) {
      final local = (await _scan(w.id, old, local: true))!;
      final existing = {for (final f in local.files) f['path']: f};
      final same = _identity(w.meta) != null && _identity(w.meta) == _identity(local.meta);
      final compatible =
          same &&
          w.files.every(
            (f) => existing[f['path']] == null || jsonEncode(f) == jsonEncode(existing[f['path']]),
          );
      if (compatible && local.paths.containsAll(incomingPaths)) {
        report.existing++;
        return true;
      }
      final additional = local.files.where((f) => !incomingPaths.contains(f['path'])).toList();
      final both =
          compatible &&
          additional.isNotEmpty &&
          before.every((t) => incomingPaths.contains(t.fileName) || !tasks.any((v) => v.id == t.id));
      report.conflicts++;
      final choice = await resolve('${w.title} (#${w.id})', '${local.title} (#${local.id})', both);
      if (choice == ConflictChoice.skip) {
        report.skipped++;
        return false;
      }
      await _checkDestination();
      // The dialog can stay open indefinitely. Recheck against the original
      // manifest, never a new digest calculated from potentially damaged data.
      for (final f in w.files) {
        await _regular(next, f['path']);
        if (await _hash(File(p.join(next.path, f['path']))) != f['sha256']) throw MigrationIssue.damaged;
      }
      if (choice == ConflictChoice.both) {
        if (!both) throw MigrationIssue.unsafe;
        final bytes = additional.fold<int>(0, (sum, f) => sum + (f['bytes'] as int));
        if ((await space(root.path) ?? 0) < bytes + storageReserve) throw MigrationIssue.space;
        for (final f in additional) {
          final String path = f['path'];
          await _regular(old, path);
          final output = File(p.join(next.path, path));
          await output.parent.create(recursive: true);
          if (await output.exists()) throw MigrationIssue.unsafe;
          await File(p.join(old.path, path)).copy(output.path);
          if (await _hash(output) != f['sha256']) throw MigrationIssue.damaged;
        }
        tasks.addAll(before.where((t) => !incomingPaths.contains(t.fileName)));
        for (final t in local.tasks()) {
          if (!incomingPaths.contains(t.fileName) && !before.any((v) => v.id == t.id)) tasks.add(t);
        }
        // Preserve the local tree. A disk refresh will discover any extra
        // paths whose parents also exist in the incoming tree.
        final children = List<dynamic>.of((w.meta['children'] as List?) ?? []);
        final titles = {for (final item in children) item['title']};
        for (final item in (local.meta['children'] as List?) ?? []) {
          if (titles.add(item['title'])) children.add(item);
        }
        w.meta['children'] = children;
        w.meta['localCoverPath'] ??= local.meta['localCoverPath'];
      }
      if (jsonEncode(await _scan(w.id, old, local: true)) != jsonEncode(local)) throw MigrationIssue.changed;
    } else if (before.isNotEmpty ||
        await FileSystemEntity.type(dir.path, followLinks: false) != FileSystemEntityType.notFound) {
      throw MigrationIssue.changed;
    }
    if (await FileSystemEntity.isLink(stage.path) || await FileSystemEntity.isLink(next.path)) {
      throw MigrationIssue.unsafe;
    }
    w.meta['localWorkDirName'] = p.basename(dir.path);
    final metaFile = File(p.join(next.path, _meta));
    final encoded = utf8.encode(jsonEncode(w.meta));
    await metaFile.create(exclusive: true);
    await metaFile.writeAsBytes(encoded, flush: true);
    if (await _hash(metaFile) != sha256.convert(encoded).toString()) throw MigrationIssue.damaged;
    await queue.installMigratedWork(stage, dir, w.id, tasks, before, replacing: old != null);
    report.copied++;
    return true;
  }
}
