import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:kikoeru_flutter/src/models/audio_track.dart';
import 'package:kikoeru_flutter/src/models/history_record.dart';
import 'package:kikoeru_flutter/src/models/listening_moment.dart';
import 'package:kikoeru_flutter/src/models/local_collection.dart';
import 'package:kikoeru_flutter/src/models/local_work_mark.dart';
import 'package:kikoeru_flutter/src/models/work.dart';
import 'package:kikoeru_flutter/src/services/history_database.dart';
import 'package:kikoeru_flutter/src/services/listening_moment_service.dart';
import 'package:kikoeru_flutter/src/services/local_collection_service.dart';
import 'package:kikoeru_flutter/src/services/local_work_mark_service.dart';
import 'package:kikoeru_flutter/src/services/portable_backup_service.dart';
import 'package:kikoeru_flutter/src/services/storage_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final service = PortableBackupService.instance;

  group('PortableBackupService.inspect', () {
    test('reports portable metadata counts', () {
      final raw = jsonEncode({
        'kind': PortableBackupService.kind,
        'schemaVersion': PortableBackupService.schemaVersion,
        'history': [
          {'work_id': 1},
          {'work_id': 2},
        ],
        'localCollections': [
          {'id': 'a'},
        ],
        'listeningMoments': [
          {'id': 'm1'},
          {'id': 'm2'},
          {'id': 'm3'},
        ],
      });

      final summary = PortableBackupService.instance.inspect(raw);
      expect(summary.historyCount, 2);
      expect(summary.collectionCount, 1);
      expect(summary.momentCount, 3);
    });

    test('rejects non-Hiraukan JSON', () {
      expect(
        () => PortableBackupService.instance.inspect(
          jsonEncode({'kind': 'other', 'schemaVersion': 1}),
        ),
        throwsFormatException,
      );
    });

    test('rejects unsupported schema versions', () {
      expect(
        () => PortableBackupService.instance.inspect(
          jsonEncode({
            'kind': PortableBackupService.kind,
            'schemaVersion': PortableBackupService.schemaVersion + 1,
          }),
        ),
        throwsFormatException,
      );
    });
  });

  group('portable backup persistence', () {
    final history = HistoryDatabase.instance;
    final collections = LocalCollectionService.instance;
    final moments = ListeningMomentService.instance;
    final marks = LocalWorkMarkService.instance;
    late Directory temp;
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    const work = Work(
      id: 42,
      title: '日本語',
      sourceUrl: 'https://sample:fixture-password@example.test/work/42?lang=ja',
      children: [
        AudioFile(
          title: 'Track',
          mediaDownloadUrl: 'download/42?token=fixture-download',
        ),
      ],
    );
    const track = AudioTrack(
      id: 'track-42',
      title: 'Track',
      url: 'https://example.test/42?sig=fixture-signature',
      playbackHeaders: {
        'Authorization': 'fixture-auth',
        'Cookie': 'fixture-cookie',
        'X-Provider-Auth': 'fixture-provider-auth',
        'Referer': 'https://example.test/work/42?token=fixture-referrer',
      },
    );
    final now = DateTime.utc(2026);

    String backup(Map<String, Object?> sections) => jsonEncode({
      'kind': PortableBackupService.kind,
      'schemaVersion': 1,
      ...sections,
    });

    HistoryRecord record(int position) => HistoryRecord(
      work: work,
      lastPlayedTime: now.add(Duration(milliseconds: position)),
      lastTrack: track,
      lastPositionMs: position,
    );

    LocalCollection collection(String id, String name) =>
        LocalCollection(id: id, name: name, createdAt: now, updatedAt: now);

    setUpAll(() async {
      temp = await Directory.systemTemp.createTemp('hiraukan_backup_test_');
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        pathChannel,
        (_) async => temp.path,
      );
      SharedPreferences.setMockInitialValues({});
      Hive.init(temp.path);
      await StorageService.init();
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      await databaseFactory.setDatabasesPath(temp.path);
    });

    setUp(() async {
      await history.clear();
      await collections.save([]);
      await moments.save([]);
      await marks.save([]);
    });

    tearDownAll(() async {
      await (await history.database).close();
      await Hive.close();
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        pathChannel,
        null,
      );
      await temp.delete(recursive: true);
    });

    test(
      'exports all categories without credentials and imports old v1 History safely',
      () async {
        await history.addOrUpdate(record(5000));
        await collections.save([
          collection('a', 'Koleksi').copyWith(works: [work]),
        ]);
        await moments.add(
          [],
          track: track,
          position: const Duration(seconds: 5),
        );
        await marks.setFavorite([], work, true);

        final exported = await service.exportJson();
        expect(exported, isNot(contains('fixture-')));
        expect(exported, contains('日本語'));
        expect(exported, contains('lang=ja'));
        expect(service.inspect(exported).markCount, 1);
        final exportedHistory =
            (jsonDecode(exported)['history'] as List).single;
        expect(
          HistoryRecord.fromMap(exportedHistory).lastTrack?.playbackHeaders,
          {'Referer': 'https://example.test/work/42'},
        );

        final oldBackup = backup({
          'history': [record(2000).toMap()],
        });
        final result = await service.applyRestore(
          await service.previewRestore(oldBackup),
        );
        expect(result[PortableBackupCategory.history]?.replaced, 1);
        final restored = (await history.getAllHistory()).single;
        expect(restored.lastPositionMs, 2000);
        expect(jsonEncode(restored.toMap()), isNot(contains('fixture-')));
        expect((await marks.load()).single.isFavorite, isTrue);
      },
    );

    test(
      'preview matches the writes: last valid duplicate wins, malformed rows are skipped',
      () async {
        await collections.save([
          collection('a', 'Local'),
          collection('b', 'Unrelated'),
        ]);
        final plan = await service.previewRestore(
          backup({
            'localCollections': [
              collection('a', 'First'),
              collection('a', 'Last'),
              collection('c', 'New'),
              {'id': 'invalid'},
            ],
          }),
        );
        final preview = plan.summary[PortableBackupCategory.localCollections]!;
        expect((preview.added, preview.replaced, preview.skipped), (1, 1, 2));
        expect((await collections.load()).first.name, 'Local');

        final applied = (await service.applyRestore(
          plan,
        ))[PortableBackupCategory.localCollections]!;
        expect((applied.added, applied.replaced, applied.skipped), (1, 1, 2));
        expect((await collections.load()).map((item) => item.name), [
          'Last',
          'Unrelated',
          'New',
        ]);
      },
    );

    test(
      'corrupt local categories are preserved while healthy categories restore',
      () async {
        final corrupt = jsonEncode([
          collection('a', 'Keep'),
          {'id': 3, 'works': 'broken'},
        ]);
        await StorageService.setString(
          LocalCollectionService.storageKey,
          corrupt,
        );
        await StorageService.setString(ListeningMomentService.storageKey, '{');
        final plan = await service.previewRestore(
          backup({
            'history': [record(5000).toMap()],
            'localCollections': [collection('b', 'Incoming')],
            'listeningMoments': [
              ListeningMoment(
                id: 'incoming-moment',
                trackIdentity: 'track-42',
                track: track,
                positionMs: 5000,
                createdAt: now,
              ),
            ],
            'localWorkMarks': [
              LocalWorkMark(
                key: marks.identityFor(work),
                work: work,
                isFavorite: true,
                updatedAt: now,
              ),
            ],
          }),
        );
        final summary = await service.applyRestore(plan);
        final skipped = summary[PortableBackupCategory.localCollections]!;
        expect(skipped.issue, PortableRestoreIssue.unreadableLocal);
        expect(skipped.skipped, 1);
        expect(
          summary[PortableBackupCategory.listeningMoments]?.issue,
          PortableRestoreIssue.unreadableLocal,
        );
        expect(summary[PortableBackupCategory.localWorkMarks]?.added, 1);
        expect((await marks.load()).single.isFavorite, isTrue);
        expect(
          StorageService.getString(LocalCollectionService.storageKey),
          corrupt,
        );
        expect(
          StorageService.getString(ListeningMomentService.storageKey),
          '{',
        );
        expect((await history.getAllHistory()).single.lastPositionMs, 5000);
      },
    );

    test(
      'changes after preview are preserved for history and local collections',
      () async {
        await history.addOrUpdate(record(5000));
        final plan = await service.previewRestore(
          backup({
            'history': [record(2000).toMap()],
            'localCollections': [collection('a', 'From backup')],
          }),
        );
        await history.addOrUpdate(record(6000));
        await collections.save([collection('a', 'New local')]);
        final result = await service.applyRestore(plan);
        expect(
          result[PortableBackupCategory.history]?.issue,
          PortableRestoreIssue.changedLocal,
        );
        expect(
          result[PortableBackupCategory.localCollections]?.issue,
          PortableRestoreIssue.changedLocal,
        );
        expect((await history.getAllHistory()).single.lastPositionMs, 6000);
        expect((await collections.load()).single.name, 'New local');
      },
    );
  });
}
