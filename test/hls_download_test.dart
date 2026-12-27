import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:kikoeru_flutter/l10n/app_localizations.dart';
import 'package:kikoeru_flutter/src/models/download_task.dart';
import 'package:kikoeru_flutter/src/models/work.dart';
import 'package:kikoeru_flutter/src/services/download_chapters.dart';
import 'package:kikoeru_flutter/src/services/download_path_service.dart';
import 'package:kikoeru_flutter/src/services/download_service.dart';
import 'package:kikoeru_flutter/src/services/hls_transfer.dart';
import 'package:kikoeru_flutter/src/services/source_subtitle_service.dart';
import 'package:kikoeru_flutter/src/services/storage_service.dart';
import 'package:kikoeru_flutter/src/services/vpn_route.dart';
import 'package:kikoeru_flutter/src/sources/japanese_asmr_source_adapter.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_models.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_registry.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_service.dart';
import 'package:kikoeru_flutter/src/widgets/hls_action.dart';
import 'package:kikoeru_flutter/src/widgets/unified_resource_files.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'fixtures/detail_pages.dart';

const vod = '''#EXTM3U
#EXT-X-MEDIA-SEQUENCE:4
#EXTINF:2,
one.ts?ticket=old
#EXTINF:3,
two.ts?ticket=old
#EXT-X-ENDLIST''';
const master = '''#EXTM3U
#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="s",URI="text.m3u8"
#EXT-X-STREAM-INF:BANDWIDTH=96000,SUBTITLES="s"
low.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=192000,SUBTITLES="s"
high.m3u8''';
const vtt = 'WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nRain\n';
const work = Work(id: 123456, title: 'Rain / :? story', name: 'Studio A', description: 'Evening');
final segment = Uint8List(376)
  ..[0] = 71
  ..[188] = 71;

class Fixture implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  final files = <String, Object>{
    '/main.m3u8': vod,
    '/low.m3u8': vod,
    '/high.m3u8': vod,
    '/one.ts': segment,
    '/two.ts': segment,
    '/text.m3u8': '#EXTM3U\n#EXTINF:5,\ncaption.vtt\n#EXT-X-ENDLIST',
    '/caption.vtt': vtt,
  };
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final value = files[options.uri.path];
    if (value is int) return ResponseBody.fromString('do not log this', value);
    if (value is String) return ResponseBody.fromString(value, 200);
    return ResponseBody.fromBytes(value as List<int>, 200);
  }

  @override
  void close({bool force = false}) {}
}

