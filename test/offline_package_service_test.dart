import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart' show Archive, ArchiveFile, ZipEncoder;
import 'package:crypto/crypto.dart' show sha256;
import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:kikoeru_flutter/l10n/app_localizations.dart';
import 'package:kikoeru_flutter/src/models/download_task.dart';
import 'package:kikoeru_flutter/src/models/work.dart';
import 'package:kikoeru_flutter/src/providers/audio_provider.dart';
import 'package:kikoeru_flutter/src/providers/auth_provider.dart';
import 'package:kikoeru_flutter/src/providers/local_library_provider.dart';
import 'package:kikoeru_flutter/src/screens/download_path_settings_screen.dart';
import 'package:kikoeru_flutter/src/screens/downloads_screen.dart';
import 'package:kikoeru_flutter/src/screens/user_scripts_screen.dart';
import 'package:kikoeru_flutter/src/screens/work_detail_screen.dart';
import 'package:kikoeru_flutter/src/services/cache_service.dart';
import 'package:kikoeru_flutter/src/services/download_path_service.dart';
import 'package:kikoeru_flutter/src/services/download_service.dart';
import 'package:kikoeru_flutter/src/services/browser_transfer.dart';
import 'package:kikoeru_flutter/src/services/script_source.dart';
import 'package:kikoeru_flutter/src/services/user_scripts.dart';
import 'package:kikoeru_flutter/src/services/kikoeru_api_service.dart' show KikoeruApiService;
import 'package:kikoeru_flutter/src/services/log_service.dart';
import 'package:kikoeru_flutter/src/services/kikoflu_notification_service.dart';
import 'package:kikoeru_flutter/src/services/offline_local_file_scanner.dart';
import 'package:kikoeru_flutter/src/services/offline_package_service.dart';
import 'package:kikoeru_flutter/src/services/storage_service.dart';
import 'package:kikoeru_flutter/src/services/vpn_route.dart';
import 'package:kikoeru_flutter/src/services/vpn_controller.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_models.dart';
import 'package:kikoeru_flutter/src/widgets/archive_action.dart';
import 'package:kikoeru_flutter/src/widgets/file_selection_dialog.dart';
import 'package:kikoeru_flutter/src/widgets/unified_resource_files.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _host = 'https://server.test';
const _cdn = 'https://cdn.test/public/a.mp3?quality=high';
const _legacy = '$_cdn&token=legacy-fixture';
const _work = Work(id: 42, title: 'Example');
const _pending = DownloadStatus.pending;
const _running = DownloadStatus.downloading;
const _done = DownloadStatus.completed;
const _paused = DownloadStatus.paused;
const _failed = DownloadStatus.failed;
const _script = '''// ==UserScript==
// @name Example
// @namespace fixture
// @description Local metadata
// @version 1
// @match https://files.test/*
// @grant GM_info
// @downloadURL https://other.test/code.user.js
// @updateURL https://other.test/code.meta.js
// ==/UserScript==
void 0;
''';

class _ScriptPicker extends FilePicker {
  @override
  Future<FilePickerResult?> pickFiles({
    FileType type = FileType.any, List<String>? allowedExtensions, String? dialogTitle,
    String? initialDirectory, Function(FilePickerStatus)? onFileLoading,
    bool? allowCompression, bool? allowMultiple, bool? withData,
    int? compressionQuality, bool? withReadStream, bool? lockParentWindow,
    bool? readSequential,
  }) async {
    expect(withReadStream, isTrue);
    final data = utf8.encode(_script);
    return FilePickerResult([PlatformFile(name: 'fixture.user.js', size: data.length, readStream: Stream.value(data))]);
  }
}
final _mp3 = [0xff, 0xfb, 0x90, 0x64, ...List.filled(413, 0)];
final _rar = zlib.decode(base64Decode(
  'eJwLSixSlGJnOD+hmIGBlwECXimVMDSoMuSwMYAxM7s/azBIXMSAlWFJIwNDol55YlmQp5tbClA23DHMNS23REEAqIARCB3kGRga7BgYmBgEGFISSxId2BhGwSgYBaNgFIwCssAR22oGB3YGACwfE1s=',
));

AudioFile _file(String hash) => AudioFile(
  type: 'file',
  title: '$hash.mp3',
  hash: hash,
  mediaDownloadUrl: '$_host/api/media/stream/$hash',
);

DownloadTask _task(String hash, DownloadStatus status, {String? url}) => DownloadTask(
  id: '42:hash:$hash',
  workId: 42,
  workTitle: _work.title,
  fileName: '$hash.mp3',
  hash: hash,
  downloadUrl: url ?? _file(hash).mediaDownloadUrl!,
  createdAt: DateTime(2026),
  status: status,
  error: status == _failed ? 'Previous failure' : null,
);

