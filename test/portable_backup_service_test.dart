import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:kikoeru_flutter/src/models/audio_track.dart';
import 'package:kikoeru_flutter/src/models/history_record.dart';
import 'package:kikoeru_flutter/src/models/listening_moment.dart';
import 'package:kikoeru_flutter/src/models/local_collection.dart';
import 'package:kikoeru_flutter/src/models/local_work_mark.dart';
import 'package:kikoeru_flutter/src/models/work.dart';
import 'package:kikoeru_flutter/src/screens/portable_backup_screen.dart';
import 'package:kikoeru_flutter/src/services/history_database.dart';
import 'package:kikoeru_flutter/src/services/listening_moment_service.dart';
import 'package:kikoeru_flutter/src/services/local_collection_service.dart';
import 'package:kikoeru_flutter/src/services/local_work_mark_service.dart';
import 'package:kikoeru_flutter/src/services/portable_backup_service.dart';
import 'package:kikoeru_flutter/src/services/storage_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _BackupPicker extends FilePicker {
  _BackupPicker(this.content);
  final String content;

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = true,
    int compressionQuality = 30,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    final bytes = utf8.encode(content);
    return FilePickerResult([
      PlatformFile(name: 'backup.json', size: bytes.length, bytes: bytes),
    ]);
  }
}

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

    HistoryRecord record(int position, {AudioTrack? lastTrack = track}) =>
        HistoryRecord(
          work: work,
          lastPlayedTime: now.add(Duration(milliseconds: position)),
          lastTrack: lastTrack,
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
      'status-only v1 round trip, duplicates and corrupted status counts match writes',
      () async {
        final current = await marks.setStatus(
          [],
          work,
          LocalMarkStatus.listening,
        );
        final exported = await service.exportJson();
        final json = jsonDecode(exported);
        expect(json['schemaVersion'], 1);
        expect(json['localWorkMarks'].single['status'], 'listening');
        await marks.save([]);
        final plan = await service.previewRestore(exported);
        const category = PortableBackupCategory.localWorkMarks;
        expect(plan.summary[category]!.statuses!.added, 1);
        expect(
          (await service.applyRestore(plan))[category]!.statuses!.added,
          1,
        );
        expect((await marks.load()).single.status, LocalMarkStatus.listening);
        final row = current.single.toJson();
        final update = await service.previewRestore(
          backup({
            'localWorkMarks': [
              row,
              {...row, 'status': 'postponed', 'rating': 4, 'isFavorite': true},
              {
                ...row,
                'status': {'broken': true},
              },
            ],
          }),
        );
        for (final summary in [
          update.summary,
          await service.applyRestore(update),
        ]) {
          final counts = summary[category]!.statuses!;
          expect((counts.added, counts.replaced, counts.skipped), (0, 1, 2));
        }
        final old = {...row, 'rating': 5, 'isFavorite': true}..remove('status');
        await service.applyRestore(
          await service.previewRestore(
            backup({
              'localWorkMarks': [old],
            }),
          ),
        );
        expect((await marks.load()).single.status, LocalMarkStatus.postponed);
        for (final bad in ['future', 3, null]) {
          final broken = await service.previewRestore(
            backup({
              'localWorkMarks': [
                {...row, 'rating': 4, 'status': bad},
              ],
            }),
          );
          expect(
            (await service.applyRestore(broken))[category]!.statuses!.skipped,
            1,
          );
          final mark = (await marks.load()).single;
          expect(
            (mark.status, mark.rating, mark.isFavorite),
            (LocalMarkStatus.postponed, 4, true),
          );
        }
        await marks.save([]);
        await service.applyRestore(
          await service.previewRestore(
            backup({
              'localWorkMarks': [old],
            }),
          ),
        );
        expect((await marks.load()).single.rating, 5);
        expect((await marks.load()).single.status, isNull);
      },
    );

    test(
      'v1 aliases share one status and a changed local mark skips the confirmed write',
      () async {
        const category = PortableBackupCategory.localWorkMarks;
        final local = await marks.setStatus(
          [],
          work.copyWith(sourceId: 'RJ00012345'),
          LocalMarkStatus.marked,
        );
        final old = local.single.toJson();
        expect(old['key'], 'source:RJ00012345');
        final incoming = {
          'key': 'source:RJ12345',
          'work': work.copyWith(sourceId: 'RJ12345').toJson(),
          'status': 'replay',
        };
        final plan = await service.previewRestore(
          backup({
            'localWorkMarks': [incoming],
          }),
        );
        expect(plan.summary[category]!.statuses!.replaced, 1);
        await marks.setFavorite(local, local.single.work, true);
        final result = (await service.applyRestore(plan))[category]!;
        expect(result.issue, PortableRestoreIssue.changedLocal);
        expect((result.statuses!.replaced, result.statuses!.skipped), (0, 1));
        expect((await marks.load()).single.status, LocalMarkStatus.marked);
        final future = {...old, 'status': 'future-only'};
        await StorageService.setString(
          LocalWorkMarkService.storageKey,
          jsonEncode([future]),
        );
        final next = await service.previewRestore(
          backup({
            'localWorkMarks': [
              {...incoming, 'status': 'other'},
              {...incoming, 'status': false, 'isFavorite': true, 'rating': 3},
            ],
          }),
        );
        expect(next.summary.isBlocked, isFalse);
        expect(
          (await service.applyRestore(next))[category]!.statuses!.skipped,
          2,
        );
        final kept = (await marks.load()).single;
        expect((kept.isFavorite, kept.rating, kept.status), (true, 3, null));
      },
    );

    testWidgets(
      'Mark preview and applied counts match without writing on cancel',
      (tester) async {
        final row = (await marks.setStatus(
          [],
          work,
          LocalMarkStatus.listening,
        )).single.toJson();
        FilePicker.platform = _BackupPicker(
          backup({
            'localWorkMarks': [
              {...row, 'status': 'postponed'},
              {...row, 'status': 'unsupported'},
              {...row, 'key': 'id:43', 'work': work.copyWith(id: 43).toJson()},
            ],
          }),
        );
        tester.view.physicalSize = const Size(800, 1400);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          const ProviderScope(child: MaterialApp(home: PortableBackupScreen())),
        );
        for (final action in ['Cancel', 'Import']) {
          await tester.tap(find.text('Import'));
          // The page keeps its busy indicator running behind the dialog.
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          expect(
            find.textContaining(
              'Mark statuses: 1 to add, 1 to replace, 1 to skip.',
            ),
            findsOneWidget,
          );
          expect((await marks.load()).single.status, LocalMarkStatus.listening);
          await tester.tap(
            find.descendant(
              of: find.byType(AlertDialog),
              matching: find.text(action),
            ),
          );
          await tester.pumpAndSettle();
        }
        expect(
          find.textContaining('Mark statuses: 1 added, 1 replaced, 1 skipped.'),
          findsOneWidget,
        );
        expect(
          marks.find(await marks.load(), work)?.status,
          LocalMarkStatus.postponed,
        );
      },
    );

    testWidgets(
      'Android backup sends unchanged UTF-8 JSON through document save',
      (tester) async {
        const channel = MethodChannel(
          'com.meteor.kikoeruflutter/document_export',
        );
        late String expected;
        var calls = 0;
        var outcome = 'failed';
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls++;
          expect(call.method, 'save');
          expect(call.arguments['mimeType'], 'application/json');
          expect(
            call.arguments['fileName'],
            matches(r'^hiraukan-backup-\d{8}-\d{6}\.json$'),
          );
          final bytes = call.arguments['bytes'] as Uint8List;
          final payload = utf8.decode(bytes);
          // The service stamps a fresh UTC time on every export.
          final stamp = jsonDecode(payload)['createdAt'] as String;
          expect(DateTime.parse(stamp).isUtc, isTrue);
          final expectedStamp = jsonDecode(expected)['createdAt'] as String;
          expect(
            bytes,
            utf8.encode(expected.replaceFirst(expectedStamp, stamp)),
          );
          expect(payload, contains('Koleksi 日本語'));
          return outcome;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

        await tester.runAsync(() async {
          await collections.save([collection('a', 'Koleksi 日本語')]);
          expected = await service.exportJson();
        });
        await tester.pumpWidget(
          const ProviderScope(child: MaterialApp(home: PortableBackupScreen())),
        );
        final button = find.widgetWithText(
          FilledButton,
          'Choose location & export',
        );
        var attempts = 0;
        for (final value in ['failed', 'cancelled', 'saved']) {
          outcome = value;
          final pressed = tester.widget<FilledButton>(button).onPressed!;
          await tester.runAsync(() async {
            await Function.apply(pressed, []);
          });
          await tester.pumpAndSettle();
          expect(calls, ++attempts);
          expect(
            find.text('Could not export the backup.'),
            value == 'failed' ? findsOneWidget : findsNothing,
          );
          expect(
            find.textContaining('Backup saved to the selected location'),
            value == 'saved' ? findsOneWidget : findsNothing,
          );
          expect(find.text('Preparing backup…'), findsNothing);
        }
      },
      variant: const TargetPlatformVariant({TargetPlatform.android}),
    );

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
        await StorageService.setUser('test-account', {
          'password': 'fixture-account-password',
        });
        await StorageService.setString('test-session', 'fixture-session-token');

        final exported = await service.exportJson();
        expect(exported, isNot(contains('fixture-')));
        final data = jsonDecode(exported) as Map<String, dynamic>;
        expect(data['containsCredentials'], isFalse);
        final exportedHistory = (data['history'] as List).single;
        final historyRecord = HistoryRecord.fromMap(exportedHistory);
        final collectionRecord = LocalCollection.fromJson(
          (data['localCollections'] as List).single,
        );
        final momentRecord = ListeningMoment.fromJson(
          (data['listeningMoments'] as List).single,
        );
        final markRecord = LocalWorkMark.fromJson(
          (data['localWorkMarks'] as List).single,
        );

        for (final savedWork in [
          historyRecord.work,
          collectionRecord.works.single,
          markRecord.work,
        ]) {
          expect(savedWork.title, '日本語');
          expect(savedWork.sourceUrl, 'https://example.test/work/42?lang=ja');
          expect(savedWork.children?.single.mediaDownloadUrl, 'download/42');
        }
        for (final savedTrack in [
          historyRecord.lastTrack!,
          momentRecord.track,
        ]) {
          expect(savedTrack.url, 'https://example.test/42');
          expect(savedTrack.playbackHeaders, {
            'Referer': 'https://example.test/work/42',
          });
        }
        expect(historyRecord.lastPositionMs, 5000);
        expect(momentRecord.positionMs, 5000);
        expect(markRecord.isFavorite, isTrue);
        expect(
          data.keys,
          unorderedEquals([
            'kind',
            'schemaVersion',
            'createdAt',
            'containsCredentials',
            'history',
            'localCollections',
            'listeningMoments',
            'localWorkMarks',
          ]),
        );

        await history.clear();
        await collections.save([]);
        await moments.save([]);
        await marks.save([]);
        final roundTrip = await service.applyRestore(
          await service.previewRestore(exported),
        );
        for (final category in PortableBackupCategory.values) {
          expect(roundTrip[category]?.added, 1);
        }
        expect((await history.getAllHistory()).single.lastPositionMs, 5000);
        expect((await collections.load()).single.works.single.title, '日本語');
        expect((await moments.load()).single.positionMs, 5000);
        expect((await marks.load()).single.isFavorite, isTrue);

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

    test('unreadable destinations block every restore write', () async {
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
      expect(plan.hasChanges, isFalse);
      expect(plan.summary.isBlocked, isTrue);
      final summary = await service.applyRestore(plan);
      final skipped = summary[PortableBackupCategory.localCollections]!;
      expect(skipped.issue, PortableRestoreIssue.unreadableLocal);
      expect(skipped.skipped, 1);
      expect(
        summary[PortableBackupCategory.listeningMoments]?.issue,
        PortableRestoreIssue.unreadableLocal,
      );
      expect(
        summary[PortableBackupCategory.localWorkMarks]?.issue,
        PortableRestoreIssue.restoreBlocked,
      );
      expect(await marks.load(), isEmpty);
      expect(
        StorageService.getString(LocalCollectionService.storageKey),
        corrupt,
      );
      expect(StorageService.getString(ListeningMomentService.storageKey), '{');
      expect(await history.getAllHistory(), isEmpty);
    });

    test(
      'a destination that becomes unreadable after preview blocks all writes',
      () async {
        await history.addOrUpdate(record(5000));
        final plan = await service.previewRestore(
          backup({
            'history': [record(2000).toMap()],
            'localCollections': [collection('a', 'Incoming')],
          }),
        );
        expect(plan.hasChanges, isTrue);
        await StorageService.setString(LocalCollectionService.storageKey, '{');
        final summary = await service.applyRestore(plan);
        expect(summary.isBlocked, isTrue);
        expect(
          summary[PortableBackupCategory.history]?.issue,
          PortableRestoreIssue.restoreBlocked,
        );
        expect((await history.getAllHistory()).single.lastPositionMs, 5000);
        expect(
          StorageService.getString(LocalCollectionService.storageKey),
          '{',
        );
      },
    );

    test(
      'preview distinguishes rewinds and track switches from advancing progress',
      () async {
        await history.addOrUpdate(record(5000));
        for (final (incoming, expectedWarnings) in [
          (record(1000), (1, 0)),
          (record(6000), (0, 0)),
          (record(0, lastTrack: null), (1, 0)),
          (
            record(1000, lastTrack: track.copyWith(id: 'another-track')),
            (0, 1),
          ),
        ]) {
          final plan = await service.previewRestore(
            backup({
              'history': [incoming.toMap()],
            }),
          );
          final counts = plan.summary[PortableBackupCategory.history]!;
          expect(counts.replaced, 1);
          expect((counts.rewound, counts.changedTrack), expectedWarnings);
        }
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