Future<HlsMedia> japanese({bool full = false}) async {
  final page = full ? japanesePage.replaceFirst(RegExp('<table>.*?</table>', dotAll: true), '') : japanesePage;
  final adapter = JapaneseAsmrSourceAdapter(dio: fixtureClient(page));
  final files = await adapter.loadTracks(japaneseRef);
  final service = UnifiedSourceService(adapters: [adapter], registry: UnifiedSourceRegistry.instance);
  final tracks = service.buildAudioTracks(
    work: work,
    host: '',
    token: '',
    resolved: ResolvedSourceTracks(source: japaneseRef, files: files, usedFallback: false),
  );
  final resolved = ResolvedSourceTracks(source: japaneseRef, files: files, tracks: tracks, usedFallback: false);
  final ui = UnifiedFiles(resolved, work, DownloadService.instance, '');
  expect(ui.downloads, isEmpty);
  expect(ui.hls.length, 1);
  expect(ui.taskHash(tracks.first.hash), ui.hls.values.single.hash);
  return ui.hls.values.single;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Fixture network;
  late Directory root;
  late File partial;
  late HlsSession client;
  late DownloadService queue;
  final saved = <HlsProgress>[];
  HlsSession open({Future<bool> Function()? allowNetwork}) => HlsSession(
    UnifiedSourceKind.japaneseAsmr,
    Uri.parse('https://v.weeab0o.xyz/main.m3u8?token=temporary'),
    const {'Referer': 'https://japaneseasmr.com/123456/?secret=1', 'Cookie': 'session=temporary'},
    CancelToken(),
    client: Dio()..httpClientAdapter = network,
    allowNetwork: allowNetwork,
  );
  Future<void> run(HlsPlaylist media, {int free = 1 << 32, bool pause = false}) => transferHls(
    session: client,
    media: media,
    partial: partial,
    done: saved.lastOrNull?.done ?? 0,
    bytes: saved.lastOrNull?.bytes ?? 0,
    signature: saved.lastOrNull?.signature,
    free: () async => free,
    checkpoint: (progress) async {
      saved.add(progress);
      if (pause) client.cancel.cancel();
    },
  );
  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('hls-tests');
    Hive.init(root.path);
    SharedPreferences.setMockInitialValues({});
    await StorageService.init();
  });
  setUp(() async {
    saved.clear();
    VpnRoute.blocked = false;
    network = Fixture();
    client = open();
    partial = File('${(await root.createTemp()).path}/partial');
    await (await StorageService.getPrefs()).clear();
    await StorageService.setString('custom_download_path', partial.parent.path);
    queue = DownloadService.resetForTesting(network);
  });
  tearDown(() async {
    client.close();
    VpnRoute.blocked = false;
    await queue.dispose();
  });
  tearDownAll(() async {
    await Hive.close();
    await root.delete(recursive: true);
  });

  test('VOD uses scoped headers, sequential writes, segment counts and measured estimates', () async {
    final media = (await client.load()).single;
    await run(media);
    expect(network.requests.map((r) => r.uri.path), ['/main.m3u8', '/one.ts', '/two.ts']);
    for (final request in network.requests) {
      expect(request.headers['Referer'], japaneseRef.detailUrl);
      expect(request.headers['Cookie'], 'session=temporary');
      expect(request.followRedirects, isFalse);
    }
    expect(saved.first.count, 2);
    expect(saved.first.estimate, 940);
    expect(saved.last.estimate, 752);
    expect(await partial.readAsBytes(), [...segment, ...segment]);
  });

  test('multibitrate only offers working variants and follows a subtitle playlist', () async {
    network.files['/main.m3u8'] = master;
    final choices = await client.load(probe: true);
    expect(choices.map((p) => p.rate), [96000, 192000]);
    expect(choices.last.estimate(0, 0), 120000);
    expect(await client.subtitles(choices.first.subtitles!), contains('Rain'));
    network.files['/low.m3u8'] = 403;
    expect((await client.load(probe: true)).single.rate, 192000);
  });

  for (final status in [403, 503]) {
    test('segment $status retains committed bytes across signed URL refresh', () async {
      network.files['/two.ts'] = status;
      await expectLater(
        run((await client.load()).single),
        throwsA(status == 403 ? HlsFailure.expired : HlsFailure.network),
      );
      expect(saved.single.done, 1);
      network.files['/two.ts'] = segment;
      network.files['/main.m3u8'] = vod.replaceAll('old', 'renewed');
      client.close();
      client = open();
      await run((await client.load()).single);
      expect(network.requests.where((r) => r.uri.path == '/one.ts').length, 1);
      expect(network.requests.last.uri.query, 'ticket=renewed');
      expect(await partial.length(), segment.length * 2);
    });
  }
  test('pause and restart discard an uncommitted tail and reject a changed timeline', () async {
    final media = (await client.load()).single;
    await expectLater(run(media, pause: true), throwsA(HlsFailure.route));
    await partial.writeAsBytes([1, 2, 3], mode: FileMode.append);
    client.close();
    client = open();
    network.files['/main.m3u8'] = vod.replaceFirst('2,', '3,');
    await expectLater(run((await client.load()).single), throwsA(HlsFailure.changed));
    await run(media);
    expect(await partial.readAsBytes(), [...segment, ...segment]);
    expect(saved.map((p) => p.done), [1, 2]);
  });
  test('storage preflight and revoked VPN fail before the first segment', () async {
    final media = (await client.load()).single;
    await expectLater(run(media, free: 0), throwsA(HlsFailure.space));
    VpnRoute.close();
    VpnRoute.blocked = false;
    await expectLater(run(media), throwsA(HlsFailure.route));
    expect(network.requests.length, 1);
    expect(await partial.exists(), isFalse);
  });
  test('denies foreign origins, unsupported DRM and invalid media without exposing a URL', () async {
    network.files['/main.m3u8'] = vod.replaceFirst('one.ts', 'https://example.com/audio');
    await expectLater(client.load(probe: true), throwsA(HlsFailure.origin));
    network.files['/main.m3u8'] = vod.replaceFirst('#EXTINF', '#EXT-X-KEY:METHOD=SAMPLE-AES\n#EXTINF');
    await expectLater(client.load(probe: true), throwsA(HlsFailure.encryption));
    network.files['/main.m3u8'] = vod;
    network.files['/one.ts'] = '<html>login</html>';
    await expectLater(client.load(probe: true), throwsA(HlsFailure.corrupt));
    expect(network.requests.every((r) => r.uri.host == 'v.weeab0o.xyz'), isTrue);
    expect(() => checkHlsDuration(3, 5000), throwsA(HlsFailure.corrupt));
    checkHlsDuration(4.99, 5000);
  });
  test('encrypted media cannot silently become a clear download when a key is denied', () async {
    network.files['/main.m3u8'] = vod.replaceFirst('#EXTINF', '#EXT-X-KEY:METHOD=AES-128,URI="key"\n#EXTINF');
    network.files['/key'] = 403;
    await expectLater(client.load(probe: true), throwsA(HlsFailure.expired));
    expect(network.requests.last.uri.path, '/key');
    expect(await partial.exists(), isFalse);
  });
  for (final full in [true, false]) {
    test(
      'JapaneseASMR ${full ? "full audio" : "virtual chapters"} restores one safe local file and captions',
      () async {
        final media = await japanese(full: full);
        final task = media
            .task((await client.load()).single, true)
            .copyWith(status: DownloadStatus.completed, downloadUrl: 'https://invalid/temporary');
        expect(task.fileName, contains('RJ123456'));
        expect(task.fileName.split('/'), hasLength(2));
        final json = jsonEncode(task);
        expect(json, isNot(contains(RegExp('temporary|weeab0o|ticket|Referer|Cookie|m3u8'))));
        final restored = DownloadTask.fromJson(jsonDecode(json));
        expect(restored.workMetadata?['name'], 'Studio A');
        final path = p.join(partial.parent.path, task.fileName);
        await File(p.setExtension(path, '.vtt')).create(recursive: true);
        await File(p.setExtension(path, '.vtt')).writeAsString(vtt);
        final tracks = localChapters(restored, path);
        expect(tracks.length, full ? 1 : 3);
        expect(tracks.map((t) => t.url).toSet(), {'file://$path'});
        expect(tracks.map((t) => t.sourceTrackId), media.tracks.map((t) => t.sourceTrackId));
        expect(tracks.last.isSegmented, !full);
        if (!full) expect(tracks.last.segmentStart.inSeconds, 480);
        expect((await SourceSubtitleService().load(tracks.first))?.lyrics, isNotEmpty);
      },
    );
  }
  test('Wi-Fi loss prevents the next segment and preserves the last checkpoint', () async {
    client.close();
    client = open(allowNetwork: () async => saved.isEmpty);
    final media = (await client.load()).single;
    await expectLater(run(media), throwsA(HlsFailure.wifi));
    expect(saved.single.done, 1);
    expect(network.requests.last.uri.path, '/one.ts');
    client.close();
    client = open(allowNetwork: () async => true);
    await run(media);
    expect(network.requests.where((r) => r.uri.path == '/one.ts'), hasLength(1));
  });
  test('process restart restores segment counts; cancel deletes only temporary files', () async {
    final task = (await japanese()).task((await client.load()).single, false);
    final interrupted = task.copyWith(
      status: DownloadStatus.downloading,
      downloadedBytes: 376,
      hls: {...task.hls!, 'done': 1},
    );
    await StorageService.setString('download_tasks', jsonEncode([interrupted]));
    final path = p.join(partial.parent.path, '123456', task.fileName);
    final temp = File('$path.hls.downloading');
    await temp.create(recursive: true);
    await temp.writeAsBytes(segment);
    final keep = await File('$path.txt').writeAsString('keep');
    await queue.initialize();
    final restored = queue.tasks.singleWhere((t) => t.isHls);
    expect(restored.progress, .5);
    expect(restored.status, DownloadStatus.pending);
    await queue.pauseTask(task.id);
    await queue.hls.cancel(task);
    expect(await temp.exists(), isFalse);
    expect(await keep.readAsString(), 'keep');
  });
  test('a repair cannot overwrite an intervening edit; cancellation restores the old record', () async {
    final task = (await japanese()).task((await client.load()).single, false);
    final prior = task.copyWith(status: DownloadStatus.completed, hls: {...task.hls!, 'digest': 'original'});
    final repair = task.copyWith(
      status: DownloadStatus.paused,
      hls: {...task.hls!, 'prior': prior.toJson(), 'replace': hlsDigest('damaged')},
    );
    final file = File(p.join(partial.parent.path, '123456', task.fileName));
    await file.create(recursive: true);
    await file.writeAsString('intervening edit');
    await StorageService.setString('download_tasks', jsonEncode([repair]));
    await queue.initialize();
    final mux = await File('${file.path}.mux.downloading').writeAsString('replacement');
    await expectLater(queue.hls.publish(mux, file, repair, () {}), throwsA(HlsFailure.storage));
    await queue.hls.cancel(repair);
    expect(await file.readAsString(), 'intervening edit');
    expect(await mux.exists(), isFalse);
    expect(queue.tasks.singleWhere((t) => t.isHls).hls?['digest'], 'original');
    await file.writeAsString('damaged');
    await mux.writeAsString('replacement');
    await queue.hls.publish(mux, file, repair, () {});
    expect(await file.readAsString(), 'replacement');
  });
  test(
    'completed audio survives stale cancellation and a folder move; same-size corruption is rejected',
    () async {
      final task = (await japanese()).task((await client.load()).single, false);
      final completed = task.copyWith(
        status: DownloadStatus.completed,
        totalBytes: segment.length,
        hls: {...task.hls!, 'digest': sha256.convert(segment).toString()},
      );
      await StorageService.setString('download_tasks', jsonEncode([completed]));
      final path = p.join(partial.parent.path, '123456', task.fileName);
      await File(path).create(recursive: true);
      await File(path).writeAsBytes(segment);
      await queue.initialize();
      await queue.hls.cancel(task);
      expect(await queue.getDownloadedFilePath(123456, task.hash), path);
      final moved = await root.createTemp();
      expect((await DownloadPathService.setCustomPath(moved.path)).success, isTrue);
      await queue.reloadMetadataFromDisk();
      final file = File(p.join(moved.path, '123456', task.fileName));
      expect(await queue.getDownloadedFilePath(123456, task.hash), file.path);
      await file.writeAsBytes(Uint8List(segment.length));
      await file.setLastModified(DateTime(2020));
      expect(await queue.getDownloadedFilePath(123456, task.hash), isNull);
    },
  );
  testWidgets('no action until a segment succeeds; failed probe has a useful retry', (tester) async {
    final media = await tester.runAsync(() => japanese(full: true));
    final gate = Completer<List<HlsPlaylist>>();
    var calls = 0;
    final options = await tester.runAsync(() => client.load(probe: true));
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: S.localizationsDelegates,
        supportedLocales: S.supportedLocales,
        home: Scaffold(
          body: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(2)),
            child: SizedBox(
              width: 280,
              child: HlsAction(
                media: media!,
                queue: queue,
                available: false,
                probe: (_) async => ++calls == 1 ? gate.future : options!,
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.byIcon(Icons.download_outlined), findsNothing);
    gate.completeError(HlsFailure.expired);
    await tester.pumpAndSettle();
    expect(find.textContaining('expired'), findsOneWidget);
    expect(find.byIcon(Icons.download_outlined), findsNothing);
    await tester.tap(find.byType(TextButton));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.download_outlined), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