// Hold responses at the actual Dio boundary so the scheduler must respect its
// concurrency limit. Recording the requests also catches duplicate transfers.
class _Network implements HttpClientAdapter {
  ResponseBody Function(RequestOptions)? serve;
  final requests = <RequestOptions>[];
  final started = Completer<void>();
  int? declared;
  final release = Completer<void>();
  int? firstStatus;
  String? contentType;
  List<int>? bytes;
  bool offline = false;
  bool echoUrlOnFailure = false;
  String? redirect;
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? body,
    Future<void>? cancelFuture,
  ) async {
    if (!options.uri.path.contains('/cover/')) {
      requests.add(options);
      if (!started.isCompleted) started.complete();
      if (serve != null) return serve!(options);
      if (requests.length == 1 && redirect != null) {
        return ResponseBody.fromString(
          '',
          302,
          headers: {
            'location': [redirect!],
          },
        );
      }
      if (echoUrlOnFailure) {
        throw DioException(requestOptions: options, message: 'Request failed: ${options.uri}');
      }
      if (offline) {
        throw DioException(requestOptions: options, type: DioExceptionType.connectionError);
      }
      if (requests.length == 1 && firstStatus != null) {
        return ResponseBody.fromString('Rejected', firstStatus!);
      }
      await release.future;
    }
    final data = bytes ?? utf8.encode('audio');
    return ResponseBody.fromBytes(
      data,
      200,
      headers: {
        'content-length': ['${declared ?? data.length}'],
        if (contentType != null) 'content-type': [contentType!],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _Auth extends StateNotifier<AuthState> implements AuthNotifier {
  _Auth(String host) : super(AuthState(host: host));
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Api extends Fake implements KikoeruApiService {
  _Api(this.files);
  final List<AudioFile> files;
  final userInfo = Completer<Map<String, dynamic>>();
  @override
  void init(String token, String host) {}
  @override
  Future<Map<String, dynamic>> getUserInfo() => userInfo.future;
  @override
  Future<Map<String, dynamic>> getWork(int workId, {bool forceRefresh = false}) async =>
      _work.toJson();
  @override
  Future<List<dynamic>> getWorkTracks(int workId, {bool forceRefresh = false}) async => [
    for (final file in files) file.toJson(),
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Directory downloads;
  late DownloadService service;
  late _Network network;
  const paths = MethodChannel('plugins.flutter.io/path_provider');

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('offline-queue-');
    Hive.init(root.path);
    SharedPreferences.setMockInitialValues({});
    await StorageService.init();
  });
  setUp(() async {
    await (await StorageService.getPrefs()).clear();
    downloads = await root.createTemp('downloads-');
    await StorageService.setString('custom_download_path', downloads.path);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      paths,
      (_) async => root.path,
    );
    network = _Network();
    service = DownloadService.resetForTesting(network);
  });
  tearDown(() async {
    if (!network.release.isCompleted) network.release.complete();
    await service.dispose();
  });
  tearDownAll(() async {
    await Hive.close();
    await root.delete(recursive: true);
  });

  Future<void> restore(List<DownloadTask> tasks, {bool ready = true}) async {
    await StorageService.setString('download_tasks', jsonEncode(tasks));
    if (ready) service.updateSession(host: _host);
    await service.initialize();
  }

  group('download location', () {
    const hash = 'ero_voice:BJ123456:0';
    const relative = '-42/EroVoice/a.mp3';
    final task = _task(hash, _done, url: _cdn).copyWith(
      id: '-42:hash:$hash', workId: -42, fileName: 'EroVoice/a.mp3', totalBytes: _mp3.length,
    );

    Future<File> put(Directory dir, String path, List<int> bytes) async {
      final file = await File('${dir.path}/$path').create(recursive: true);
      return file.writeAsBytes(bytes);
    }

    Future<void> restart() async {
      await service.dispose();
      service = DownloadService.resetForTesting(network);
      await service.initialize();
    }

    test('ENOSPC on the second work keeps both originals playable and the queue intact', () async {
      final other = task.copyWith(id: '-43:hash:$hash', workId: -43);
      final a = await put(downloads, relative, _mp3);
      final b = await put(downloads, '-43/EroVoice/a.mp3', _mp3);
      final target = await root.createTemp();
      await restore([task, other], ready: false);
      final saved = StorageService.getString('download_tasks');
      var copies = 0;
      final result = await DownloadPathService.moveWithCopy(target.path, (file, path) async {
        if (++copies == 2) {
          throw const FileSystemException('copy', '', OSError('No space left on device', 28));
        }
        return file.copy(path);
      });
      expect(copies, 2);
      expect(result, MigrationResult.failed);
      expect(DownloadPathService.getCustomPath(), downloads.path);
      expect(StorageService.getString('download_tasks'), saved);
      expect(await target.list().toList(), isEmpty);
      await restart();
      expect(await service.getDownloadedFilePath(-42, hash), a.path);
      expect(await service.getDownloadedFilePath(-43, hash), b.path);
      expect(await a.readAsBytes(), _mp3);
      expect(await b.readAsBytes(), _mp3);
    });

    test('an owned negative folder keeps its metadata, source and playable audio after restart', () async {
      final source = await put(downloads, relative, _mp3);
      final meta = utf8.encode('{"id":-42,"title":"Offline fixture"}');
      await put(downloads, '-42/work_metadata.json', meta);
      final keep = await put(downloads, 'personal/note', [1]);
      await put(downloads, 'subtitle_library/sub.vtt', [2]);
      await restore([task], ready: false);
      final saved = StorageService.getString('download_tasks');
      final target = await root.createTemp();
      expect(await DownloadPathService.setCustomPath(target.path), MigrationResult.moved);
      expect(StorageService.getString('download_tasks'), saved);
      expect(await source.exists(), isFalse);
      expect(await keep.readAsBytes(), [1]);
      expect(await File('${target.path}/subtitle_library/sub.vtt').readAsBytes(), [2]);
      expect(await File('${target.path}/-42/work_metadata.json').readAsBytes(), meta);
      await restart();
      expect(service.tasks.single.workMetadata?['title'], 'Offline fixture');
      expect(service.tasks.single.id, task.id);
      expect(await service.getDownloadedFilePath(-42, hash), '${target.path}/$relative');
      expect((await libraryDownloads(service, service.tasks)).single.offline, isTrue);
      expect(network.requests, isEmpty);
    });

    test('unregistered negative IDs and unclaimed siblings never enter staging', () async {
      final unknown = await put(downloads, '-77/EroVoice/a.mp3', _mp3);
      final sibling = await put(downloads, '-42/EroVoice/private.mp3', _mp3);
      await put(downloads, relative, _mp3);
      await restore([task], ready: false);
      final target = await root.createTemp();
      expect(await DownloadPathService.setCustomPath(target.path), MigrationResult.unowned);
      expect(await unknown.exists(), isTrue);
      await unknown.parent.parent.delete(recursive: true);
      expect(await DownloadPathService.setCustomPath(target.path), MigrationResult.unowned);
      expect(await sibling.exists(), isTrue);
      expect(await target.list().toList(), isEmpty);
      expect(DownloadPathService.getCustomPath(), downloads.path);
    });

    test('different bytes of equal length and nested roots block publication', () async {
      final old = await put(downloads, relative, _mp3);
      final target = await root.createTemp();
      final other = await put(target, relative, List.filled(_mp3.length, 1));
      await restore([task], ready: false);
      expect(await DownloadPathService.setCustomPath(target.path), MigrationResult.conflict);
      expect(await DownloadPathService.setCustomPath(old.parent.path), MigrationResult.overlap);
      expect(await old.readAsBytes(), _mp3);
      expect(await other.readAsBytes(), List.filled(_mp3.length, 1));
      expect(DownloadPathService.getCustomPath(), downloads.path);
    });

    test('restart discards only the interrupted stage; retry reuses a verified published copy', () async {
      final old = await put(downloads, relative, _mp3);
      final target = await root.createTemp();
      final published = await put(target, relative, _mp3);
      final stage = await target.createTemp('.hiraukan-move-');
      final partial = await put(stage, 'partial', [1]);
      final unrelated = await put(target, '.hiraukan-move-other/keep', [2]);
      await StorageService.setString('download_location_move', jsonEncode({
        'stage': stage.uri.pathSegments.where((s) => s.isNotEmpty).last,
        'source': await downloads.resolveSymbolicLinks(),
        'target': await target.resolveSymbolicLinks(),
        'path': target.path, 'verified': {},
      }));
      await restore([task], ready: false);
      expect(await partial.exists(), isFalse);
      expect(await unrelated.exists(), isTrue);
      expect(await old.exists(), isTrue);
      expect(await published.readAsBytes(), _mp3);
      expect(await DownloadPathService.setCustomPath(target.path), MigrationResult.moved);
      expect(await service.getDownloadedFilePath(-42, hash), published.path);
      expect(StorageService.getString('download_location_move'), isNull);
    });

    test('restart after switching checks both copies before source cleanup', () async {
      final old = await put(downloads, relative, _mp3);
      final target = await root.createTemp();
      final published = await put(target, relative, _mp3);
      final digest = sha256.convert(utf8.encode(jsonEncode([
        ['EroVoice', ''],
        ['EroVoice/a.mp3', sha256.convert(_mp3).toString()],
      ]))).toString();
      final journal = jsonEncode({
        'stage': '.hiraukan-move-abc123', 'source': await downloads.resolveSymbolicLinks(),
        'target': await target.resolveSymbolicLinks(), 'path': target.path, 'verified': {'-42': digest},
      });
      await StorageService.setString('custom_download_path', target.path);
      await StorageService.setString('download_location_move', journal);
      await old.writeAsBytes([7]);
      await restore([task], ready: false);
      expect(await old.readAsBytes(), [7]);
      expect(await published.readAsBytes(), _mp3);
      await old.writeAsBytes(_mp3);
      await StorageService.setString('download_location_move', journal);
      await restart();
      expect(await old.exists(), isFalse);
      expect(await service.getDownloadedFilePath(-42, hash), published.path);
      expect(StorageService.getString('download_location_move'), isNull);
    });

    test('unmounted startup preserves pending and completed rows until reconnect', () async {
      final file = await put(downloads, relative, _mp3);
      final detached = await downloads.rename('${downloads.path}-detached');
      final rows = [task, _task('waiting', _pending)];
      await restore(rows, ready: false);
      expect(StorageService.getString('download_tasks'), jsonEncode(rows));
      expect(DownloadPathService.getCustomPath(), downloads.path);
      expect(await service.getDownloadedFilePath(-42, hash), isNull);
      expect((await libraryDownloads(service, service.tasks)).single.offline, isFalse);
      await expectLater(service.reloadMetadataFromDisk(), throwsA(isA<FileSystemException>()));
      expect(await service.addTask(workId: 42, workTitle: 'Test', fileName: 'x.mp3',
          downloadUrl: '$_host/x.mp3', hash: 'x'), EnqueueResult.unavailable);
      expect(await downloads.exists(), isFalse);
      expect(network.requests, isEmpty);
      await detached.rename(downloads.path);
      await service.reloadMetadataFromDisk();
      expect(await service.getDownloadedFilePath(-42, hash), file.path);
      expect(service.tasks.map((t) => t.id), rows.map((t) => t.id));
      expect((await libraryDownloads(service, service.tasks)).single.offline, isTrue);
    });

    test('permanently missing root requires explicit reset, preserving inaccessible rows', () async {
      await downloads.delete();
      await restore([task], ready: false);
      expect(await DownloadPathService.migrateToDefaultPath(), MigrationResult.unavailable);
      expect(DownloadPathService.getCustomPath(), downloads.path);
      expect(await DownloadPathService.migrateToDefaultPath(withoutMove: true), MigrationResult.switched);
      await restart();
      expect(DownloadPathService.hasCustomPath(), isFalse);
      expect(service.tasks.single.id, task.id);
      expect(await service.getDownloadedFilePath(-42, hash), isNull);
      expect((await libraryDownloads(service, service.tasks)).single.offline, isFalse);
      expect(await downloads.exists(), isFalse);
    });

    for (final id in [true, false]) {
      testWidgets('unavailable folder offers honest recovery (${id ? "id" : "en"})', (tester) async {
        await tester.runAsync(() async {
          await downloads.delete();
          await restore([task], ready: false);
        });
        await tester.pumpWidget(ProviderScope(child: MaterialApp(
          locale: Locale(id ? 'id' : 'en'),
          localizationsDelegates: S.localizationsDelegates,
          supportedLocales: S.supportedLocales,
          home: const DownloadPathSettingsScreen(),
        )));
        await tester.pumpAndSettle();
        expect(find.text(id
            ? 'Lokasi unduhan tidak tersedia. Sambungkan kembali penyimpanan atau pilih lokasi lain.'
            : 'Download location unavailable. Reconnect storage or choose another location.'), findsOneWidget);
        expect(find.text(id ? 'Coba lagi' : 'Retry'), findsOneWidget);
        expect(find.text(id ? 'Pilih lokasi lain' : 'Choose another location'), findsOneWidget);
        expect(find.text(id ? 'Pulihkan lokasi bawaan' : 'Restore default location'), findsOneWidget);
      });
    }
  });

  test('Confirmed browser file follows public redirects, forgets the link and restores offline', () async {
    await StorageService.setString('server_cookie', 'private-fixture');
    service.updateSession(host: _host, token: 'private-fixture');
    await restore([], ready: false);
    network.bytes = _mp3;
    network.redirect = 'https://cdn.test/other?signature=private-redirect';
    final done = service.tasksStream.firstWhere((ts) => ts.firstOrNull?.status == _done);
    expect(await service.addBrowserDownload(
      workId: 1697569, workTitle: 'Example', name: 'Album.mp3',
      url: 'https://files.test/dl?signature=private-link', size: _mp3.length,
    ), EnqueueResult.added);
    await network.started.future;
    final serialized = (await StorageService.getPrefs()).getString('download_tasks')!;
    expect(serialized, isNot(contains('private-link')));
    expect(jsonEncode(service.tasks), isNot(contains('files.test')));
    network.release.complete();
    final task = (await done.timeout(const Duration(seconds: 5))).single;
    expect(task.workId, 1697569);
    expect(task.downloadUrl, isEmpty);
    expect(network.requests, hasLength(2));
    for (final request in network.requests) {
      expect(request.headers.keys.map((k) => k.toLowerCase()),
          isNot(anyElement(isIn(['authorization', 'cookie', 'referer']))));
    }
    await service.dispose();
    service = DownloadService.resetForTesting(network);
    await service.initialize();
    expect(await service.getDownloadedFilePath(1697569, task.hash), endsWith('Album.mp3'));
    expect(service.tasks, hasLength(1));
  });

  test('Browser links cannot target local/account services or replay an expired session', () async {
    await restore([]);
    for (final url in ['http://files.test/a', 'https://127.0.0.1/a', '$_host/a',
        'https://files.test/a?cookie=fixture', 'https://asmr.one/a']) {
      expect(await service.addBrowserDownload(
        workId: 42, workTitle: 'Work', name: 'file.zip', url: url,
      ), EnqueueResult.unavailable);
    }
    expect(service.tasks, isEmpty);
    await service.dispose();
    service = DownloadService.resetForTesting(network);
    await restore([_task('ero_voice:browser:a', _pending, url: '$_cdn&sig=secret')]);
    expect(service.tasks.single.needsBrowser, isTrue);
    await service.resumeTask(service.tasks.single.id);
    expect(service.tasks.single.status, _failed);
    expect(network.requests, isEmpty);
  });

  test('Browser redirect to private host or a cookie wall never publishes a local file', () async {
    await restore([]);
    network.redirect = 'https://localhost/file';
    network.bytes = _mp3;
    network.release.complete();
    final failed = service.tasksStream.firstWhere((ts) => ts.firstOrNull?.status == _failed);
    await service.addBrowserDownload(workId: 42, workTitle: 'A', name: 'a.mp3', url: _cdn);
    final task = (await failed.timeout(const Duration(seconds: 5))).single;
    expect(network.requests, hasLength(1));
    expect(await service.getDownloadedFilePath(42, task.hash), isNull);
    network.contentType = 'text/html';
    final rejected = service.tasksStream.firstWhere((ts) => ts.firstOrNull?.status == _failed);
    await service.resumeTask(task.id);
    await rejected.timeout(const Duration(seconds: 5));
    expect(network.requests, hasLength(2));
    expect(await service.getDownloadedFilePath(42, task.hash), isNull);
  });

  test('Pixeldrain Range resumes only the same representation after reopening a work link', () async {
    await restore([]);
    const link = 'https://pixeldrain.com/api/file/demo?download&sig=temporary';
    final data = _rar;
    network.serve = (request) {
      final partial = network.requests.length == 1;
      return ResponseBody.fromBytes(partial ? data.take(16).toList() : data.sublist(16),
          partial ? 200 : 206, headers: {
        'etag': ['"private-tag"'],
        'content-length': ['${partial ? data.length : data.length - 16}'],
        if (!partial) 'content-range': ['bytes 16-${data.length - 1}/${data.length}'],
      });
    };
    Future<void> start() => service.addBrowserDownload(
      workId: 1746673, workTitle: 'Test', name: 'Album.rar', url: link, size: data.length,
    );
    final failed = service.tasksStream.firstWhere((t) => t.single.status == _failed);
    await start();
    await failed.timeout(const Duration(seconds: 5));
    await service.dispose();
    // Simulate upgrading with the old throttled counter and error text.
    final legacy = service.tasks.single.copyWith(downloadedBytes: 4, error: 'HttpException');
    await StorageService.setString('download_tasks', jsonEncode([legacy]));
    service = DownloadService.resetForTesting(network)..updateSession(host: _host);
    await service.initialize();
    expect(service.tasks.single.needsBrowser, isTrue);
    expect(service.tasks.single.downloadedBytes, 16);
    expect(jsonEncode(service.tasks), isNot(contains('private-tag')));
    final done = service.tasksStream.firstWhere((t) => t.single.status == _done);
    await start();
    final task = (await done.timeout(const Duration(seconds: 5))).single;
    expect(network.requests.last.headers['Range'], 'bytes=16-');
    expect(task.workId, 1746673);
    expect(await File((await service.getDownloadedFilePath(task.workId, task.hash))!).readAsBytes(), data);
  });

  test('Mid-body HttpException resumes once from the actual write with strict 206 validation', () async {
    await restore([]);
    final cut = _mp3.length * 785 ~/ 1000;
    Stream<Uint8List> broken() async* {
      yield Uint8List.fromList(_mp3.sublist(0, cut));
      throw const HttpException('premature close with untrusted message');
    }
    network.serve = (request) => network.requests.length == 1
        ? ResponseBody(broken(), 200, headers: {'etag': ['"same"'], 'content-length': ['${_mp3.length}']})
        : ResponseBody.fromBytes(_mp3.sublist(cut), 206, headers: {
            'etag': ['"same"'],
            'content-length': ['${_mp3.length - cut}'],
            'content-range': ['bytes $cut-${_mp3.length - 1}/${_mp3.length}'],
          });
    final end = service.tasksStream.firstWhere((ts) => [_failed, _done].contains(ts.single.status));
    await service.addBrowserDownload(workId: 42, workTitle: 'A', name: 'a.mp3', url: _cdn);
    final task = (await end.timeout(const Duration(seconds: 5))).single;
    expect(task.status, _done, reason: task.error);
    expect(network.requests, hasLength(2));
    expect(network.requests.last.headers['Range'], 'bytes=$cut-');
    expect(await File((await service.getDownloadedFilePath(42, task.hash))!).readAsBytes(), _mp3);
    expect(jsonEncode(task), isNot(contains('untrusted')));
  });

  test('Only an approved challenged origin receives a session, never a redirect or subsequent task', () async {
    await restore([]);
    const tab = MethodChannel('test/download-session');
    final calls = <MethodCall>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(tab, (call) async {
      calls.add(call);
      return 'download_session=fixture';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(tab, null));
    network.serve = (_) => switch (network.requests.length) {
      1 || 4 => ResponseBody.fromString('', 403),
      2 => ResponseBody.fromString('', 302, headers: {'location': ['https://other.test/next']}),
      _ => ResponseBody.fromBytes(_mp3, 200, headers: {'content-length': ['${_mp3.length}']}),
    };
    final done = service.tasksStream.firstWhere((ts) => ts.single.status == _done);
    await service.addBrowserDownload(workId: 42, workTitle: 'A', name: 'a.mp3', url: _cdn, approvedTab: tab);
    await done.timeout(const Duration(seconds: 5));
    expect(calls.single.method, 'downloadSession');
    expect(calls.single.arguments, _cdn);
    expect(network.requests.map((r) => r.headers['Cookie']), [null, 'download_session=fixture', null]);
    expect(network.requests.last.uri.host, 'other.test');
    expect(jsonEncode(service.tasks), isNot(contains('fixture')));
    final failed = service.tasksStream.firstWhere((ts) => ts.any((t) => t.status == _failed));
    await service.addBrowserDownload(workId: 43, workTitle: 'B', name: 'a.mp3', url: _cdn);
    await failed.timeout(const Duration(seconds: 5));
    expect(calls, hasLength(1));
    expect(network.requests.last.headers['Cookie'], isNull);
  });

  testWidgets('Legacy browser errors do not expose internals or blame cookies', (tester) async {
    final task = _task('ero_voice:browser:a', _failed).copyWith(error: 'HttpException');
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (ctx) => Text(browserFailure(ctx, task)))));
    expect(find.textContaining('HttpException'), findsNothing);
    expect(find.textContaining('cookie'), findsNothing);
    expect(find.textContaining('Resume'), findsOneWidget);
  });

  test('Expired browser link can be reopened without replaying secrets or needing an account', () async {
    await restore([], ready: false);
    network.firstStatus = 403;
    const page = 'https://ouo.press/demo';
    final failed = service.tasksStream.firstWhere((ts) => ts.single.status == _failed);
    await service.addBrowserDownload(workId: 42, workTitle: 'A', name: 'a.mp3',
        url: '$_cdn&sig=private', page: page);
    final task = (await failed.timeout(const Duration(seconds: 5))).single;
    expect(task.needsBrowser, isTrue);
    expect(task.error, 'expired');
    expect(service.browserPage(task), page);
    expect(jsonEncode(task), isNot(contains('private')));
    expect(jsonEncode(task), isNot(contains(page)));
    await service.resumeTasks([task.id]);
    expect(network.requests, hasLength(1));
    network.release.complete();
    network.bytes = _mp3;
    final done = service.tasksStream.firstWhere((ts) => ts.single.status == _done);
    await service.addBrowserDownload(workId: 42, workTitle: 'A', name: 'a.mp3',
        url: '$_cdn&sig=new', page: page);
    await done.timeout(const Duration(seconds: 5));
    expect(service.browserPage(task), isNull);
    expect(network.requests.last.uri.queryParameters['sig'], 'new');
  });

  test('Download notification tap opens the queue, actions affect only the named active transfer', () async {
    await restore([]);
    await service.addBrowserDownload(workId: 42, workTitle: 'A', name: 'song.mp3', url: _cdn);
    await network.started.future;
    final task = service.tasks.single;
    final notifications = KikoFluNotificationService.instance;
    var opens = 0;
    notifications.openDownloads = () => opens++;
    addTearDown(() => notifications.openDownloads = null);
    Future<void> tap(String key, [String? action]) => notifications.handleDownloadResponse(
      NotificationResponse(payload: key, actionId: action, notificationResponseType: action == null
          ? NotificationResponseType.selectedNotification : NotificationResponseType.selectedNotificationAction),
    );
    await tap('unknown');
    await tap(task.id);
    expect(opens, 1);
    expect(service.tasks.single.status, _running);
    await tap(task.id, 'pause');
    expect(service.tasks.single.status, _paused);
    await tap(task.id, 'cancel');
    expect(service.tasks.single.status, _paused);
    network.release.complete();
  });

  test('A correct Range with a changed ETag preserves the partial and requires a decision', () async {
    await restore([]);
    network.serve = (_) {
      final first = network.requests.length == 1;
      return ResponseBody.fromBytes(first ? _mp3.sublist(0, 16) : _mp3.sublist(16), first ? 200 : 206, headers: {
        'etag': [first ? '"one"' : '"two"'],
        'content-length': ['${first ? _mp3.length : _mp3.length - 16}'],
        if (!first) 'content-range': ['bytes 16-${_mp3.length - 1}/${_mp3.length}'],
      });
    };
    final first = service.tasksStream.firstWhere((t) => t.single.status == _failed);
    await service.addBrowserDownload(workId: 42, workTitle: 'A', name: 'song.mp3', url: _cdn);
    final task = (await first.timeout(const Duration(seconds: 5))).single;
    final next = service.tasksStream.firstWhere((t) => t.single.status == _failed);
    await service.resumeTask(task.id);
    expect((await next.timeout(const Duration(seconds: 5))).single.error, 'restart');
    final part = await downloads.list(recursive: true).firstWhere((f) => f.path.endsWith('.browser.downloading'));
    expect(await File(part.path).readAsBytes(), _mp3.sublist(0, 16));
    expect(await service.getDownloadedFilePath(task.workId, task.hash), isNull);
  });

  test('Ignored Range cannot append or silently restart', () async {
    await restore([]);
    network.serve = (_) => ResponseBody.fromBytes(
      network.requests.length == 1 ? _mp3.take(32).toList() : _mp3, 200,
      headers: {'etag': ['"file"'], 'content-length': ['${_mp3.length}']},
    );
    Future<List<DownloadTask>> failed() => service.tasksStream
        .firstWhere((ts) => ts.single.status == _failed).timeout(const Duration(seconds: 5));
    final first = failed();
    await service.addBrowserDownload(workId: 42, workTitle: 'A', name: 'song.mp3', url: _cdn);
    final task = (await first).single;
    final next = failed();
    await service.resumeTask(task.id);
    final stopped = (await next).single;
    expect(stopped.error, 'restart');
    expect(network.requests, hasLength(2));
    final done = service.tasksStream.firstWhere((ts) => ts.single.status == _done);
    await service.restartBrowserTask(stopped);
    await done.timeout(const Duration(seconds: 5));
    expect(network.requests.last.headers, isNot(contains('Range')));
  });

  test('Extracted tracks are staged as a set, deduplicated and survive offline restart', () async {
    await restore([]);
    final bytes = ZipEncoder().encode(Archive()..addFile(ArchiveFile('disc/track.mp3', _mp3.length, _mp3)))!;
    final picked = await File('${root.path}/disc.zip').writeAsBytes(bytes);
    await service.importEroVoice(workId: 42, workTitle: 'A', name: 'disc.zip', source: picked, size: bytes.length);
    final archive = service.tasks.single;
    var bad = true;
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(downloadTools, (call) async {
      final dir = call.arguments['temp'];
      await File('$dir/1.downloading').writeAsBytes(_mp3);
      await File('$dir/2.downloading').writeAsBytes(bad ? [1,2,3] : _mp3);
      return {'1.downloading':'track.mp3', '2.downloading':'copy.mp3'};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(downloadTools, null));
    await expectLater(service.extractAudio(archive, (_) {}),
        throwsA(isA<PlatformException>().having((e) => e.code, 'invalid audio', 'audio')));
    expect(service.tasks, [archive]);
    bad = false;
    expect(await service.extractAudio(archive, (_) {}), 1);
    expect(await service.extractAudio(archive, (_) {}), 0);
    expect(await picked.readAsBytes(), bytes);
    await service.deleteTask(archive.id);
    await service.dispose();
    service = DownloadService.resetForTesting(network);
    await service.initialize();
    expect(await service.getDownloadedFilePath(42, service.tasks.single.hash), endsWith('track.mp3'));
    expect(network.requests, isEmpty);
  });

  testWidgets('Completed browser RAR retries offline after update and offers removal only after success', (t) async {
    const id = 1490516;
    late DownloadTask archive;
    late File original;
    var attempts = 0;
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(downloadTools, (call) async {
      expect(call.method, 'extract');
      expect(call.arguments['source'], original.path);
      if (++attempts == 1) throw PlatformException(code: 'encoding');
      final dir = call.arguments['temp'];
      await File('$dir/1.downloading').writeAsBytes(_mp3);
      await File('$dir/2.downloading').writeAsString('Notes');
      return {'1.downloading': '作品/音声/01.mp3', '2.downloading': '作品/特典/info.txt'};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(downloadTools, null));
    Future<void> extract(String expected) async {
      service.queueExtraction(archive);
      final job = service.archiveProgress(archive)!;
      final end = Completer<String>();
      void check() {
        if (!{'queued', 'running'}.contains(job.value.state)) end.complete(job.value.state);
      }
      job.addListener(check);
      expect(await end.future.timeout(const Duration(seconds: 5)), expected);
      job.removeListener(check);
      expect(await original.readAsBytes(), _rar);
      expect(network.requests, hasLength(1));
    }

    await t.runAsync(() async {
      await restore([]);
      network.bytes = _rar;
      network.release.complete();
      final done = service.tasksStream.firstWhere((tasks) => tasks.firstOrNull?.canExtract == true);
      await service.addBrowserDownload(workId: id, workTitle: 'Album', name: '作品.rar',
          url: 'https://pixeldrain.com/api/file/demo', size: _rar.length);
      final task = (await done.timeout(const Duration(seconds: 5))).single;
      original = File((await service.getDownloadedFilePath(id, task.hash))!);
      await service.dispose();
      network.offline = true;
      service = DownloadService.resetForTesting(network);
      await service.initialize();
      archive = service.tasks.single;
      expect(archive.downloadUrl, isEmpty);
      await extract('encoding');
      expect(service.tasks, [archive]);
    });
    for (final locale in ['en', 'id']) {
      await t.pumpWidget(MaterialApp(locale: Locale(locale), supportedLocales: S.supportedLocales,
          localizationsDelegates: S.localizationsDelegates, home: Scaffold(body: ArchiveAction(service, archive))));
      await t.pumpAndSettle();
      expect(find.textContaining(locale == 'id' ? 'Nama file' : 'Cannot decode a file name'), findsOneWidget);
      expect(find.text(locale == 'id' ? 'Ekstrak audio' : 'Extract audio'), findsOneWidget);
      expect(find.text(locale == 'id' ? 'Hapus arsip asli' : 'Delete original archive'), findsNothing);
    }
    await t.runAsync(() => extract('done'));
    await t.pumpAndSettle();
    expect(find.text('Hapus arsip asli'), findsOneWidget);
    expect(service.tasks.map((task) => task.resourcePath), [null, '作品/音声/01.mp3', '作品/特典/info.txt']);
    expect(service.tasks.every((task) => task.workId == id && task.status == _done), isTrue);
  });

  test('Picked tree stages all tracks, keeps bonus folders, rejects escapes and survives restart offline', () async {
    await restore([]);
    const prefix = '作品/RJ01754181-EroVoice.us';
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var cancel = true, unsafe = true;
    messenger.setMockMethodCallHandler(downloadTools, (call) async {
      expect(call.method, 'pickFolder');
      if (cancel) return null;
      final dir = call.arguments['temp'];
      final result = <String, String>{};
      Future<void> add(String path, List<int> bytes) async {
        final key = '${result.length + 1}.downloading';
        await File('$dir/$key').writeAsBytes(bytes);
        result[key] = path;
      }
      for (var i = 9; i > 0; i--) {
        await add('$prefix/Audio/0$i.mp3', [
          ...utf8.encode('ID3'), 4, 0, 0, 0, 0, 0, 0, ...List.filled(128, 0), ..._mp3, i,
        ]);
      }
      await add('$prefix/Bonus/scenario.txt', utf8.encode('Bonus'));
      await add('$prefix/Bonus/art.png', base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='));
      await add(unsafe ? '../escape.txt' : '$prefix/Bonus/broken.jpg', [1, 2, 3]);
      return result;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(downloadTools, null));
    Future<int?> pick() => service.importEroVoiceFolder(workId: 1754181, workTitle: 'Album', progress: (_) {});
    expect(await pick(), isNull);
    cancel = false;
    await expectLater(pick(), throwsA(isA<PlatformException>().having((e) => e.code, 'path', 'unsafe')));
    expect(service.tasks, isEmpty);
    unsafe = false;
    expect(await pick(), 9);
    expect(await pick(), 0);
    final saved = service.tasks.map((t) => t.hash).toList();
    await service.dispose();
    service = DownloadService.resetForTesting(network);
    await service.initialize();
    expect(service.tasks.map((t) => t.hash), saved);
    expect(saved, hasLength(11));
    final disk = <String, String>{};
    for (final task in service.tasks) {
      expect(task.resourcePath, startsWith('$prefix/'));
      final path = await service.getDownloadedFilePath(task.workId, task.hash);
      expect(path, isNot(contains('作品')));
      disk[task.hash!] = path!;
    }
    final restored = UnifiedFiles(
      const ResolvedSourceTracks(
        source: UnifiedSourceRef(source: UnifiedSourceKind.eroVoice, localId: '1754181',
          detailUrl: 'https://e.erovoice.us/album'),
        files: [], usedFallback: false,
      ), const Work(id: 1754181, title: 'Album'), service, null, offline: disk,
    ).localAudio();
    final groups = restored.files.single['children'].single['children'] as List;
    expect(groups.map((f) => f['title']), ['Audio', 'Bonus']);
    expect(groups[1]['children'].map((f) => f['type']), ['image', 'text']);
    expect(restored.tracks, hasLength(9));
    for (var i = 0; i < 9; i++) {
      final leaf = groups.first['children'][i];
      expect(restored.trackIndices[leaf], i);
      expect(restored.tracks[i].hash, leaf['hash']);
      expect(restored.tracks[i].title, '0${i + 1}.mp3');
      expect(restored.tracks[i].url, startsWith('file:'));
    }
    expect(network.requests, isEmpty);
  });

  test('Large script metadata audit: explicit scope, blocked APIs, duplicate, line and UTF-8 limits', () {
    final text = _script.replaceFirst('// @grant', '''// @match *://*.example.org/*
// @include https://cdn.test/music/*
// @grant GM_xmlhttpRequest
// @require https://cdn.test/lib.js
// @grant''');
    final script = UserScript.parse('$text//${'x' * 600000}')..enabled = true;
    expect(script.namespace, 'fixture');
    expect(script.version, '1');
    expect(script.description, 'Local metadata');
    expect(script.updateUrl, 'https://other.test/code.meta.js');
    expect(script.downloadUrl, 'https://other.test/code.user.js');
    expect(script.hosts, ['files.test', 'cdn.test']);
    expect(script.unsupported, isEmpty);
    expect(script.requires, ['https://cdn.test/lib.js']);
    expect(script.ready, isFalse);
    expect(script.rules(), isEmpty);
    expect(script.needsSites, isTrue);
    expect(script.active(Uri.parse('https://a.example.org/')), isFalse);
    final omitted = UserScript.parse(text.replaceFirst('*://*.example.org', 'http://example.org'));
    expect(omitted.skipped.single.explain(true), contains('Baris 7: @match "http://example.org/*"'));
    expect(() => UserScript.parse(_script).checkInstall([script]), throwsA(isA<ScriptProblem>()));
    expect(() => UserScript.parse('$_script${'文' * 360000}'), throwsA(UserScript.tooLarge));
    final excluded = UserScript.parse(text.replaceFirst('@match *', '@exclude *bad'))..enabled = true;
    expect(excluded.skipped.single.explain(false), contains('Line 7: @exclude'));
    expect(excluded.rules(), isEmpty);
    expect(() => UserScript.parse(_script.replaceFirst('@version', '@name')),
        throwsA(isA<ScriptProblem>().having((e) => e.line, 'duplicate name', 5)));
    final multi = UserScript.parse(text.replaceAll(RegExp(r'// @(grant GM_xmlhttpRequest|require .*)\n'), ''))
      ..enabled = true;
    expect(multi.rules().single['hosts'], ['files.test', 'cdn.test']);
    multi.muted.add('files.test');
    expect(UserScript.restore(jsonEncode([multi])).single.rules().single['hosts'], ['cdn.test']);
  });

  const broad = r'''// ==UserScript==
// @name Fixture tools
// @match *://*/*
// @exclude /^https?:\/\/assets\.test\//
// @exclude /^https?:\/\/([a-z0-9]+\.)*(demo|video)\.test\/(?!(public\/|watch\/)).*/
// @exclude /^(https?:\/\/)([^\/]+\.)?((pay|shop).test|(private).*|(.*).edu)(\/.*)/
// @require https://cdn.test/tool.js
// @connect data.test
// @grant GM_setValue
// @grant GM_getValue
// @grant GM_addStyle
// @grant GM_openInTab
// @grant GM_setClipboard
// @grant GM_registerMenuCommand
// @grant GM_xmlhttpRequest
// @grant window.onurlchange
// @run-at document-start
// ==/UserScript==
GM_setValue("color",palette);
window.color = GM_getValue("color");
window.menu = GM_registerMenuCommand("Show",() => window.clicked=true);
GM_setClipboard("copy");
GM_openInTab("file:///not-allowed");
for (let i=0; i<5; i++) GM_openInTab("https://files.test/next");
GM_xmlhttpRequest({url:"https://data.test/value",onload:r=>window.response=r.responseText});
GM_xmlhttpRequest({url:"https://else.test/value",onerror:()=>window.denied=true});
GM_xmlhttpRequest({url:"https://data.test/big",onerror:()=>window.oversize=true});
GM_xmlhttpRequest({url:"https://me:pass@data.test/a",onerror:()=>window.credentialsDenied=true});
window.onurlchange = () => window.changed=true;
''';

  test('Broad metadata needs selected origins and approved local libraries; exclusions survive import', () {
    final s = UserScript.parse(broad)..enabled = true;
    expect(s.skipped, isEmpty);
    expect(s.excludes, hasLength(3));
    expect(s.rules(), isEmpty);
    s.selected.addAll(['demo.test', 'static.pay.test', 'assets.test', 'asmr.one', 'api.asmr-200.com', 'localhost']);
    expect(s.rules(), isEmpty);
    s.libraries[s.requires.single] = ScriptLibrary('const palette="red";');
    expect(s.rules().single['hosts'], ['demo.test', 'static.pay.test', 'assets.test']);
    for (final url in ['https://demo.test/login', 'https://assets.test/image', 'https://static.pay.test/',
      'https://asmr.one/public/', 'https://api.asmr-200.com/', 'https://x.demo.test/watch/',
      'https://demo.test:444/public/', 'http://demo.test/public/', 'https://user@demo.test/public/']) {
      expect(s.active(Uri.parse(url)), isFalse, reason: url);
    }
    expect(s.active(Uri.parse('https://demo.test/public/a')), isTrue);
    final json = jsonEncode([s]);
    expect(UserScript.restore(json).single.active(Uri.parse('https://demo.test/watch/a')), isTrue);
    expect(UserScript.restore(json.replaceFirst('palette=', 'tampered=')).single.rules(), isEmpty);
    for (final bad in [r'/^https?:\/\/(.*)+$/', r'/^https:\/\/(a|aa)*$/', r'/^https:\/\/(?!a+).*/', '/']) {
      final blocked = UserScript.parse(_script.replaceFirst('// @grant', '// @exclude $bad\n// @grant'))..enabled = true;
      expect(blocked.rules(), isEmpty);
      expect(blocked.skipped.single.explain(true), contains('Baris 7: @exclude'));
    }
    final wildcard = UserScript.parse(_script.replaceFirst('https://files.test/*', '*://*.example.org/*/view/*'))
      ..enabled = true;
    expect(wildcard.rules(), isEmpty);
    wildcard.selected.addAll(['img.example.org', 'badexample.org', 'example.org']);
    expect(wildcard.rules().single['hosts'], ['img.example.org', 'example.org']);
    expect(wildcard.active(Uri.parse('https://img.example.org/a/view/b')), isTrue);
    expect(wildcard.active(Uri.parse('https://img.example.org/a/other/b')), isFalse);
    final old = UserScript.restore(jsonEncode([{
      'source': _script.replaceFirst('// @grant', '// @match *://*/*\n// @grant'),
      'enabled': true, 'muted': [],
    }])).single;
    expect(old.enabled, isFalse);
  });

  const pageScript = '''// ==UserScript==
// @name Page fixture
// @match *://*.example.org/*
// @match *://*.org/*
// @exclude https://files.example.org/private/*
// @run-at document-start
// @grant unsafeWindow
// ==/UserScript==
unsafeWindow.answer = unsafeWindow.pageFunction(21);
''';

  test('unsafeWindow stays local to approved top pages and errors identify only the failing script', () async {
    final s = UserScript.parse(pageScript);
    expect(s.enabled, isFalse);
    expect(s.limited, isTrue);
    expect(s.unsupported, isEmpty);
    expect(s.skipped.single.explain(false), contains('pattern too broad'));
    s.enabled = true;
    expect(s.rules(), isEmpty);
    s.selected.addAll(['files.example.org', 'other.org', 'asmr.one']);
    expect(s.rules().single['hosts'], ['files.example.org']);
    final broken = UserScript.parse(pageScript.replaceFirst('Page fixture', 'Broken')
        .replaceFirst('pageFunction(21)', 'missingFunction("private-value")'))
      ..selected.add('files.example.org')
      ..enabled = true;
    final plain = UserScript.parse(pageScript.replaceFirst('unsafeWindow', 'none')
        .replaceFirst('unsafeWindow.answer = unsafeWindow.pageFunction(21);', 'window.alias = typeof unsafeWindow;'))
      ..selected.add('files.example.org')
      ..enabled = true;
    final result = await Process.run('node', ['-e', '''
const assert = require("node:assert/strict");
global.window = global.top = global;
global.pageFunction = n => n * 2;
const errors = [];
console.info = text => errors.push(text);
function inject() {
  ${broken.rules().single['code']}
  ${s.rules().single['code']}
  ${plain.rules().single['code']}
}
for (const url of ["https://other.example.org/", "https://files.example.org/private/a",
                   "https://asmr.one/login", "file:///local", "content://local/data"]) {
  global.location = new URL(url);
  inject();
}
global.location = new URL("https://files.example.org/home");
global.top = {};
inject();
assert.equal(window.answer,undefined);
assert.deepEqual(errors,[]);
global.top = window;
inject();
assert.equal(window.answer,42);
assert.equal(window.alias,"undefined");
assert.equal("unsafeWindow" in window,false);
assert.deepEqual(errors,["hiraukan-script:${broken.key}:run"]);
'''], environment: {'LD_LIBRARY_PATH': ''});
    expect(result.exitCode, 0, reason: result.stderr.toString());
    s.muted.add('files.example.org');
    expect(UserScript.restore(jsonEncode([s])).single.rules(), isEmpty);
    final blocked = UserScript.parse(pageScript.replaceFirst('// ==/UserScript==', '// @grant GM_cookie\n// ==/UserScript=='))
      ..selected.add('files.example.org')
      ..enabled = true;
    expect(blocked.unsupported, ['GM_cookie']);
    expect(blocked.rules(), isEmpty);
  });

  testWidgets('Saved unsafeWindow scripts explain how to choose a site and stay off until approved', (t) async {
    final scripts = UserScript.restore(jsonEncode([UserScript.parse(pageScript)]));
    await t.pumpWidget(MaterialApp(home: UserScriptsScreen(scripts: scripts, site: 'files.example.org')));
    Future<void> tap(Finder f) async {
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }
    expect(find.textContaining('Tap the switch to choose sites'), findsOneWidget);
    await tap(find.byType(Switch));
    expect(find.textContaining('original page'), findsOneWidget);
    expect(t.widget<FilledButton>(find.widgetWithText(FilledButton, 'Enable')).onPressed, isNull);
    await tap(find.text('Add this site: files.example.org'));
    await tap(find.text('Cancel'));
    expect(scripts.single.hosts, isEmpty);
    expect(scripts.single.enabled, isFalse);
    await tap(find.byType(Switch));
    await tap(find.text('Add this site: files.example.org'));
    await tap(find.text('Enable'));
    expect(scripts.single.active(Uri.parse('https://files.example.org/')), isTrue);
    expect(scripts.single.active(Uri.parse('https://other.example.org/')), isFalse);
    expect(network.requests, isEmpty);
  });

  testWidgets('A script with only rejected sites can be inspected but never activated', (t) async {
    final scripts = <UserScript>[];
    final source = pageScript.replaceFirst('*://*.example.org/*', 'https://asmr.one/*')
        .replaceFirst('// @grant', '// @require https://cdn.test/library.js\n// @grant');
    await t.pumpWidget(MaterialApp(home: UserScriptsScreen(scripts: scripts, site: 'files.example.org')));
    await t.tap(find.text('Add script'));
    await t.pumpAndSettle();
    await t.tap(find.text('New script'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), source);
    await t.tap(find.text('Preview'));
    await t.pumpAndSettle();
    expect(find.textContaining('Cannot run'), findsOneWidget);
    expect(find.textContaining('pattern too broad'), findsOneWidget);
    expect(find.textContaining('https://asmr.one/*'), findsOneWidget);
    expect(find.text('Allow download for review'), findsNothing);
    expect(find.text('Add site'), findsNothing);
    await t.tap(find.text('Install disabled'));
    await t.pumpAndSettle();
    expect(t.widget<Switch>(find.byType(Switch)).onChanged, isNull);
    expect(scripts.single.enabled, isFalse);
    expect(network.requests, isEmpty);
    final imported = UserScript.importList(UserScript.exportList(scripts, code: true), []);
    final restored = UserScript.restore(jsonEncode(imported)).single;
    expect(restored.source, source);
    expect(restored.skipped, hasLength(2));
    restored.enabled = true;
    restored.selected.add('files.example.org');
    restored.libraries[restored.requires.single] = ScriptLibrary('void 0;');
    expect(restored.hosts, isEmpty);
    expect(restored.rules(), isEmpty);
  });

  test('Script list is opt-in, settings bind to code, imports never enable or fetch dependencies', () {
    final s = UserScript.parse(broad)..enabled = true;
    s.selected.add('demo.test');
    s.muted.add('demo.test');
    s.libraries[s.requires.single] = ScriptLibrary('const privateLibrary=123;');
    final settings = UserScript.exportList([s], code: false);
    expect(settings, isNot(contains('GM_setValue')));
    expect(settings, isNot(contains('privateLibrary')));
    expect(() => UserScript.importList(settings, []), throwsFormatException);
    final restored = UserScript.importList(settings, [UserScript.parse(broad)]).single;
    expect(restored.enabled, isFalse);
    expect(restored.muted, {'demo.test'});
    expect(restored.hosts, {'demo.test'});
    final exported = UserScript.exportList([s], code: true);
    expect(exported, isNot(contains('privateLibrary')));
    expect(UserScript.importList(exported, []).single.source, broad);
    expect(() => UserScript.importList(exported.replaceAll('demo.test', 'asmr.one'), [s]), throwsFormatException);
    expect(() => UserScript.importList(exported.replaceAll('palette', 'changed'), []), throwsFormatException);
    expect(s.enabled, isTrue);
    expect(network.requests, isEmpty);
  });

  test('Page grants use scoped storage, anonymous bounded CORS, trusted menu clicks and fixed errors', () async {
    final s = UserScript.parse(broad)..enabled = true;
    s.selected.add('demo.test');
    s.libraries[s.requires.single] = ScriptLibrary('const palette="red";');
    final code = s.rules().single['code'];
    final result = await Process.run('node', ['-e', '''
const assert = require("node:assert/strict");
global.window = global.top = global;
global.location = new URL("https://demo.test/login");
global.localStorage = {getItem:k=>localStorage[k],setItem:(k,v)=>localStorage[k]=v};
const buttons=[], failures=[], calls=[];
global.document = {documentElement:{appendChild(){}},getElementById:()=>null,createElement:tag=>({
  style:{},appendChild:b=>{if(b.type==="button") buttons.push(b)},
  addEventListener(_,f){this.click=f}
})};
global.addEventListener=global.dispatchEvent=()=>{};
global.history={pushState:()=>location.pathname="/watch/a",replaceState(){}};
global.fetch=async (url,opts)=>{
  calls.push([url,opts]);
  return new Response(url.endsWith("/big") ? "x".repeat(262145) : "yes");
};
console.info=s=>failures.push(s);
$code
assert.equal(window.color,undefined);
location.pathname="/public/a";
$code
assert.equal(color,"red");
assert.equal(buttons.length,4);
buttons[0].click({isTrusted:false});
assert.equal(window.clicked,undefined);
buttons[0].click({isTrusted:true});
assert.equal(window.clicked,true);
history.pushState();
setTimeout(()=>{
  assert.equal(window.changed,true);
  assert.equal(window.denied,true);
  assert.equal(window.oversize,true);
  assert.equal(window.credentialsDenied,true);
  assert.equal(window.response,"yes");
  assert.equal(calls.length,2);
  assert.equal(calls[0][0],"https://data.test/value");
  assert.equal(calls[0][1].credentials,"omit");
  assert.equal(calls[0][1].redirect,"error");
  assert.equal(calls[0][1].referrerPolicy,"no-referrer");
  assert(failures.some(f=>f.endsWith(":limit")));
  assert(failures.every(f=>/^hiraukan-script:[a-f0-9]{64}:(limit|api)\$/.test(f)));
},0);
'''], environment: {'LD_LIBRARY_PATH': ''});
    expect(result.exitCode, 0, reason: result.stderr.toString());
  });

  testWidgets('A broad script is previewed before library fetch and site selection; reload uses local bytes', (t) async {
    final scripts = <UserScript>[];
    network.serve = (_) => ResponseBody.fromString('const palette="red";', 200);
    await t.pumpWidget(MaterialApp(home: UserScriptsScreen(scripts: scripts, site: 'demo.test',
        createClient: () async => Dio()..httpClientAdapter = network)));
    Future<void> tap(String label) async {
      final finder = find.text(label);
      await t.ensureVisible(finder);
      await t.pumpAndSettle();
      await t.tap(finder);
      await t.pumpAndSettle();
    }
    await tap('Add script');
    await tap('Add from user sharing');
    await t.enterText(find.byType(TextField), broad);
    await tap('Preview');
    expect(network.requests, isEmpty);
    await tap('Add this site: demo.test');
    await tap('Allow download for review');
    expect(network.requests.single.uri.toString(), 'https://cdn.test/tool.js');
    expect(network.requests.single.followRedirects, isFalse);
    expect(find.textContaining('SHA-256: '), findsOneWidget);
    await tap('Install disabled');
    expect(scripts.single.enabled, isFalse);
    await t.ensureVisible(find.byType(Switch));
    await t.tap(find.byType(Switch));
    await t.pumpAndSettle();
    await tap('Enable');
    expect(scripts.single.active(Uri.parse('https://demo.test/public/a')), isTrue);
    expect(scripts.single.active(Uri.parse('https://else.test/')), isFalse);
    expect(network.requests, hasLength(1));
  });

  testWidgets('An older script with duplicate version metadata stays editable without blocking other scripts', (t) async {
    final legacy = _script.replaceFirst('@version 1', '@version 1\n// @version 2');
    final scripts = UserScript.restore(jsonEncode([
      {'source': legacy, 'enabled': true, 'muted': ['files.test']},
      {'source': _script.replaceFirst('Example', 'Other'), 'enabled': true, 'muted': []},
    ]));
    expect(scripts.first.enabled, isFalse);
    expect(scripts.expand((s) => s.rules()), hasLength(1));
    final copy = UserScript.restore(jsonEncode(scripts));
    expect(copy.first.source, legacy);
    expect(copy.first.muted, {'files.test'});
    expect(copy.last.active(Uri.parse('https://files.test/audio')), isTrue);
    await t.pumpWidget(MaterialApp(home: UserScriptsScreen(scripts: copy)));
    expect(find.textContaining('Line 6: Duplicate @version'), findsOneWidget);
    expect(t.widget<Switch>(find.byType(Switch).first).onChanged, isNull);
    await t.tap(find.byTooltip('Edit source').first);
    await t.pumpAndSettle();
    expect(t.widget<TextField>(find.byType(TextField)).controller!.text, legacy);
    await t.enterText(find.byType(TextField), _script);
    await t.tap(find.text('Preview'));
    await t.pumpAndSettle();
    await t.tap(find.text('Save and disable'));
    await t.pumpAndSettle();
    expect(copy.first.source, _script);
    expect(copy.first.enabled, isFalse);
    expect(copy.first.muted, {'files.test'});
    expect(t.widget<Switch>(find.byType(Switch).first).onChanged, isNotNull);
  });

  test('Script sources refuse account, private, signed, wrong ID, oversize and redirected responses', () async {
    for (final url in ['http://example.org/a', 'https://asmr.one/a', 'https://127.0.0.1/a',
      'https://a:b@cdn.test/a', 'https://cdn.test/a?token=secret', 'https://cdn.test/session/id/a.user.js']) {
      expect(() => ScriptSource.publicUrl(url), throwsFormatException);
    }
    Future<Dio> client() async => Dio()..httpClientAdapter = network;
    network.serve = (_) => ResponseBody.fromString('{"id":2,"code_url":"https://other.test/test.user.js"}', 200);
    await expectLater(ScriptSource.fetch('https://greasyfork.org/scripts/1', client), throwsFormatException);
    expect(network.requests.single.uri.host, 'api.greasyfork.org');
    const link = 'https://files.test/code.user.js';
    network.serve = (_) => ResponseBody.fromString('', 302, headers: {'location': ['https://asmr.one/']});
    await expectLater(ScriptSource.fetch(link, client), throwsFormatException);
    network.serve = (_) => ResponseBody.fromBytes(Uint8List(UserScript.limit + 1), 200);
    await expectLater(ScriptSource.fetch(link, client), throwsA(UserScript.tooLarge));
    expect(network.requests, hasLength(3));
  });

  for (final add in ['New script', 'Add from user sharing', 'Import from URL', 'Import from file', 'Install from GreasyFork']) {
    testWidgets('Manual script: $add previews before installation', (t) async {
      final scripts = <UserScript>[];
      const url = 'https://files.test/a.user.js';
      const fork = 'https://update.greasyfork.org/scripts/5/script.user.js';
      FilePicker.platform = _ScriptPicker();
      network.serve = (req) => ResponseBody.fromString(req.uri.host == 'api.greasyfork.org'
          ? '{"id":5,"code_url":"$fork"}' : _script, 200);
      await t.pumpWidget(MaterialApp(home: UserScriptsScreen(
        scripts: scripts, createClient: () async => Dio()..httpClientAdapter = network,
      )));
      Future<void> tap(Finder finder) async {
        await t.ensureVisible(finder);
        await t.pumpAndSettle();
        await t.tap(finder);
        await t.pumpAndSettle();
      }
      await tap(find.text('Add script'));
      expect(find.textContaining('1 MiB'), findsWidgets);
      await tap(find.text(add));
      if (add != 'Import from file') {
        if (add == 'New script') expect(t.widget<TextField>(find.byType(TextField)).controller!.text, contains('@match'));
        await t.enterText(find.byType(TextField), switch (add) {
          'Import from URL' => url,
          'Install from GreasyFork' => 'https://greasyfork.org/en/scripts/5-fixture',
          _ => _script,
        });
        await tap(find.text('Preview'));
      }
      expect(scripts, isEmpty);
      expect(find.textContaining('${utf8.encode(_script).length} byte'), findsOneWidget);
      await tap(find.text('Install disabled'));
      expect(scripts.single.enabled, isFalse);
      expect(network.requests.every((r) => !r.followRedirects && !r.headers.containsKey('Cookie') &&
          !r.headers.containsKey('Authorization')), isTrue);
      if (add == 'Install from GreasyFork') {
        expect(network.requests.map((r) => r.uri.toString()), ['https://api.greasyfork.org/scripts/5.json', fork]);
      } else if (add == 'Import from URL') {
        expect(network.requests.single.uri.toString(), url);
        await tap(find.text('Sites, APIs and source'));
        await tap(find.byType(CheckboxListTile));
        expect(scripts.single.muted, {'files.test'});
        scripts.single.enabled = true;
        network.serve = (_) => ResponseBody.fromString(_script.replaceFirst('@version 1', '@version 2')
            .replaceFirst('@match', '@match https://next.test/*\n// @match')
            .replaceFirst('GM_info', 'GM_download\n// @grant unsafeWindow'), 200);
        await tap(find.byTooltip('Update'));
        expect(t.widget<TextField>(find.byType(TextField)).controller!.text, url);
        await tap(find.text('Preview'));
        for (final change in ['Example · 1', 'Example · 2', 'Unsupported: GM_download']) {
          expect(find.descendant(of: find.byType(AlertDialog), matching: find.textContaining(change)), findsOneWidget);
        }
        expect(find.descendant(of: find.byType(AlertDialog), matching: find.textContaining('https://next.test/*')),
            findsNWidgets(2)); // Both the new metadata and the consent delta.
        expect(find.descendant(of: find.byType(CheckboxListTile),
            matching: find.textContaining('unsafeWindow')), findsOneWidget);
        expect(scripts.single.version, '1');
        expect(t.widget<FilledButton>(find.widgetWithText(FilledButton, 'Save and disable')).onPressed, isNull);
        await tap(find.text('I approve the new permissions'));
        await tap(find.text('Save and disable'));
        final copy = UserScript.restore(jsonEncode(scripts)).single;
        expect(copy.origin.toString(), url);
        expect(copy.updated, isNotNull);
        expect(copy.muted, {'files.test'});
        expect(copy.enabled, isFalse);
        expect(copy.version, '2');
        expect(network.requests, hasLength(2));
      } else {
        expect(network.requests, isEmpty);
      }
    });
  }

  testWidgets('Dark script manager searches and opens actions with large Indonesian text', (t) async {
    t.view.physicalSize = const Size(350, 700);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(
      theme: ThemeData.dark(), locale: const Locale('id'), supportedLocales: S.supportedLocales,
      localizationsDelegates: S.localizationsDelegates,
      home: MediaQuery(data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: UserScriptsScreen(scripts: [UserScript.parse(_script)])),
    ));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'missing');
    await t.pumpAndSettle();
    expect(find.text('Tidak ada hasil.'), findsOneWidget);
    await t.enterText(find.byType(TextField), 'FILES.test');
    await t.pumpAndSettle();
    expect(find.text('Example'), findsOneWidget);
    await t.ensureVisible(find.text('Tambah script'));
    await t.tap(find.text('Tambah script'));
    await t.pumpAndSettle();
    expect(find.text('Script baru'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('Indonesian installation errors show the affected line and a local recovery action', (t) async {
    await t.pumpWidget(const MaterialApp(locale: Locale('id'), supportedLocales: S.supportedLocales,
        localizationsDelegates: S.localizationsDelegates, home: UserScriptsScreen(scripts: [])));
    await t.pumpAndSettle();
    await t.tap(find.text('Tambah script'));
    await t.pumpAndSettle();
    await t.tap(find.text('Script baru'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), _script.replaceFirst('https://files.test', 'https://asmr.one'));
    await t.tap(find.text('Pratinjau'));
    await t.pumpAndSettle();
    expect(find.text('Belum dipasang'), findsOneWidget);
    expect(find.textContaining('Baris 6: @match'), findsOneWidget);
    expect(find.text('Ubah sumber'), findsOneWidget);
    expect(find.text('Not installed'), findsNothing);
  });

  testWidgets('Script consent shows scope, exclusions and source; unsupported grants stay disabled', (t) async {
    const source = '''
// ==UserScript==
// @name Local test
// @include https://host.test/*
// @exclude https://host.test/account/*
// @grant GM_info
// @run-at document-idle
// ==/UserScript==
document.title = "test";
''';
    final scripts = [UserScript.parse(source), UserScript.parse(source.replaceFirst('GM_info', 'GM_download'))];
    await t.pumpWidget(MaterialApp(home: UserScriptsScreen(scripts: scripts)));
    expect(t.widget<Switch>(find.byType(Switch).last).onChanged, isNull);
    expect(find.textContaining('Unsupported: GM_download'), findsOneWidget);
    await t.tap(find.byType(Switch).first);
    await t.pumpAndSettle();
    expect(scripts.first.enabled, isFalse);
    final dialog = find.byType(AlertDialog);
    expect(find.descendant(of: dialog, matching: find.textContaining('Except: https://host.test/account/*')), findsOneWidget);
    await t.tap(find.descendant(of: dialog, matching: find.text('View source')));
    await t.pumpAndSettle();
    expect(find.byType(SelectableText), findsOneWidget);
    await t.tap(find.text('Enable'));
    await t.pumpAndSettle();
    expect(scripts.first.enabled, isTrue);
    await t.tap(find.byType(Switch).first);
    await t.pumpAndSettle();
    expect(scripts.first.enabled, isFalse);
    await t.tap(find.byTooltip('Delete').first);
    await t.pumpAndSettle();
    expect(scripts.single.unsupported, ['GM_download']);
  });

  test('Manual scripts default off, scope timing, disable per site and reject unsupported APIs', () async {
    String source(String match, String grant, String timing) => '''
// ==UserScript==
// @name Test
// @match $match
// @grant $grant
// @run-at $timing
// ==/UserScript==
document.title = "changed";
''';
    for (final bad in ['http://host.test/*', 'https://*.test/*','https://api.asmr.one/*',
      'https://asmr.one/*','https://api.asmr-100.com/*','https://host.test@other.test/*','file:///data/*']) {
      expect(() => UserScript.parse(source(bad, 'none', 'document-start')), throwsFormatException);
    }
    expect(() => UserScript.parse('broken'), throwsFormatException);
    const match = 'https://host.test/album/*';
    final mixed = source(match, 'none', 'document-end')
        .replaceFirst('@match', '@include')
        .replaceFirst('// @grant', '// @exclude https://host.test/album/account/*\n// @grant');
    final scoped = UserScript.parse(mixed)..enabled = true;
    expect(scoped.active(Uri.parse('https://host.test/album/page')), isTrue);
    expect(scoped.active(Uri.parse('https://host.test/album/account/private')), isFalse);
    expect(scoped.active(Uri.parse('https://host.test:444/album/page')), isFalse);
    expect(() => UserScript.parse(mixed.replaceFirst('host.test', 'asmr.one')), throwsFormatException);
    final wildcard = UserScript.parse(mixed.replaceFirst('account/*', '*/private'))..enabled = true;
    expect(wildcard.active(Uri.parse('https://host.test/album/a/private')), isFalse);
    expect(wildcard.active(Uri.parse('https://host.test/album/a/public')), isTrue);
    final moved = await Process.run('node', ['-e', '''
global.window = global.top = global;
global.location = {origin: "https://host.test", pathname: "/album/page"};
let end;
global.document = {title: "original", addEventListener: (k,f) => end=f};
${scoped.rules().single['code']}
global.location.pathname = "/album/account/private";
end();
if (document.title !== "original") process.exit(1);
'''], environment: {'LD_LIBRARY_PATH': ''});
    expect(moved.exitCode, 0, reason: moved.stderr.toString());
    final blocked = UserScript.parse(source(match, 'GM_cookie', 'document-end'))..enabled = true;
    expect(blocked.unsupported, ['GM_cookie']);
    expect(blocked.rules(), isEmpty);
    for (final when in ['document-start', 'document-end', 'document-idle']) {
      final script = UserScript.parse(source(match, 'GM_addStyle', when));
      expect(script.rules(), isEmpty);
      script.enabled = true;
      expect(script.active(Uri.parse('https://host.test/album/a')), isTrue);
      expect(script.active(Uri.parse('https://other.test/album/a')), isFalse);
      expect(script.active(Uri.parse('https://host.test/private')), isFalse);
      final code = script.rules().single['code'];
      final result = await Process.run('node', ['-e', '''
global.window = global.top = global;
global.location = {origin: "https://host.test", pathname: "/album/a"};
const events = {};
global.document = {title: "initial", addEventListener: (k, f) => events[k] = f};
global.addEventListener = document.addEventListener;
$code
if (document.title !== "${when == 'document-start' ? 'changed' : 'initial'}") process.exit(1);
${when == 'document-start' ? '' : when == 'document-end' ? 'events.DOMContentLoaded();' : 'events.load();'}
setTimeout(() => {if(document.title !== "changed") process.exit(2);}, 10);
'''], environment: {'LD_LIBRARY_PATH': ''});
      expect(result.exitCode, 0, reason: result.stderr.toString());
      script.muted.add('host.test');
      expect(UserScript.restore(jsonEncode([script])).single.rules(), isEmpty);
      expect(UserScript.restore('[]'), isEmpty);
    }
  });

  test('Picked and downloaded archives extract serially without a screen; cancel keeps the source', () async {
    await service.dispose();
    service = DownloadService.resetForTesting(network, autoExtract: true);
    await restore([]);
    final bytes = ZipEncoder().encode(Archive()..addFile(ArchiveFile('track.mp3', _mp3.length, _mp3)))!;
    final picked = await File('${root.path}/auto.zip').writeAsBytes(bytes);
    final started = Completer<void>(), release = Completer<void>();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var calls = 0;
    messenger.setMockMethodCallHandler(downloadTools, (call) async {
      if (call.method == 'cancel') {
        release.complete();
        return null;
      }
      expect(call.method, 'extract');
      if (++calls == 1) {
        started.complete();
        await release.future;
      }
      await File('${call.arguments["temp"]}/1.downloading').writeAsBytes(_mp3);
      return {'1.downloading': 'song.mp3'};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(downloadTools, null));
    await service.importEroVoice(workId: 42, workTitle: 'A', name: 'auto.zip', source: picked, size: bytes.length);
    await started.future.timeout(const Duration(seconds: 5));
    final first = service.tasks.single;
    expect(service.archiveProgress(first)!.value.state, 'running');
    network.bytes = bytes;
    network.release.complete();
    final archived = service.tasksStream.firstWhere((tasks) => tasks.where((t) => t.canExtract).length == 2);
    await service.addBrowserDownload(workId: 43, workTitle: 'B', name: 'second.zip', url: _cdn);
    final second = (await archived.timeout(const Duration(seconds: 5))).last;
    final job = service.archiveProgress(second)!;
    expect(job.value.state, 'queued');
    final done = Completer<void>();
    job.addListener(() {
      if (job.value.state == 'done') done.complete();
    });
    await service.cancelExtraction();
    await done.future.timeout(const Duration(seconds: 5));
    expect(calls, 2);
    expect(service.archiveProgress(first)!.value.state, 'cancelled');
    expect(service.tasks.where((t) => t.workId == 42).single, first);
    expect(await picked.readAsBytes(), bytes);
    expect(job.value.value, 1);
    expect(service.tasks.last.workId, 43);
    expect(service.tasks.last.fileName, endsWith('song.mp3'));
    expect(await service.getDownloadedFilePath(43, second.hash), isNotNull);
    expect(await downloads.list(recursive: true).where((f) => f.path.contains('.unpack-')).isEmpty, isTrue);
  });

  test('File import rejects a truncated ZIP and retains an encrypted archive without publishing a track', () async {
    await service.dispose();
    service = DownloadService.resetForTesting(network, autoExtract: true);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(downloadTools, (call) async => throw PlatformException(code: 'password'));
    addTearDown(() => messenger.setMockMethodCallHandler(downloadTools, null));
    await restore([]);
    final bytes = ZipEncoder().encode(Archive()..addFile(ArchiveFile('track.mp3', _mp3.length, _mp3)))!;
    final picked = File('${root.path}/album.zip');
    Future<EnqueueResult> pick() => service.importEroVoice(
      workId: 42, workTitle: 'Work', name: 'album.zip', source: picked, size: picked.lengthSync(),
    );
    await picked.writeAsBytes(bytes.sublist(0, bytes.length - 22));
    expect(await pick(), EnqueueResult.unavailable);
    await picked.writeAsBytes(bytes);
    expect(await pick(), EnqueueResult.added);
    final job = service.archiveProgress(service.tasks.single)!;
    final rejected = Completer<void>();
    void check() {
      if (job.value.state == 'password' && !rejected.isCompleted) rejected.complete();
    }
    job.addListener(check);
    check();
    await rejected.future.timeout(const Duration(seconds: 5));
    final path = await service.getDownloadedFilePath(42, service.tasks.single.hash);
    expect(await File(path!).readAsBytes(), bytes);
    expect(await downloads.list(recursive: true).where((f) => f.path.endsWith('mp3')).isEmpty, isTrue);
  });

  test('File import validates the copy, detects renamed duplicates and restores local work', () async {
    await restore([]);
    final picked = await File('${root.path}/picked').writeAsString('login page');
    Future<EnqueueResult> pick(String name) => service.importEroVoice(
      workId: -42, workTitle: 'Local', name: name, source: picked, size: picked.lengthSync(),
    );
    expect(await pick('broken.mp3'), EnqueueResult.unavailable);
    await picked.writeAsBytes(_mp3);
    expect(await pick('../bad.mp3'), EnqueueResult.unavailable);
    expect(await pick('song.mp3'), EnqueueResult.added);
    expect(await pick('renamed.mp3'), EnqueueResult.available);
    expect(await picked.readAsBytes(), _mp3);
    final hash = service.tasks.single.hash!;
    await service.dispose();
    service = DownloadService.resetForTesting(network);
    await service.initialize();
    final path = await service.getDownloadedFilePath(-42, hash);
    expect(path, endsWith('song.mp3'));
    final files = UnifiedFiles(
      const ResolvedSourceTracks(
        source: UnifiedSourceRef(source: UnifiedSourceKind.eroVoice, localId: 'local',
          detailUrl: 'https://e.erovoice.us/local'),
        files: [], usedFallback: false,
      ),
      const Work(id: -42, title: 'Local'), service, null, offline: {hash: path!},
    ).localAudio();
    expect(files.tracks.single.workId, -42);
    expect(files.tracks.single.title, 'song.mp3');
    expect(files.tracks.single.url, startsWith('file:'));
    await File(path).delete();
    expect(await service.getDownloadedFilePath(-42, hash), isNull);
    expect(network.requests, isEmpty);
  });

  Future<OfflinePackageResult> bulk(List<String> hashes) =>
      OfflinePackageService.instance.makeAvailableOffline(
        work: _work.copyWith(children: hashes.map(_file).toList()),
        host: _host,
        token: '',
        coverUrl: '',
      );

  Future<void> finish(int count) async {
    final completed = service.tasksStream.firstWhere(
      (tasks) => tasks.where((t) => t.status == _done).length == count,
    );
    network.release.complete();
    await completed.timeout(const Duration(seconds: 5));
  }

  Future<EnqueueResult> selectUrl(String url, {String hash = 'a', int workId = 42}) async {
    final result = await OfflinePackageService.instance.makeAvailableOffline(
      work: Work(
        id: workId,
        title: 'Example',
        children: [AudioFile(type: 'file', title: '$hash.mp3', hash: hash, mediaDownloadUrl: url)],
      ),
      host: _host,
      token: 'session-fixture',
      coverUrl: '',
    );
    return result.results.single;
  }

  testWidgets(
    'Unified direct download uses the real queue and retries without account credentials',
    (tester) async {
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: SizedBox())));
      final context = tester.element(find.byType(Scaffold));
      await tester.runAsync(() async {
        await StorageService.setString('server_cookie', 'test=private-fixture');
        await restore([], ready: false);
        service.updateSession(host: _host, token: 'session-fixture');
        network.firstStatus = 503;
        const hash = 'hentai_asmr:RJ123456:0';
        final files = UnifiedFiles(
          const ResolvedSourceTracks(
            source: UnifiedSourceRef(
              source: UnifiedSourceKind.hentaiAsmr,
              localId: 'RJ123456',
              detailUrl: 'https://hentaiasmr.moe/work',
            ),
            files: [
              {'title': 'a.mp3', 'hash': hash, 'type': 'audio', 'mediaStreamUrl': _cdn},
              {
                'title': 'b.mp3',
                'hash': 'b',
                'type': 'audio',
                'mediaStreamUrl': '$_host/api/media/stream/b.mp3',
              },
              {
                'title': 'c.mp3',
                'hash': 'c',
                'type': 'audio',
                'mediaStreamUrl': '$_cdn&other=session-fixture',
              },
            ],
            usedFallback: false,
          ),
          _work,
          service,
          _host,
        );
        expect(files.downloads.keys, [hash]);
        final rejected = service.tasksStream.firstWhere(
          (tasks) => tasks.any((t) => t.status == _failed),
        );
        await files.enqueue(context, [hash], () => true);
        await rejected.timeout(const Duration(seconds: 5));
        await files.enqueue(context, [hash], () => true);
        await finish(1);
        expect(service.tasks.single.status, _done);
        expect(network.requests, hasLength(2));
        for (final request in network.requests) {
          expect(request.uri.toString(), _cdn);
          expect(request.headers.keys.map((key) => key.toLowerCase()), isNot(contains('cookie')));
        }
        final key = service.tasks.single.hash!;
        final path = await service.getDownloadedFilePath(42, key);
        expect(await File(path!).readAsString(), 'audio');
        await service.reloadMetadataFromDisk();
        expect(await service.getDownloadedFilePath(42, key), path);
        // The adapter numbers links by document order. A newly inserted link
        // at index zero must not inherit a.mp3, even after a disk rescan.
        final reordered = UnifiedFiles(
          ResolvedSourceTracks(
            source: files.resolved.source,
            files: const [
              {
                'title': 'new.mp3',
                'hash': hash,
                'type': 'audio',
                'mediaStreamUrl': 'https://cdn.test/new.mp3',
              },
              {
                'title': 'a.mp3',
                'hash': 'hentai_asmr:RJ123456:1',
                'type': 'audio',
                'mediaStreamUrl': _cdn,
              },
            ],
            usedFallback: false,
          ),
          _work,
          service,
          _host,
        );
        await reordered.enqueue(context, reordered.downloads.keys, () => true);
        expect(service.tasks.where((t) => t.fileName.endsWith('/new.mp3')).single.hash, isNot(key));
        expect(service.tasks.where((t) => t.fileName.endsWith('/a.mp3')).single.hash, key);
      });
    },
  );

  testWidgets(
    'EroVoice URL-based local IDs can queue public files without embedding the page URL in task IDs',
    (tester) async {
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: SizedBox())));
      final context = tester.element(find.byType(Scaffold));
      await tester.runAsync(() async {
        await restore([]);
        const page = 'https://e.erovoice.us/2026/12/example.html';
        network.bytes = _mp3;
        const hash = 'ero_voice:$page:0';
        final files = UnifiedFiles(
          const ResolvedSourceTracks(
            source: UnifiedSourceRef(
              source: UnifiedSourceKind.eroVoice,
              localId: page,
              detailUrl: page,
            ),
            files: [
              {'title': 'a.mp3', 'hash': hash, 'type': 'audio', 'mediaStreamUrl': _cdn},
            ],
            usedFallback: false,
          ),
          _work.copyWith(id: -42),
          service,
          _host,
        );
        expect(files.downloads.keys, [hash]);
        await files.enqueue(context, [hash], () => true);
        await finish(1);
        final task = service.tasks.single;
        expect(task.id, isNot(contains(page)));
        expect(task.hash, startsWith('ero_voice:'));
        await service.reloadMetadataFromDisk();
        expect(await service.getDownloadedFilePath(-42, task.hash), isNotNull);
      });
    },
  );

  test(
    'EroVoice restores an archive by work and public file identity after reorder and rename',
    () async {
      const source = UnifiedSourceRef(
        source: UnifiedSourceKind.eroVoice,
        localId: 'RJ123456',
        detailUrl: 'https://e.erovoice.us/2026/12/example.html',
      );
      UnifiedFiles view(Work work, String sig, {bool reverse = false}) {
        final rows = [
          for (final part in ['a', 'b'])
            {
              'title': '$sig.zip',
              'hash': part,
              'type': 'archive',
              'mediaDownloadUrl': 'https://cdn.test/$part/rain.zip?sig=$sig',
            },
        ];
        return UnifiedFiles(
          ResolvedSourceTracks(
            source: source,
            files: reverse ? rows.reversed.toList() : rows,
            usedFallback: false,
          ),
          work,
          service,
          _host,
        );
      }

      await restore([]);
      final first = view(_work, 'old');
      final hash = first.taskHash('a')!;
      network.bytes = base64Decode(
        'UEsDBBQAAAAAACVak13uQOUFBwAAAAcAAAAIAAAAUmFpbi50eHRmaXh0dXJlUEsBAhQDFAAAAAAAJVqTXe5A5QUHAAAABwAAAAgAAAAAAAAAAAAAAIABAAAAAFJhaW4udHh0UEsFBgAAAAABAAEANgAAAC0AAAAAAA==',
      );
      await service.addTask(
        workId: 42,
        workTitle: _work.title,
        fileName: 'EroVoice/${first.downloads['a']!.path}',
        downloadUrl: first.downloads['a']!.url,
        hash: hash,
      );
      await finish(1);
      final original = await service.getDownloadedFilePath(42, hash);
      expect(original, isNotNull);
      await service.dispose();
      service = DownloadService.resetForTesting(network);
      await service.initialize();
      final fresh = view(_work.copyWith(title: 'New title'), 'new', reverse: true);
      expect(fresh.taskHash('a'), hash);
      expect(await service.getDownloadedFilePath(42, fresh.taskHash('a')), original);
      expect(await service.getDownloadedFilePath(42, fresh.taskHash('b')), isNull);
      expect(view(_work.copyWith(id: 43), 'new').taskHash('a'), isNot(hash));
      expect(await service.getDownloadedFilePath(43, hash), isNull);
      expect(network.requests, hasLength(1));
    },
  );

  test('notification off pauses a live download without resuming it on the default network', () async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final vpn = VpnController();
    messenger.setMockMethodCallHandler(VpnController.channel, (_) async => {'state': 'off'});
    addTearDown(() {
      VpnController.channel.setMethodCallHandler(null);
      messenger.setMockMethodCallHandler(VpnController.channel, null);
      VpnRoute.blocked = false;
    });
    await vpn.initialize();
    vpn.phase = VpnPhase.connected;
    await restore([_task('a', _pending)]);
    await network.started.future.timeout(const Duration(seconds: 5));
    await messenger.handlePlatformMessage(VpnController.channel.name,
        VpnController.channel.codec.encodeMethodCall(
          const MethodCall('changed', {'state': 'disconnecting'}),
        ), null);
    expect(VpnRoute.blocked, isTrue);
    expect(service.tasks.single.status, _paused);
    await messenger.handlePlatformMessage(VpnController.channel.name,
        VpnController.channel.codec.encodeMethodCall(
          const MethodCall('changed', {'state': 'off', 'notificationOff': true}),
        ), null);
    network.release.complete();
    expect(vpn.phase, VpnPhase.off);
    expect(VpnRoute.blocked, isFalse);
    expect(service.tasks.single.status, _paused);
    expect(await service.getDownloadedFilePath(42, 'a'), isNull);
    expect(network.requests, hasLength(1));
  });

  test('VPN loss pauses an in-flight transfer and blocks its late completion', () async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(VpnController.channel, (_) async => {
      'state': 'failed', 'reason': 'interrupted',
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(VpnController.channel, null);
      VpnRoute.blocked = false;
    });
    await restore([_task('a', _pending)]);
    await network.started.future.timeout(const Duration(seconds: 5));
    await VpnController().refresh();
    network.release.complete();
    expect(service.tasks.single.status, _paused);
    expect(await service.getDownloadedFilePath(42, 'a'), isNull);
    await service.resumeTask(service.tasks.single.id);
    expect(network.requests, hasLength(1));
    expect(service.tasks.single.status, isNot(_done));
  });

  test('a truncated download is not published as an offline file', () async {
    network.declared = 2000;
    await restore([_task('a', _pending)]);
    final settled = service.tasksStream.firstWhere((t) => [_failed, _done].contains(t.single.status));
    network.release.complete();
    expect((await settled).single.status, _failed);
    expect(await service.getDownloadedFilePath(42, 'a'), isNull);
  });

  test('EroVoice rejects JSON with a misleading ftyp marker in a claimed M4A', () async {
    network.bytes = utf8.encode('{"xxftyp":"expired"}');
    network.contentType = 'application/octet-stream';
    await restore([_task('ero_voice:42:a', _pending, url: _cdn).copyWith(fileName: 'rain.m4a')]);
    final settled = service.tasksStream.firstWhere(
      (t) => [_failed, _done].contains(t.single.status),
    );
    network.release.complete();
    expect((await settled).single.status, _failed);
  });

  test('a completed ASMR.one task cannot play a truncated or in-progress file', () async {
    final task = _task('native', _done).copyWith(totalBytes: _mp3.length);
    final file = await File('${downloads.path}/42/${task.fileName}').create(recursive: true);
    await file.writeAsBytes(_mp3);
    await restore([task]);
    expect(await service.getDownloadedFilePath(42, task.hash), file.path);
    final temp = await File('${file.path}.downloading').create();
    expect(await service.getDownloadedFilePath(42, task.hash), isNull);
    await temp.delete();
    await file.writeAsBytes(_mp3.take(20).toList());
    expect(await service.getDownloadedFilePath(42, task.hash), isNull);
  });

  test('Downloads and saved works agree after a cold start and file truncation', () async {
    final task = _task('native', _done).copyWith(
      fileName: 'Disc/Track01.wav', totalBytes: 100, downloadedBytes: 100,
    );
    final file = await File('${downloads.path}/RJ000042/${task.fileName}').create(recursive: true);
    await file.writeAsBytes(List.filled(100, 1));
    await restore([task], ready: false);
    final dir = await service.getWorkDirectory(42, metadata: service.tasks.single.workMetadata);
    expect(dir.path, file.parent.parent.path);
    Future<List<dynamic>> scan() async {
      final scanner = OfflineLocalFileScanner(fileExists: service.offlineFileCheck(42, dir.path));
      return (await scanner.scan(fileTree: const [], workDirPath: dir.path)).files;
    }
    final row = (await scan()).single['children'].single;
    expect(row['localPath'], file.path);
    expect(await service.getDownloadedFilePath(42, task.hash), row['localPath']);
    expect((await libraryDownloads(service, service.tasks)).single.offline, isTrue);
    await file.writeAsBytes([1]);
    expect((await libraryDownloads(service, service.tasks)).single.offline, isFalse);
    expect(await service.getDownloadedFilePath(42, task.hash), isNull);
    expect(await scan(), isEmpty);
  });

  for (final path in ['a.mp3', './a.mp3']) {
    test('two sources claiming one local path ($path) cannot prove which track was saved', () async {
      final native = _task('a', _done);
      final other = _task('hentai_asmr:42:a', _done).copyWith(fileName: path);
      final file = await File('${downloads.path}/42/${native.fileName}').create(recursive: true);
      await file.writeAsBytes(_mp3);
      await restore([native, other], ready: false);
      expect(await service.getDownloadedFilePath(42, native.hash), isNull);
      expect(await service.getDownloadedFilePath(42, other.hash), isNull);
      expect(await service.offlineFileCheck(42, file.parent.path)(file.path), isFalse);
      expect((await libraryDownloads(service, service.tasks)).any((d) => d.offline), isFalse);
      expect(await file.readAsBytes(), _mp3);
    });
  }

  test('EroVoice rechecks completed byte length before local playback', () async {
    final task = _task(
      'ero_voice:42:rain',
      _done,
      url: _cdn,
    ).copyWith(fileName: 'EroVoice/rain.mp3', totalBytes: _mp3.length * 2);
    final file = await File('${downloads.path}/42/${task.fileName}').create(recursive: true);
    await file.writeAsBytes([..._mp3, ..._mp3]);
    await restore([task]);
    expect(await service.getDownloadedFilePath(42, task.hash), file.path);
    await file.writeAsBytes(_mp3);
    expect(await service.getDownloadedFilePath(42, task.hash), isNull);
  });

  for (final value in [
    '',
    '<html>Blocked</html>',
    '{"error":"expired"}',
    '#EXTM3U\nsong.mp3',
    'ID3 fake response',
    'not an archive',
  ]) {
    test(
      'EroVoice rejects disguised payload ${value.isEmpty ? "empty" : value.split("\n").first}',
      () async {
        network.bytes = utf8.encode(value);
        network.contentType = 'application/octet-stream';
        final archive = value == 'not an archive';
        final task = _task('ero_voice:42:a', _pending, url: _cdn);
        await restore([archive ? task.copyWith(fileName: 'test.zip') : task]);
        final failure = service.tasksStream.firstWhere((tasks) => tasks.single.status == _failed);
        network.release.complete();
        await failure.timeout(const Duration(seconds: 5));
        expect(await service.getDownloadedFilePath(42, task.hash), isNull);
      },
    );
  }

  test(
    'EroVoice restores pending, renews expired URLs on retry, and waits for manual Resume',
    () async {
      network.firstStatus = 403;
      network.bytes = _mp3;
      final old = _task('ero_voice:42:a', _pending, url: '$_cdn&sig=old');
      final paused = _task('ero_voice:42:b', _paused, url: 'https://cdn.test/b.mp3');
      final failed = service.tasksStream.firstWhere(
        (t) => t.isNotEmpty && t.first.status == _failed,
      );
      await restore([old, paused]);
      await failed.timeout(const Duration(seconds: 5));
      expect(network.requests.single.uri.queryParameters['sig'], 'old');
      Future<EnqueueResult> refresh(DownloadTask task, String url) => service.addTask(
        workId: task.workId,
        workTitle: 'Renamed',
        fileName: task.fileName,
        hash: task.hash,
        downloadUrl: url,
      );
      expect(await refresh(paused, '${paused.downloadUrl}?sig=updated'), EnqueueResult.paused);
      expect(await refresh(old, '$_cdn&sig=new'), EnqueueResult.retried);
      await finish(1);
      expect(network.requests.last.uri.queryParameters['sig'], 'new');
      expect(service.tasks.last.status, _paused);
      final done = service.tasksStream.firstWhere((t) => t.every((task) => task.status == _done));
      await service.resumeTasks([service.tasks.last.id]);
      await done.timeout(const Duration(seconds: 5));
      expect(network.requests.last.uri.queryParameters['sig'], 'updated');
      expect(network.requests, hasLength(3));
    },
  );

  for (final target in [
    'https://public.test/file.mp3',
    '$_host/file.mp3',
    'https://cdn.test/a.mp3?cookie=secret',
    'http://public.test/file.mp3',
  ]) {
    test('EroVoice rechecks redirect to $target without account headers', () async {
      await StorageService.setString('server_cookie', 'test=private-fixture');
      service.updateSession(host: _host, token: 'private-fixture');
      network.redirect = target;
      network.bytes = _mp3;
      final allowed = target == 'https://public.test/file.mp3';
      final finalState = service.tasksStream.firstWhere(
        (tasks) => tasks.isNotEmpty && tasks.single.status == (allowed ? _done : _failed),
      );
      await restore([_task('ero_voice:42:a', _pending, url: _cdn)], ready: false);
      network.release.complete();
      await finalState.timeout(const Duration(seconds: 5));
      expect(network.requests.length, allowed ? 2 : 1);
      for (final request in network.requests) {
        expect(request.followRedirects, isFalse);
        expect(
          request.headers.keys.map((k) => k.toLowerCase()),
          isNot(anyElement(isIn(['authorization', 'cookie']))),
        );
        expect(request.uri.toString(), isNot(contains('private-fixture')));
      }
    });
  }

  for (final redirect in [false, true]) {
    test(
      'Unified rejects ${redirect ? "an account redirect" : "a provider HTML response"}',
      () async {
        await restore([]);
        if (redirect) {
          network.redirect = '$_host/api/media/stream/a.mp3';
        } else {
          network.contentType = 'text/html; charset=utf-8';
        }
        const hash = 'hentai_asmr:RJ123456:0';
        final finished = service.tasksStream.firstWhere(
          (tasks) => tasks.any((t) => t.status == _failed || t.status == _done),
        );
        await service.addTask(
          workId: 42,
          workTitle: 'Example',
          fileName: 'HentaiASMR/a.mp3',
          downloadUrl: _cdn,
          hash: hash,
        );
        network.release.complete();
        expect((await finished.timeout(const Duration(seconds: 5))).single.status, _failed);
        expect(network.requests.single.uri.toString(), _cdn);
        expect(await service.getDownloadedFilePath(42, hash), isNull);
      },
    );
  }

  test('restored provider-local files stay offline until the actual file disappears', () async {
    const hash = 'ero_voice:BJ123456:0';
    final file = await File('${downloads.path}/-42/EroVoice/a.mp3').create(recursive: true);
    await file.writeAsBytes(_mp3);
    await restore([
      DownloadTask(
        id: 'local',
        workId: -42,
        workTitle: 'Example',
        fileName: 'EroVoice/a.mp3',
        hash: hash,
        downloadUrl: _cdn,
        createdAt: DateTime(2026),
        status: _done,
      ),
    ]);
    expect(await service.getDownloadedFilePath(-42, hash), file.path);
    await file.delete();
    await service.reloadMetadataFromDisk();
    expect(service.tasks, isEmpty);
    expect(network.requests, isEmpty);
  });

  test('HentaiASMR MP3 download sends the public referer only to its CDN', () async {
    network.redirect = 'https://public.test/file.mp3';
    await restore([_task('hentai_asmr:42:a', _pending,
        url: 'https://cdn.hentaiasmr.moe/mf/fixture/01.mp3')]);
    await finish(1);
    expect(network.requests, hasLength(2));
    expect(network.requests.first.headers['Referer'], 'https://hentaiasmr.moe/');
    expect(network.requests.last.headers['Referer'], isNull);
    for (final request in network.requests) {
      expect(request.followRedirects, isFalse);
      expect(request.headers.keys.map((k) => k.toLowerCase()),
          isNot(anyElement(isIn(['authorization', 'cookie']))));
    }
  });

  test('an extension URL cannot acquire credentials on a session switch', () async {
    await StorageService.setString('server_cookie', 'test=private-fixture');
    service.updateSession(host: 'https://cdn.test', token: 'session-fixture');
    await restore([_task('hentai_asmr:RJ123456:0', _pending, url: _cdn)], ready: false);
    expect(service.tasks.single.status, _pending);
    expect(network.requests, isEmpty);
    service.updateSession(host: _host, token: 'session-fixture');
    await finish(1);
    expect(network.requests.single.uri.toString(), _cdn);
    expect(
      network.requests.single.headers.keys.map((key) => key.toLowerCase()),
      isNot(contains('cookie')),
    );
  });

  Future<void> legacy(DownloadStatus status, {bool ready = true}) async {
    await StorageService.setString('server_cookie', 'test=private-fixture');
    await restore([_task('a', status, url: _legacy)], ready: false);
    if (ready) service.updateSession(host: _host, token: 'session-fixture');
    expect(service.tasks.single.status, status);
    expect(network.requests, isEmpty);
  }

  String savedUrl() =>
      (jsonDecode(StorageService.getString('download_tasks')!) as List).single['downloadUrl']
          as String;

  void expectCleanTransfer() {
    final request = network.requests.single;
    expect(request.uri.toString() == _cdn, isTrue);
    expect(request.headers.keys.map((k) => k.toLowerCase()), isNot(contains('cookie')));
    expect(request.headers.keys.map((k) => k.toLowerCase()), isNot(contains('authorization')));
    expect(savedUrl() == _cdn, isTrue);
    expect(service.tasks.single.id, '42:hash:a');
    expect(service.tasks.single.status, _done);
  }

  test('legacy pending CDN accepts a clean URL, persists it and transfers exactly once', () async {
    await legacy(_pending);
    expect(await selectUrl(_cdn), EnqueueResult.pending);
    expect(service.tasks.single.status, _running);
    expect(savedUrl() == _cdn, isTrue);
    await finish(1);
    expectCleanTransfer();
  });

  test(
    'legacy pending repair survives offline selection, concurrent requests and reconnect',
    () async {
      await legacy(_pending, ready: false);
      final results = await Future.wait([selectUrl(_cdn), selectUrl(_cdn)]);
      expect(results, [EnqueueResult.pending, EnqueueResult.pending]);
      expect(savedUrl() == _cdn, isTrue);
      expect(network.requests, isEmpty);
      service.updateSession(host: _host, token: 'session-fixture');
      expect(service.tasks.single.status, _running);
      expect(await selectUrl(_cdn), EnqueueResult.downloading);
      await finish(1);
      expectCleanTransfer();
    },
  );

  for (final batch in [false, true]) {
    test(
      'legacy paused repair waits for explicit ${batch ? 'batch' : 'individual'} Resume',
      () async {
        await legacy(_paused);
        expect(await selectUrl(_cdn), EnqueueResult.paused);
        expect(service.tasks.single.status, _paused);
        expect(savedUrl() == _cdn, isTrue);
        expect(network.requests, isEmpty);
        final id = service.tasks.single.id;
        if (batch) {
          await service.resumeTasks([id]);
        } else {
          await service.resumeTask(id);
        }
        expect(service.tasks.single.status, _running);
        await finish(1);
        expectCleanTransfer();
      },
    );
  }

  test('legacy failed retry uses a clean URL and counts only one reactivation', () async {
    await legacy(_failed);
    final results = await Future.wait([selectUrl(_cdn), selectUrl(_cdn)]);
    expect(results, unorderedEquals([EnqueueResult.retried, EnqueueResult.downloading]));
    expect(service.tasks.single.error, isNull);
    await finish(1);
    expectCleanTransfer();
  });

  for (final status in [_pending, _paused, _failed]) {
    test(
      'invalid and credential-bearing replacements cannot overwrite legacy ${status.name}',
      () async {
        await legacy(status);
        for (final url in [
          'file:///invalid',
          'https://user@cdn.test/path',
          '$_cdn&token=session-fixture',
          '$_cdn&token=legacy-fixture&token=',
          '$_cdn&%54oken=session-fixture',
          '$_cdn&access_token=session-fixture',
          '$_cdn&key=legacy-fixture',
          'https://cdn.test:99999/bad',
          'https://other.test/api/media/stream/a',
        ]) {
          final result = await selectUrl(url);
          expect(result.queued, isFalse);
          expect(
            result,
            isIn([EnqueueResult.unavailable, EnqueueResult.paused, EnqueueResult.pending]),
          );
          expect(savedUrl() == _legacy, isTrue);
          expect(service.tasks.single.status, status);
        }
        expect(network.requests, isEmpty);
      },
    );
  }

  test('legacy repair cannot cross a work or file identity', () async {
    await legacy(_pending, ready: false);
    await selectUrl(_cdn, workId: 43);
    await selectUrl(_cdn, hash: 'b');
    final original = service.tasks.singleWhere((task) => task.id == '42:hash:a');
    expect(original.downloadUrl == _legacy, isTrue);
    expect(original.status, _pending);
    expect(network.requests, isEmpty);
  });

  test('Resume cannot infer a public URL from credentials or another cached file', () async {
    await legacy(_paused);
    final id = service.tasks.single.id;
    await service.resumeTask(id);
    await CacheService.cacheWorkTracks(
      42,
      jsonEncode([
        {'hash': 'different', 'mediaStreamUrl': _cdn},
        {'hash': 'a', 'mediaStreamUrl': 'https://cdn.test/different.mp3'},
        {'hash': 'a', 'mediaStreamUrl': _legacy},
      ]),
    );
    await service.resumeTasks([id]);
    expect(service.tasks.single.status, _paused);
    expect(savedUrl() == _legacy, isTrue);
    expect(network.requests, isEmpty);
  });

  test('repair keeps the queue position and waits for a free transfer slot', () async {
    await restore([
      for (var i = 0; i < 20; i++) _task('$i', _pending),
      _task('a', _pending, url: _legacy),
      _task('last', _pending),
    ]);
    expect(await selectUrl(_cdn), EnqueueResult.pending);
    expect(service.tasks.where((t) => t.status == _running), hasLength(20));
    expect(service.tasks.skip(20).map((t) => t.hash), ['a', 'last']);
    final refill = service.tasksStream.firstWhere((tasks) => tasks[20].status == _running);
    await finish(22);
    expect((await refill).last.status, _pending);
    expect(network.requests.where((r) => r.uri.host == 'cdn.test'), hasLength(1));
  });

  test('a same-origin replacement can redirect to a CDN without forwarding credentials', () async {
    network.redirect = 'https://media.server.test/public/a.mp3';
    await legacy(_pending);
    expect(await selectUrl('$_host/api/media/stream/a'), EnqueueResult.pending);
    await finish(1);
    expect(network.requests, hasLength(2));
    final first = network.requests.first;
    expect(first.followRedirects, isFalse);
    expect(first.uri.queryParameters['token'] == 'session-fixture', isTrue);
    expect(first.headers.containsKey('Cookie'), isTrue);
    final last = network.requests.last;
    expect(last.uri.toString() == network.redirect, isTrue);
    expect(last.headers.containsKey('Cookie'), isFalse);
  });

  test('a redirect cannot send an account token to a different origin', () async {
    network.redirect = 'https://media.server.test/public/a.mp3?token=session-fixture';
    await legacy(_pending);
    final failed = service.tasksStream.firstWhere((tasks) => tasks.single.status == _failed);
    await selectUrl('$_host/api/media/stream/a');
    await failed.timeout(const Duration(seconds: 5));
    expect(network.requests.single.followRedirects, isFalse);
    expect(service.tasks.single.error?.contains('session-fixture'), isFalse);
  });

  test('restored transport errors cannot replay a private URL in Downloads', () async {
    await restore([
      _task('a', _failed, url: _legacy).copyWith(error: 'Request failed: $_legacy'),
      _task('b', _failed),
    ]);
    expect(service.tasks.first.error, isNull);
    expect(service.tasks.last.error, 'Previous failure');
    final saved = jsonDecode(StorageService.getString('download_tasks')!) as List;
    expect(saved.first['error'], isNull);
    expect(service.tasks.map((t) => t.status), [_failed, _failed]);
    expect(network.requests, isEmpty);
  });

  test('same-origin credentials stay on the server and out of transfer errors and logs', () async {
    network.echoUrlOnFailure = true;
    final failed = service.tasksStream.firstWhere((tasks) => tasks.single.status == _failed);
    await restore([
      _task('a', _pending, url: '$_host/api/media/stream/a?token=legacy-fixture'),
    ], ready: false);
    service.updateSession(host: _host, token: 'session-fixture');
    await failed.timeout(const Duration(seconds: 5));
    expect(network.requests.single.uri.queryParameters['token'] == 'session-fixture', isTrue);
    final diagnostic = '${service.tasks.single.error} ${LogService.instance.exportAsText()}';
    expect(
      diagnostic.contains('session-fixture') || diagnostic.contains('legacy-fixture'),
      isFalse,
    );
  });

  test('Make available offline retries a failed transfer exactly once', () async {
    await restore([_task('a', _failed, url: '$_host/obsolete')]);
    expect((await bulk(['a'])).queued, 1);
    expect(service.tasks.single.status, _running);
    expect(service.tasks.single.error, isNull);
    expect((await bulk(['a'])).queued, 0);
    await finish(1);
    expect(network.requests.single.uri.path, '/api/media/stream/a');
    expect(await File('${downloads.path}/42/a.mp3').readAsString(), 'audio');
  });

  test('paused files stay paused and are not available offline', () async {
    await restore([_task('a', _paused), _task('b', _paused)]);
    final result = await bulk(['a', 'b']);
    expect(service.tasks.map((t) => t.status), [_paused, _paused]);
    expect(result.queued, 0);
    expect(result.alreadyAvailable, 0);
    expect(result.paused, 2);
  });

  test('startup leaves only paused and failed tasks stopped', () async {
    await restore([_task('a', _paused), _task('b', _failed)]);
    expect(service.tasks.map((t) => t.status), [_paused, _failed]);
    expect(network.requests, isEmpty);
  });

  test('missing completed file is not counted as available', () async {
    final dir = await Directory('${downloads.path}/42').create();
    await File('${dir.path}/work_metadata.json').writeAsString('{}');
    final file = await File('${dir.path}/a.mp3').writeAsString('audio');
    await restore([_task('a', _done)]);
    expect((await bulk(['a'])).alreadyAvailable, 1);
    await file.delete();
    final result = await bulk(['a']);
    expect(result.alreadyAvailable, 0);
    expect(result.queued, 1);
    expect(service.tasks.single.status, _running);
  });

  test('cache hits copy real bytes without reporting new downloads', () async {
    await restore([]);
    await (await CacheService.prepareAudioCacheTempFile('audio')).writeAsString('audio');
    expect(await CacheService.finalizeAudioCacheFile('audio', expectedSize: 5), isTrue);
    final folder = await Directory('${root.path}/kikoeru_cache').create(recursive: true);
    await File('${folder.path}/42_resource_mp3').writeAsString('music');
    await (await StorageService.getPrefs()).setInt(
      'file_cache_meta_42_resource',
      DateTime.now().millisecondsSinceEpoch,
    );
    final result = await bulk(['audio', 'resource']);
    expect(result.queued, 0);
    expect(result.alreadyAvailable, 2);
    expect(await File('${downloads.path}/42/audio.mp3').readAsString(), 'audio');
    expect(await File('${downloads.path}/42/resource.mp3').readAsString(), 'music');
    expect(network.requests, isEmpty);
  });

  test('mixed and repeated selections do not count existing or duplicate files', () async {
    await restore([_task('a', _failed), _task('b', _paused), _task('c', _pending)]);
    final result = await bulk(['a', 'b', 'c', 'new', 'new', '  ']);
    expect(result.queued, 2);
    expect(result.alreadyAvailable, 0);
    expect(result.unavailable, 1);
    expect(result.active, 1);
    expect(result.paused, 1);
    expect(service.tasks.map((t) => t.status), [_running, _paused, _running, _running]);
    await finish(3);
    expect(
      network.requests.map((r) => r.uri.pathSegments.last),
      unorderedEquals(['a', 'c', 'new']),
    );
  });

  test('no URL, unsafe URL, blank and missing hashes cannot enqueue', () async {
    await restore([]);
    final result = await OfflinePackageService.instance.makeAvailableOffline(
      work: _work.copyWith(
        children: [
          const AudioFile(title: 'missing', type: 'file', hash: 'x'),
          const AudioFile(title: 'bad', type: 'file', hash: 'y', mediaDownloadUrl: 'file:///bad'),
          const AudioFile(title: 'missing hash', type: 'file'),
          _file(' '),
        ],
      ),
      host: '',
      token: '',
      coverUrl: '',
    );
    expect(result.unavailable, 4);
    expect(result.queued, 0);
    expect(service.tasks, isEmpty);
  });

  test('selection reports existing pending and downloading without requeue', () async {
    await restore([_task('a', _pending)], ready: false);
    expect((await bulk(['a'])).results, [EnqueueResult.pending]);
    service.updateSession(host: _host);
    expect((await bulk(['a'])).results, [EnqueueResult.downloading]);
    await finish(1);
    expect(network.requests, hasLength(1));
  });

  test('explicit selection repairs an empty legacy URL without counting a new task', () async {
    await restore([_task('a', _pending, url: '')]);
    expect(service.tasks.single.status, _pending);
    final result = await bulk(['a']);
    expect(result.active, 1);
    expect(result.queued, 0);
    await finish(1);
    expect(network.requests.single.uri.path, '/api/media/stream/a');
  });

  test('simultaneous requests report only one new download', () async {
    await restore([]);
    final both = await Future.wait([
      bulk(['a']),
      bulk(['a']),
    ]);
    expect(both.map((r) => r.queued), unorderedEquals([0, 1]));
    expect(service.tasks.single.status, _running);
    await finish(1);
    expect(network.requests, hasLength(1));
  });

  test('only pending on cold start runs without another action', () async {
    await restore([_task('a', _pending)]);
    expect(service.tasks.single.status, _running);
    await finish(1);
    expect(network.requests, hasLength(1));
  });

  test(
    'a full interrupted batch pauses its 20 active transfers and starts the last five',
    () async {
      await restore([for (var i = 0; i < 25; i++) _task('$i', i < 20 ? _running : _pending)]);
      await finish(5);
      expect(service.tasks.take(20).every((t) => t.status == _paused), isTrue);
      expect(
        network.requests.map((r) => r.uri.pathSegments.last),
        unorderedEquals(['20', '21', '22', '23', '24']),
      );
      final saved = jsonDecode(StorageService.getString('download_tasks')!) as List;
      expect(saved.take(20).every((t) => t['status'] == 'paused'), isTrue);
    },
  );

  test('explicit Resume reactivates selected paused and failed jobs, once', () async {
    await restore([_task('a', _paused), _task('b', _failed), _task('c', _failed)]);
    final ids = service.tasks.take(2).map((task) => task.id);
    await Future.wait([service.resumeTasks(ids), service.resumeTasks(ids)]);
    expect(service.tasks.map((t) => t.status), [_running, _running, _failed]);
    expect(service.tasks[1].error, isNull);
    await finish(2);
    expect(network.requests, hasLength(2));
  });

  test('restored media links use the correct origin and do not leak session credentials', () async {
    await StorageService.setString('server_cookie', 'test=cookie');
    await restore([
      _task('a', _pending, url: '/api/media/stream/a'),
      _task('c', _pending, url: 'https://cdn.test/public/c'),
    ], ready: false);
    service.updateSession(host: _host, token: 'fresh');
    await finish(2);
    final local = network.requests.singleWhere((r) => r.uri.host == 'server.test');
    final remote = network.requests.singleWhere((r) => r.uri.host == 'cdn.test');
    expect(local.uri.queryParameters['token'], 'fresh');
    expect(local.headers['Cookie'], 'test=cookie');
    expect(remote.uri.queryParameters, isEmpty);
    expect(remote.headers['Cookie'], isNull);
  });

  test('25 restored tasks fill 20 slots in order, preserving stopped tasks', () async {
    await restore([
      _task('old', _running),
      _task('pause', _paused),
      _task('fail', _failed),
      for (var i = 0; i < 22; i++) _task('$i', _pending),
    ]);
    expect(service.tasks.map((t) => t.status), [
      _paused,
      _paused,
      _failed,
      ...List.filled(20, _running),
      _pending,
      _pending,
    ]);
    expect(service.tasks.where((t) => t.status == _running).map((t) => t.hash), [
      for (var i = 0; i < 20; i++) '$i',
    ]);
    await finish(22);
    expect(
      network.requests.map((r) => r.uri.pathSegments.last),
      unorderedEquals([for (var i = 0; i < 22; i++) '$i']),
    );
    expect(service.tasks.take(3).map((t) => t.status), [_paused, _paused, _failed]);
  });

  test('overlapping and repeated startup do not pause or duplicate live jobs', () async {
    await StorageService.setString('download_tasks', jsonEncode([_task('a', _pending)]));
    service.updateSession(host: _host);
    await Future.wait([service.initialize(), service.initialize()]);
    await service.initialize();
    expect(service.tasks.single.status, _running);
    await finish(1);
    expect(network.requests, hasLength(1));
  });

  test('missing session keeps private work pending until the original server is ready', () async {
    await restore([_task('a', _pending, url: '$_host/api/media/stream/a?token=old')], ready: false);
    expect(service.tasks.single.status, _pending);
    expect(network.requests, isEmpty);
    service.updateSession(host: _host);
    expect(service.tasks.single.status, _pending);
    service.updateSession(host: 'https://other.test', token: 'fresh');
    await service.resumeTask(service.tasks.single.id);
    expect(service.tasks.single.status, _pending);
    service.updateSession(host: _host, token: 'fresh');
    expect(service.tasks.single.status, _running);
    await finish(1);
    expect(network.requests.single.uri.queryParameters['token'], 'fresh');
  });

  test('restored API jobs wait for the matching server and recover after a 503', () async {
    network.firstStatus = 503;
    await restore([_task('a', _pending)], ready: false);
    service.updateSession(host: 'https://other.test');
    expect(service.tasks.single.status, _pending);
    final deferred = service.tasksStream.firstWhere(
      (tasks) => network.requests.isNotEmpty && tasks.single.status == _pending,
    );
    service.updateSession(host: _host);
    await deferred.timeout(const Duration(seconds: 5));
    expect(network.requests, hasLength(1));
    service.updateSession(host: _host);
    await finish(1);
    expect(network.requests, hasLength(2));
  });

  test('restoration waits for token validation, not cached credentials', () async {
    await restore([_task('a', _pending)], ready: false);
    await StorageService.setString('server_host', _host);
    await StorageService.setString('auth_token', 'restoring');
    final api = _Api([]);
    final auth = AuthNotifier(api);
    addTearDown(auth.dispose);
    auth.addListener((state) => service.updateSession(host: state.readyHost, token: state.token));
    expect(service.tasks.single.status, _pending);
    final running = service.tasksStream.firstWhere((tasks) => tasks.single.status == _running);
    api.userInfo.complete({'name': 'Test', 'loggedIn': true});
    await running.timeout(const Duration(seconds: 5));
    await finish(1);
    expect(network.requests.single.uri.queryParameters['token'], 'restoring');
    expect(const AuthState().readyHost, isNotEmpty);
  });

  for (final action in ['Resume', 'Resume selected', 'network available']) {
    test('$action wakes a deferred transfer without starting unselected tasks', () async {
      network.offline = true;
      final pending = service.tasksStream.firstWhere(
        (tasks) => network.requests.isNotEmpty && tasks.first.status == _pending,
      );
      await restore([_task('a', _pending), _task('b', _paused), _task('c', _failed)]);
      await pending.timeout(const Duration(seconds: 5));
      network.offline = false;
      if (action == 'Resume') {
        await service.resumeTask(service.tasks.first.id);
      } else if (action == 'Resume selected') {
        await service.resumeTasks([service.tasks.first.id]);
      } else {
        service.updateSession(host: null);
        service.updateSession(host: _host);
      }
      await finish(1);
      expect(network.requests, hasLength(2));
      expect(service.tasks.map((t) => t.status), [_done, _paused, _failed]);
    });
  }

  test('a rejected startup token waits for a new session; a real 404 fails', () async {
    network.firstStatus = 401;
    final deferred = service.tasksStream.firstWhere(
      (tasks) => network.requests.isNotEmpty && tasks.single.status == _pending,
    );
    await restore([_task('a', _pending)]);
    await deferred.timeout(const Duration(seconds: 5));
    service.updateSession(host: _host, token: 'valid');
    await finish(1);
    expect(network.requests.last.uri.queryParameters['token'], 'valid');
    network.requests.clear();
    network.firstStatus = 404;
    final failed = service.tasksStream.firstWhere((tasks) => tasks.last.status == _failed);
    await bulk(['b']);
    await failed.timeout(const Duration(seconds: 5));
    expect(network.requests, hasLength(1));
  });

  testWidgets('Downloads shows restored states and allows resuming a pending file', (tester) async {
    await tester.runAsync(() async {
      network.offline = true;
      final deferred = service.tasksStream.firstWhere(
        (tasks) => network.requests.isNotEmpty && tasks.first.status == _pending,
      );
      await restore([
        _task('a', _pending),
        _task('b', _running),
        _task('c', _paused),
        _task('d', _failed),
      ]);
      await deferred.timeout(const Duration(seconds: 5));
    });
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          localizationsDelegates: S.localizationsDelegates,
          supportedLocales: S.supportedLocales,
          home: DownloadsScreen(),
        ),
      ),
    );
    await tester.tap(find.text(_work.title));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.pause_circle), findsNWidgets(2));
    expect(find.byIcon(Icons.error), findsOneWidget);
    expect(find.byIcon(Icons.schedule), findsOneWidget);
    expect(find.byIcon(Icons.play_arrow), findsNWidgets(4));
    await tester.runAsync(() async {
      network.offline = false;
      await tester.tap(find.byIcon(Icons.play_arrow).first);
      await finish(1);
    });
    await tester.pumpAndSettle();
    expect(network.requests, hasLength(2));
    expect(find.text('a.mp3'), findsNothing);
    expect(find.byIcon(Icons.pause_circle), findsNWidgets(2));
    expect(find.byIcon(Icons.error), findsOneWidget);
  });

  testWidgets('Downloads Resume uses a matching clean track for a legacy paused CDN file', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await legacy(_paused);
      await CacheService.cacheWorkTracks(
        42,
        jsonEncode([
          {
            'type': 'folder',
            'children': [
              {'type': 'audio', 'hash': 'other', 'mediaStreamUrl': 'https://cdn.test/other'},
              {'type': 'audio', 'hash': 'a', 'mediaStreamUrl': _cdn},
            ],
          },
        ]),
      );
    });
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          localizationsDelegates: S.localizationsDelegates,
          supportedLocales: S.supportedLocales,
          home: DownloadsScreen(),
        ),
      ),
    );
    await tester.tap(find.text(_work.title));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      final running = service.tasksStream.firstWhere((tasks) => tasks.single.status == _running);
      await tester.tap(find.byIcon(Icons.play_arrow));
      await running.timeout(const Duration(seconds: 5));
      await finish(1);
    });
    await tester.pumpAndSettle();
    expectCleanTransfer();
  });

  Future<void> show(WidgetTester tester, List<AudioFile> files, {bool manual = false}) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authProvider.overrideWith((ref) => _Auth(manual ? _host : '')),
          kikoeruApiServiceProvider.overrideWithValue(_Api(files)),
          currentTrackProvider.overrideWith((ref) => Stream.value(null)),
        ],
        child: MaterialApp(
          localizationsDelegates: S.localizationsDelegates,
          supportedLocales: S.supportedLocales,
          home: manual
              ? Scaffold(
                  body: Builder(
                    builder: (context) => TextButton(
                      onPressed: () => showDialog<void>(
                        context: context,
                        builder: (_) => Dialog(
                          child: FileSelectionDialog(work: _work.copyWith(children: files)),
                        ),
                      ),
                      child: const Text('Select'),
                    ),
                  ),
                )
              : const WorkDetailScreen(work: _work),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(manual ? find.text('Select') : find.byTooltip('Download & offline'));
    await tester.pumpAndSettle();
    if (!manual) {
      await tester.tap(find.text('Make available offline'));
      await tester.pumpAndSettle();
    }
  }

  testWidgets('manual file selection retries the failed file only', (tester) async {
    await tester.runAsync(() => restore([_task('a', _failed), _task('b', _failed)]));
    await show(tester, [_file('a'), _file('b')], manual: true);
    await tester.tap(find.text('a.mp3'));
    await tester.pump();
    await tester.runAsync(() async {
      final completed = service.tasksStream.firstWhere((tasks) => tasks.first.status == _done);
      network.release.complete();
      await tester.tap(find.text('Download (1)'));
      await completed.timeout(const Duration(seconds: 5));
    });
    await tester.pumpAndSettle();
    expect(service.tasks.map((t) => t.status), [_done, _failed]);
    expect(network.requests.single.uri.pathSegments.last, 'a');
    expect(find.textContaining('Added to queue: 1'), findsOneWidget);
  });

  testWidgets('manual picker explains paused files and disables missing hashes', (tester) async {
    await tester.runAsync(() => restore([_task('a', _paused)]));
    await show(tester, [_file('a'), _file('')], manual: true);
    expect(find.textContaining('Resume in Downloads'), findsOneWidget);
    await tester.tap(find.text('.mp3'));
    await tester.pump();
    expect(find.text('Download (0)'), findsOneWidget);
    expect(service.tasks.single.status, _paused);
  });

  testWidgets(
    'manual picker lets the user refresh a blocked pending URL without claiming a new job',
    (tester) async {
      await tester.runAsync(() => legacy(_pending));
      await show(tester, [
        const AudioFile(type: 'file', title: 'a.mp3', hash: 'a', mediaDownloadUrl: _cdn),
      ], manual: true);
      await tester.tap(find.text('a.mp3'));
      await tester.pump();
      expect(find.text('Download (1)'), findsOneWidget);
      await tester.runAsync(() async {
        final completed = service.tasksStream.firstWhere((tasks) => tasks.single.status == _done);
        network.release.complete();
        await tester.tap(find.text('Download (1)'));
        await completed.timeout(const Duration(seconds: 5));
      });
      await tester.pumpAndSettle();
      expectCleanTransfer();
      expect(find.textContaining('Already queued or downloading: 1'), findsOneWidget);
      expect(find.textContaining('Added to queue'), findsNothing);
      expect(find.textContaining('legacy-fixture'), findsNothing);
    },
  );

  testWidgets('manual feedback reflects a new pause, a cache hit and one retry', (tester) async {
    await tester.runAsync(() async {
      await restore([_task('retry', _failed)], ready: false);
      await (await CacheService.prepareAudioCacheTempFile('cached')).writeAsString('audio');
      expect(await CacheService.finalizeAudioCacheFile('cached', expectedSize: 5), isTrue);
    });
    await show(tester, [_file('a'), _file('cached'), _file('retry')], manual: true);
    for (final name in ['a', 'cached', 'retry']) {
      await tester.tap(find.text('$name.mp3'));
      await tester.pump();
    }
    await tester.runAsync(() async {
      await bulk(['a']);
      await service.pauseTask(service.tasks.last.id);
      service.updateSession(host: _host);
      final completed = service.tasksStream.firstWhere((tasks) => tasks.first.status == _done);
      network.release.complete();
      await tester.tap(find.text('Download (3)'));
      await completed.timeout(const Duration(seconds: 5));
    });
    await tester.pumpAndSettle();
    expect(network.requests.single.uri.pathSegments.last, 'retry');
    expect(find.textContaining('Added to queue: 1'), findsOneWidget);
    expect(find.textContaining('Available offline: 1'), findsOneWidget);
    expect(find.textContaining('Paused: 1. Resume in Downloads'), findsOneWidget);
    expect(service.tasks.map((t) => t.status), [_done, _paused, _done]);
  });

  testWidgets('Detail separates existing, paused and unavailable files in a mixed work', (
    tester,
  ) async {
    await tester.runAsync(() => restore([_task('a', _pending), _task('b', _paused)], ready: false));
    await show(tester, [_file('a'), _file('b'), _file('')]);
    expect(find.textContaining('Already queued or downloading: 1'), findsOneWidget);
    expect(find.textContaining('Paused: 1. Resume in Downloads'), findsOneWidget);
    expect(find.textContaining('Unavailable: 1'), findsOneWidget);
    expect(find.textContaining('Added to queue'), findsNothing);
  });

  for (final kind in ['empty', 'unavailable', 'paused']) {
    testWidgets('Detail: $kind does not claim offline success', (tester) async {
      await tester.runAsync(() => restore([if (kind == 'paused') _task('a', _paused)]));
      await show(tester, [if (kind != 'empty') _file(kind == 'paused' ? 'a' : '')]);
      expect(find.byType(SnackBar), findsOneWidget);
      expect(find.textContaining('being prepared'), findsNothing);
      expect(
        find.textContaining(
          kind == 'paused' ? 'Resume in Downloads' : 'No files available to download',
        ),
        findsOneWidget,
      );
      expect(network.requests, isEmpty);
    });
  }
}
