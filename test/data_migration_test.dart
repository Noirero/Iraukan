import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:kikoeru_flutter/src/models/audio_track.dart';
import 'package:kikoeru_flutter/src/models/download_task.dart';
import 'package:kikoeru_flutter/src/models/history_record.dart';
import 'package:kikoeru_flutter/src/models/listening_moment.dart';
import 'package:kikoeru_flutter/src/models/local_collection.dart';
import 'package:kikoeru_flutter/src/models/local_work_mark.dart';
import 'package:kikoeru_flutter/src/models/work.dart';
import 'package:kikoeru_flutter/src/screens/data_migration_screen.dart';
import 'package:kikoeru_flutter/src/services/data_migration.dart';
import 'package:kikoeru_flutter/src/services/download_chapters.dart';
import 'package:kikoeru_flutter/src/services/download_service.dart';
import 'package:kikoeru_flutter/src/services/history_database.dart';
import 'package:kikoeru_flutter/src/services/listening_moment_service.dart';
import 'package:kikoeru_flutter/src/services/local_collection_service.dart';
import 'package:kikoeru_flutter/src/services/local_work_mark_service.dart';
import 'package:kikoeru_flutter/src/services/migration_metadata.dart';
import 'package:kikoeru_flutter/src/services/storage_service.dart';
import 'package:kikoeru_flutter/src/services/track_playback_progress_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Document extends MigrationDocument {
  final bytes = <int>[];
  int offset = 0, available = 1 << 34;
  bool created = false, published = false;
  @override
  Future<int> space() async => available;
  @override
  Future<void> create() async {
    created = true;
    bytes.clear();
  }

  @override
  Future<void> write(Uint8List data) async => bytes.addAll(data);
  @override
  Future<void> rewind() async => offset = 0;
  @override
  Future<Uint8List> read(int count) async {
    final start = offset;
    offset = min(bytes.length, offset + count);
    return Uint8List.fromList(bytes.sublist(start, offset));
  }

  @override
  Future<String> publish() async {
    published = true;
    return 'fixture.hiraukan';
  }

  void edit(void Function(JsonMap) change) {
    final length = ByteData.sublistView(Uint8List.fromList(bytes.sublist(8, 12))).getUint32(0);
    final JsonMap data = jsonDecode(utf8.decode(bytes.sublist(44, 44 + length)));
    change(data);
    final header = utf8.encode(jsonEncode(data));
    bytes.replaceRange(8, 44 + length, [
      ...(ByteData(4)..setUint32(0, header.length)).buffer.asUint8List(),
      ...sha256.convert(header).bytes,
      ...header,
    ]);
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp, source, target;
  late SharedPreferences prefs;
  late DownloadService queue;
  late _Document doc;
  final history = HistoryDatabase.instance;
  final marks = LocalWorkMarkService.instance;
  final now = DateTime.utc(2026);
  const work = Work(id: 123456, title: 'Rain', sourceId: 'RJ123456');
  const hash = 'hentai_asmr:123456:rain';
  const audio = 'disc/rain.m4a';
  File file(Directory root, String path) => File('${root.path}/123456/$path');
  Future<File> write(Directory root, String path, String data) async {
    final output = file(root, path);
    await output.parent.create(recursive: true);
    return output.writeAsString(data);
  }

  final phases = <MigrationPhase>{};
  DataMigration service(Directory root) => DataMigration(root, doc, (phase, title, bytes, total) {
    phases.add(phase);
    expect(bytes, lessThanOrEqualTo(total));
  }, space: (_) async => doc.available);
  Future<MigrationReport> restore({ConflictChoice choice = ConflictChoice.skip, ResolveWork? resolve}) =>
      service(target).import(resolve: resolve ?? (_, _, _) async => choice, metadata: (_) async => choice);
  Future<void> select(Directory root) async {
    await prefs.clear();
    await history.clear();
    await prefs.setString('custom_download_path', root.path);
    queue = DownloadService.resetForTesting(Dio().httpClientAdapter);
  }

  setUpAll(() async {
    temp = await Directory.systemTemp.createTemp('hiraukan_transfer');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => temp.path,
    );
    Hive.init(temp.path);
    SharedPreferences.setMockInitialValues({});
    await StorageService.init();
    prefs = await StorageService.getPrefs();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await databaseFactory.setDatabasesPath(temp.path);
  });
  setUp(() async {
    phases.clear();
    doc = _Document();
    source = await temp.createTemp('beta');
    target = await temp.createTemp('production');
    await select(source);
    await write(
      source,
      'work_metadata.json',
      jsonEncode({
        ...work.toJson(),
        'pin': 'dummy-pin',
        'privateKey': 'dummy-key',
        'children': [
          {
            'title': 'Rain',
            'hash': hash,
            'localRelativePath': audio,
            'mediaDownloadUrl': 'https://test.invalid/a?token=dummy-url',
          },
        ],
      }),
    );
    await write(source, audio, 'fixture-audio');
    await write(source, 'cover.jpg', 'cover');
    await write(source, 'disc/ja.srt', '00:00:00,001 --> 00:00:01,000\n雨');
    await write(source, 'extras/notes.txt', 'bonus');
    await write(source, 'extras/page.png', 'art');
  });
  tearDownAll(() async {
    await (await history.database).close();
    await Hive.close();
    await temp.delete(recursive: true);
  });

  test('verified cross-root copy preserves chapters, positions, marks and safe preferences', () async {
    final task = DownloadTask(
      id: '123456:hash:$hash',
      workId: work.id,
      workTitle: work.title,
      fileName: audio,
      hash: hash,
      downloadUrl: 'https://example.test/dummy-credential',
      status: DownloadStatus.completed,
      createdAt: now,
      totalBytes: 13,
      downloadedBytes: 13,
      chapters: const {
        'source': 'hentai_asmr',
        'work': 'rain',
        'media': hash,
        'rows': [
          {'id': 'a', 'title': 'One', 'start': 0, 'end': 5000},
          {'id': 'b', 'title': 'Two', 'start': 5000, 'end': 15000},
        ],
      },
    );
    await prefs.setString('download_tasks', jsonEncode([task]));
    await queue.initialize();
    final track = localChapters(task, file(source, audio).path).last;
    await history.addOrUpdate(
      HistoryRecord(work: work, lastPlayedTime: now, lastTrack: track, lastPositionMs: 3100),
    );
    await ListeningMomentService.instance.save([
      ListeningMoment(id: '1', trackIdentity: 'rain', track: track, positionMs: 2000, createdAt: now),
    ]);
    await TrackPlaybackProgressStore.instance.save(track, const Duration(milliseconds: 3100));
    await LocalCollectionService.instance.save([
      LocalCollection(id: 'list', name: 'Rain', createdAt: now, updatedAt: now, works: [work]),
    ]);
    await marks.save([
      for (final status in LocalMarkStatus.values)
        LocalWorkMark(
          key: 'source:RJ${123456 + status.index}',
          work: Work(id: 123456 + status.index, title: 'Rain', sourceId: 'RJ${123456 + status.index}'),
          isFavorite: true,
          updatedAt: now,
          rating: 4,
          status: status,
        ),
    ]);
    await prefs.setInt('theme_mode', 2);
    await prefs.setString('vpn_config', '[Interface]\nPrivateKey=dummy-vpn');
    await prefs.setString('cookie', 'dummy-cookie');
    await write(source, 'wg.conf', '[Interface]\nPrivateKey=dummy-config');
    await write(source, 'readme.txt', '[Interface]\nPrivateKey=dummy-key');
    final original = await file(source, 'work_metadata.json').readAsBytes();
    final result = await service(source).export();
    expect(result.failures, isEmpty);
    expect(doc.published, isTrue);
    expect(utf8.decode(doc.bytes, allowMalformed: true), isNot(contains('dummy-')));
    expect(await file(source, 'work_metadata.json').readAsBytes(), original);
    await select(target);
    await prefs.setString('pin', 'destination');
    await prefs.setString('library_region', 'local');
    await prefs.setInt('theme_mode', 1);
    final restored = await restore();
    expect(restored.failures, isEmpty);
    expect(restored.copied, 1);
    expect(phases, containsAll(MigrationPhase.values));
    expect(prefs.getString('pin'), 'destination');
    expect(prefs.getString('library_region'), 'local');
    expect(prefs.getInt('theme_mode'), 1);
    expect(prefs.containsKey('vpn_config'), isFalse);
    expect(prefs.containsKey('cookie'), isFalse);
    for (final path in [audio, 'cover.jpg', 'disc/ja.srt', 'extras/notes.txt', 'extras/page.png']) {
      expect(
        sha256.convert(await file(target, path).readAsBytes()),
        sha256.convert(await file(source, path).readAsBytes()),
      );
    }
    expect(await file(target, 'wg.conf').exists(), isFalse);
    expect(await file(target, 'readme.txt').exists(), isFalse);
    final record = (await history.getAllHistory()).single;
    expect(record.lastPositionMs, 3100);
    expect(record.lastTrack!.url, 'file://${file(target, audio).path}');
    expect((await ListeningMomentService.instance.load()).single.track.url, record.lastTrack!.url);
    expect((await LocalCollectionService.instance.load()).single.works.single.sourceId, 'RJ123456');
    expect((await marks.load()).map((m) => m.status), unorderedEquals(LocalMarkStatus.values));
    expect((await marks.load()).every((m) => m.isFavorite && m.rating == 4), isTrue);
    expect((await TrackPlaybackProgressStore.instance.load(track))!.position.inMilliseconds, 3100);
    expect(await queue.getDownloadedFilePath(work.id, hash), file(target, audio).path);
    final reloaded = DownloadTask.fromJson(
      (jsonDecode(prefs.getString('download_tasks')!) as List).singleWhere((t) => t['hash'] == hash),
    );
    expect(localChapters(reloaded, file(target, audio).path).last.startOffset, const Duration(seconds: 5));
    final repeated = await restore(choice: ConflictChoice.replace);
    expect(repeated.existing, 1);
    expect(prefs.getInt('theme_mode'), 2);
    expect(queue.tasks.where((t) => t.hash == hash), hasLength(1));
  });

  test('estimates match both documents; default export keeps the original full format', () async {
    await write(source, 'EroVoice/album.rar.browser.downloading', 'partial');
    final migration = service(source);
    final full = await migration.estimate(includeDownloads: true);
    final small = await migration.estimate(includeDownloads: false);
    expect(full, greaterThan(small!));
    expect(doc.created, isFalse);
    expect(migration.report.omissions, isEmpty);
    final report = await migration.export();
    expect(report.metadataOnly, isFalse);
    expect(report.omissions.values.single, 1);
    expect(doc.bytes.length, full);
    expect(ascii.decode(doc.bytes.take(8).toList()), 'HIRAU001');
    final size = ByteData.sublistView(Uint8List.fromList(doc.bytes.sublist(8, 12))).getUint32(0);
    final JsonMap header = jsonDecode(utf8.decode(doc.bytes.sublist(44, 44 + size)));
    expect(header.containsKey('metadataOnly'), isFalse);
    await select(target);
    expect((await restore()).copied, 1);
    expect(await file(target, audio).readAsString(), 'fixture-audio');
  });

  test('metadata alone keeps library records, chapters and progress without playable files', () async {
    final track = AudioTrack(
      id: 'rain-2',
      title: 'Rain',
      workId: work.id,
      hash: hash,
      sourceKey: 'hentai_asmr',
      sourceTrackId: 'rain-2',
      url: 'file://${file(source, audio).path}',
      startOffset: const Duration(seconds: 5),
      playbackHeaders: const {'Cookie': 'dummy-secret'},
    );
    await history.addOrUpdate(
      HistoryRecord(work: work, lastPlayedTime: now, lastTrack: track, lastPositionMs: 3100),
    );
    await ListeningMomentService.instance.save([
      ListeningMoment(
        id: '1',
        trackIdentity: 'rain',
        track: track.copyWith(url: 'https://example.test/song'),
        positionMs: 1200,
        createdAt: now,
      ),
    ]);
    await TrackPlaybackProgressStore.instance.save(track, const Duration(milliseconds: 3100));
    await LocalCollectionService.instance.save([
      LocalCollection(id: 'list', name: 'Rain', createdAt: now, updatedAt: now, works: [work]),
    ]);
    await marks.save([
      LocalWorkMark(
        key: 'source:RJ123456',
        work: work,
        isFavorite: true,
        rating: 4,
        status: LocalMarkStatus.listening,
        updatedAt: now,
      ),
    ]);
    await prefs.setInt('theme_mode', 2);
    for (final key in ['account', 'pin', 'token', 'cookie', 'vpn_config', 'password']) {
      await prefs.setString(key, 'dummy-$key');
    }
    final migration = service(source);
    final size = await migration.estimate(includeDownloads: false);
    final report = await migration.export(includeDownloads: false);
    expect(report.metadataOnly, isTrue);
    expect(report.records, 4);
    expect(report.copied, 0);
    expect(doc.bytes.length, size);
    expect(phases, isEmpty);
    final payload = utf8.decode(doc.bytes.sublist(44));
    expect(jsonDecode(payload)['works'], isEmpty);
    for (final value in ['dummy-', 'fixture-audio', 'example.test/song', source.path, 'hiraukan-file:']) {
      expect(payload, isNot(contains(value)));
    }
    expect(await file(source, audio).readAsString(), 'fixture-audio');
    await select(target);
    final result = await restore();
    expect(result.metadataOnly, isTrue);
    expect(result.records, 4);
    expect(result.failures, isEmpty);
    expect(target.listSync(), isEmpty);
    expect(queue.tasks, isEmpty);
    expect(await queue.getDownloadedFilePath(work.id, hash), isNull);
    final row = (await history.getAllHistory()).single;
    expect(row.lastPositionMs, 3100);
    expect(row.lastTrack!.url, isEmpty);
    expect(row.lastTrack!.startOffset, track.startOffset);
    expect((await ListeningMomentService.instance.load()).single.track.url, isEmpty);
    expect((await TrackPlaybackProgressStore.instance.load(row.lastTrack!))!.position.inMilliseconds, 3100);
    expect((await LocalCollectionService.instance.load()).single.works.single.id, work.id);
    final mark = (await marks.load()).single;
    expect(mark.isFavorite, isTrue);
    expect(mark.rating, 4);
    expect(mark.status, LocalMarkStatus.listening);
    expect(prefs.getInt('theme_mode'), 2);
    expect((await restore()).records, 0);
    expect(await service(target).estimate(includeDownloads: false), isNotNull);
  });

  test('metadata replacement cannot touch existing audio or its queue', () async {
    await prefs.setInt('theme_mode', 2);
    await service(source).export(includeDownloads: false);
    await select(target);
    await prefs.setInt('theme_mode', 1);
    await write(target, 'work_metadata.json', jsonEncode(work));
    final existing = await write(target, audio, 'keep');
    await queue.initialize();
    final saved = prefs.getString('download_tasks');
    expect(queue.tasks, isNotEmpty);
    final result = await restore(
      choice: ConflictChoice.replace,
      resolve: (_, _, _) async => fail('metadata must never offer a folder swap'),
    );
    expect(result.conflicts, 1);
    expect(prefs.getInt('theme_mode'), 2);
    expect(await existing.readAsString(), 'keep');
    expect(prefs.getString('download_tasks'), saved);
    expect(target.listSync(), hasLength(1));
  });

  test('unavailable downloads leave a usable metadata estimate, space check and checksum', () async {
    final migration = service(Directory('${temp.path}/unmounted'));
    expect(await migration.estimate(includeDownloads: true), isNull);
    final size = (await migration.estimate(includeDownloads: false))!;
    doc.available = 256 * 1024 * 1024 + size - 1;
    await expectLater(migration.export(includeDownloads: false), throwsA(MigrationIssue.space));
    expect(doc.created, isFalse);
    doc.available++;
    await migration.export(includeDownloads: false);
    expect(doc.bytes.length, size);
    doc.bytes.last ^= 1;
    await select(target);
    await expectLater(restore(), throwsA(MigrationIssue.damaged));
    expect(target.listSync(), isEmpty);
  });

  test('a metadata-only declaration cannot smuggle a file into the destination', () async {
    await service(source).export();
    doc.edit((header) => header['metadataOnly'] = true);
    await select(target);
    await expectLater(restore(), throwsA(MigrationIssue.damaged));
    expect(target.listSync(), isEmpty);
    expect(queue.tasks, isEmpty);
  });

  test('same title and numeric slot are not shared identity; skip and replace are explicit', () async {
    await service(source).export();
    await select(target);
    await write(target, 'work_metadata.json', jsonEncode({...work.toJson(), 'source_id': 'RJ123457'}));
    final local = await write(target, audio, 'unrelated');
    final skipped = await restore(
      resolve: (_, _, both) async {
        expect(both, isFalse);
        return ConflictChoice.skip;
      },
    );
    expect(skipped.conflicts, 1);
    expect(skipped.skipped, 1);
    expect(await local.readAsString(), 'unrelated');
    expect((await restore(choice: ConflictChoice.replace)).copied, 1);
    expect(await local.readAsString(), 'fixture-audio');
    expect(await file(source, audio).readAsString(), 'fixture-audio');
  });

  test('same canonical code combines disjoint files only when selected', () async {
    await service(source).export();
    await select(target);
    await write(target, 'work_metadata.json', jsonEncode({...work.toJson(), 'source_id': 'rj00123456'}));
    final extra = await write(target, 'other.wav', 'existing');
    final report = await restore(
      resolve: (_, _, both) async {
        expect(both, isTrue);
        return ConflictChoice.both;
      },
    );
    expect(report.copied, 1);
    expect(await extra.readAsString(), 'existing');
    expect(await file(target, audio).readAsString(), 'fixture-audio');
  });

  test('truncation and same-size corruption leave the destination intact; retry succeeds', () async {
    await service(source).export();
    await select(target);
    final last = doc.bytes.removeLast();
    await expectLater(restore(), throwsA(MigrationIssue.damaged));
    doc.bytes.add(last ^ 1);
    await expectLater(restore(), throwsA(MigrationIssue.damaged));
    expect(target.listSync(), isEmpty);
    expect(queue.tasks, isEmpty);
    doc.bytes.last = last;
    expect((await restore()).copied, 1);
  });

  test('unsafe manifest paths and symlinks never become file operations', () async {
    await service(source).export();
    await select(target);
    for (final path in ['../escape.txt', '/escape.txt', 'a\\..\\b.txt', 'a/%2e%2e/b.txt']) {
      doc.edit((data) => data['works'][0]['files'][0]['path'] = path);
      await expectLater(restore(), throwsA(MigrationIssue.unsafe));
    }
    expect(target.listSync(), isEmpty);
    await Link(file(source, 'outside.txt').path).create(file(source, audio).path);
    await select(source);
    await expectLater(service(source).export(), throwsA(MigrationIssue.unsafe));
  });

  test('a persisted traversal cannot become an ordinary unfinished download', () async {
    final task = DownloadTask(
      id: 'pending',
      workId: work.id,
      workTitle: work.title,
      fileName: r'..\missing.rar',
      status: DownloadStatus.failed,
      downloadUrl: '',
      createdAt: now,
    );
    await prefs.setString('download_tasks', jsonEncode([task]));
    await queue.initialize();
    await expectLater(service(source).export(), throwsA(MigrationIssue.unsafe));
    expect(doc.created, isFalse);
  });

  test('low space blocks document creation and import before copying', () async {
    doc.available = 256 * 1024 * 1024;
    await expectLater(service(source).export(), throwsA(MigrationIssue.space));
    expect(doc.created, isFalse);
    doc.available = 1 << 34;
    await service(source).export();
    await select(target);
    doc.available = 256 * 1024 * 1024;
    await expectLater(restore(), throwsA(MigrationIssue.space));
    expect(target.listSync(), isEmpty);
  });

  test('process death between folder swap and queue write restores previous generation', () async {
    await select(target);
    final stage = await target.createTemp('.transfer-');
    await Directory('${stage.path}/old').create();
    await File('${stage.path}/old/keep.wav').writeAsString('old');
    await write(target, audio, 'new');
    await prefs.setString(
      'hiraukan_pending_work_swap',
      jsonEncode({
        'stage': stage.uri.pathSegments.reversed.skip(1).first,
        'root': target.path,
        'target': '123456',
        'queue': 'not-written',
      }),
    );
    await queue.recoverMigration();
    await queue.recoverMigration();
    expect(await file(target, 'keep.wav').readAsString(), 'old');
    expect(await file(target, audio).exists(), isFalse);
    expect(await stage.exists(), isFalse);
  });

  test('cleanup only removes recorded staging folders, never an existing lookalike', () async {
    await select(target);
    final stage = await target.createTemp('.transfer-');
    final other = await target.createTemp('.transfer-');
    await queue.trackMigrationStages(target, [stage]);
    await File('${stage.path}/incomplete').writeAsString('partial');
    await queue.clearMigrationStages();
    expect(await stage.exists(), isFalse);
    expect(await other.exists(), isTrue);
  });

  test('a final file beside its own part is ambiguous and never published', () async {
    final partial = await write(source, '$audio.downloading', 'not done');
    final report = await service(source).export();
    expect(report.copied, 0);
    expect(report.failures['#123456'], MigrationIssue.partialConflict);
    expect(await partial.readAsString(), 'not done');
    await select(target);
    expect((await restore()).copied, 0);
    expect(queue.tasks, isEmpty);
  });

  test('an incomplete browser archive does not hide finished tracks and bonuses', () async {
    const archive = 'EroVoice/album.rar';
    final part = await write(source, '$archive.browser.downloading', 'private-dummy-bytes');
    final resources = [
      for (var i = 1; i <= 9; i++) 'EroVoice/$i.mp3',
      'EroVoice/art.jpg',
      'EroVoice/page.jpg',
      'EroVoice/notes.txt',
    ];
    for (final path in resources) {
      await write(source, path, 'finished $path');
    }
    await prefs.setString(
      'download_tasks',
      jsonEncode([
        DownloadTask(
          id: 'pending',
          workId: work.id,
          workTitle: work.title,
          fileName: archive,
          hash: 'ero_voice:browser:fixture',
          status: DownloadStatus.failed,
          downloadUrl: '',
          createdAt: now,
        ),
      ]),
    );
    await queue.initialize();
    final saved = prefs.getString('download_tasks');
    final report = await service(source).export();
    expect(report.copied, 1);
    expect(report.failures, isEmpty);
    expect(report.omissions, {(id: work.id, reason: ExportOmission.unfinished, format: '.rar'): 1});
    expect(prefs.getString('download_tasks'), saved);
    expect(await part.readAsString(), 'private-dummy-bytes');
    expect(utf8.decode(doc.bytes, allowMalformed: true), isNot(contains('private-dummy-bytes')));
    await select(target);
    expect((await restore()).copied, 1);
    for (final path in resources) {
      expect(await file(target, path).readAsString(), 'finished $path');
    }
    expect(await file(target, '$archive.browser.downloading').exists(), isFalse);
    expect(queue.tasks.any((t) => t.fileName == archive), isFalse);
    expect((await restore()).existing, 1);
  });

  test('a leftover browser part without a queue row is skipped; destination parts block swaps', () async {
    const partial = 'EroVoice/old.rar.browser.downloading';
    await write(source, partial, 'incomplete');
    final report = await service(source).export();
    expect(report.copied, 1);
    expect(report.omissions.keys.single.format, '.rar');
    await select(target);
    await write(target, 'work_metadata.json', jsonEncode(work));
    final pending = await write(target, partial, 'keep');
    final result = await restore(choice: ConflictChoice.replace);
    expect(result.failures.values, contains(MigrationIssue.busy));
    expect(await pending.readAsString(), 'keep');
    expect(await file(target, audio).exists(), isFalse);
  });

  test('metadata listing missing files is not a format error or a completed work', () async {
    final root = await temp.createTemp('missing');
    await select(root);
    final meta = await write(
      root,
      'work_metadata.json',
      jsonEncode({
        ...work.toJson(),
        'children': [
          for (var i = 0; i < 24; i++)
            {'type': 'audio', 'title': '$i.mp3', 'localRelativePath': 'tracks/$i.mp3'},
        ],
      }),
    );
    final original = await meta.readAsString();
    final report = await service(root).export();
    expect(report.copied, 0);
    expect(report.failures, {'#123456': MigrationIssue.missingFiles});
    expect(report.omissions, isEmpty);
    expect(await meta.readAsString(), original);
    await select(target);
    expect((await restore()).copied, 0);
    expect(target.listSync(), isEmpty);
  });

  test('an empty folder with work details is skipped without a false format failure', () async {
    final root = await temp.createTemp('empty');
    await select(root);
    await write(root, 'work_metadata.json', jsonEncode({...work.toJson(), 'children': []}));
    await Directory(file(root, 'empty').path).create();
    final report = await service(root).export();
    expect(report.copied, 0);
    expect(report.skipped, 1);
    expect(report.failures, isEmpty);
    expect(report.omissions.keys.single.reason, ExportOmission.emptyFolder);
    await select(target);
    expect((await restore()).copied, 0);
    expect(target.listSync(), isEmpty);
  });

  test('unsupported and private files have separate reasons without exposing names or contents', () async {
    await write(source, 'hidden-name.INI', 'dummy-private');
    await write(source, 'sensitive.txt', 'PrivateKey=dummy-secret');
    final report = await service(source).export();
    expect(report.copied, 1);
    expect(report.omissions, {
      (id: work.id, reason: ExportOmission.format, format: '.ini'): 1,
      (id: work.id, reason: ExportOmission.privateFile, format: '.txt'): 1,
    });
    expect(utf8.decode(doc.bytes, allowMalformed: true), isNot(contains('dummy-')));
  });

  test('an unsupported-only folder reports the extension and never publishes its contents', () async {
    final root = await temp.createTemp('format');
    await select(root);
    await write(root, 'work_metadata.json', jsonEncode(work));
    await write(root, 'setup.INI', 'dummy-private');
    final report = await service(root).export();
    expect(report.copied, 0);
    expect(report.failures['#123456'], MigrationIssue.noCompleteFiles);
    expect(report.omissions, {(id: work.id, reason: ExportOmission.format, format: '.ini'): 1});
    expect(utf8.decode(doc.bytes, allowMalformed: true), isNot(contains('dummy-private')));
  });

  test('destination changing during confirmation cancels replacement', () async {
    await service(source).export();
    await select(target);
    await write(target, 'work_metadata.json', jsonEncode(work));
    final local = await write(target, audio, 'before');
    final result = await restore(
      resolve: (_, _, _) async {
        await local.writeAsString('after');
        return ConflictChoice.replace;
      },
    );
    expect(result.failures.values, contains(MigrationIssue.changed));
    expect(await local.readAsString(), 'after');
  });

  test('switching download root during confirmation writes to neither folder', () async {
    await service(source).export();
    await select(target);
    await write(target, 'work_metadata.json', jsonEncode(work));
    final local = await write(target, audio, 'keep');
    final other = await temp.createTemp('other');
    await expectLater(
      restore(
        resolve: (_, _, _) async {
          await prefs.setString('custom_download_path', other.path);
          return ConflictChoice.replace;
        },
      ),
      throwsA(MigrationIssue.changed),
    );
    expect(await local.readAsString(), 'keep');
    expect(other.listSync(), isEmpty);
    expect(target.listSync(), hasLength(1));
    expect(queue.tasks, isEmpty);
  });

  test('truncating a verified staged file during confirmation fails the original checksum', () async {
    await service(source).export();
    await select(target);
    await write(target, 'work_metadata.json', jsonEncode(work));
    final local = await write(target, audio, 'keep');
    final report = await restore(
      resolve: (_, _, _) async {
        final stage = target.listSync().singleWhere((d) => d.path.contains('/.transfer-'));
        await File('${stage.path}/new/$audio').writeAsString('fixture');
        return ConflictChoice.replace;
      },
    );
    expect(report.failures.values, contains(MigrationIssue.damaged));
    expect(await local.readAsString(), 'keep');
    expect(queue.tasks, isEmpty);
    expect((await restore(choice: ConflictChoice.replace)).copied, 1);
    expect(await local.readAsString(), 'fixture-audio');
  });

  testWidgets('large text in both palettes exposes labeled actions to accessibility', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final id in [true, false]) {
      await tester.pumpWidget(
        ProviderScope(
          key: ValueKey(id),
          overrides: [
            migrationSizeProvider.overrideWith((_, include) async => include ? (id ? 2097152 : null) : 512),
          ],
          child: MaterialApp(
            locale: Locale(id ? 'id' : 'en'),
            supportedLocales: const [Locale('en'), Locale('id')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            theme: id ? ThemeData.dark() : ThemeData.light(),
            home: const MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(2)),
              child: DataMigrationScreen(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final full = find.text(id ? 'Bawa file unduhan' : 'Include downloaded files');
      final small = find.text(id ? 'Metadata saja' : 'Metadata only');
      await tester.scrollUntilVisible(full, 300, scrollable: find.byType(Scrollable).first);
      await tester.pumpAndSettle();
      bool selection() => tester.widget<RadioGroup<bool>>(find.byType(RadioGroup<bool>)).groupValue!;
      expect(selection(), isTrue);
      expect(find.textContaining(id ? 'Perkiraan: 2.0 MB' : 'Size estimate unavailable.'), findsOneWidget);
      expect(find.textContaining(id ? 'Perkiraan: 512 B' : 'Estimated size: 512 B'), findsOneWidget);
      await tester.ensureVisible(small);
      await tester.pumpAndSettle();
      await tester.tap(small);
      await tester.pumpAndSettle();
      expect(selection(), isFalse);
      await tester.drag(find.byType(ListView), const Offset(0, -1200));
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel(id ? 'Ekspor ke folder' : 'Export to folder'), findsOneWidget);
      expect(find.bySemanticsLabel(id ? 'Impor paket migrasi' : 'Import migration package'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });
}
