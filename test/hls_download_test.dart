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
  final finished = <String>[];
  int active = 0, peak = 0;
  int Function(String)? delay;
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
    final path = options.uri.path;
    if (path.endsWith('.ts')) {
      active++;
      if (active > peak) peak = active;
      if (delay != null) {
        await Future.any([Future<void>.delayed(Duration(milliseconds: delay!(path))), ?cancelFuture]);
      }
      active--;
      finished.add(path);
    }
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
  HlsSession open({Future<bool> Function()? allowNetwork, int limit = 0}) => HlsSession(
    UnifiedSourceKind.japaneseAsmr,
    Uri.parse('https://v.weeab0o.xyz/main.m3u8?token=temporary'),
    const {'Referer': 'https://japaneseasmr.com/123456/?secret=1', 'Cookie': 'session=temporary'},
    CancelToken(),
    client: Dio()..httpClientAdapter = network,
    allowNetwork: allowNetwork,
    bytesPerSecond: limit,
  );
  Future<void> run(HlsPlaylist media, {int free = 1 << 32, bool pause = false, HlsSpeed? mode}) => transferHls(
    session: client,
    mode: mode ?? queue.hls.mode,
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
  Future<HlsPlaylist> fixture(int count) async {
    final lines = ['#EXTM3U'];
    for (var i = 0; i < count; i++) {
      lines.addAll(['#EXTINF:2,', '$i.ts?ticket=old']);
      network.files['/$i.ts'] = Uint8List.fromList(segment)..[12] = i;
    }
    network.files['/main.m3u8'] = [...lines, '#EXT-X-ENDLIST'].join('\n');
    return (await client.load()).single;
  }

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
    expect(network.requests.map((r) => r.uri.path), unorderedEquals(['/main.m3u8', '/one.ts', '/two.ts']));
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

  test('same delayed segments finish faster in parallel and are written in playlist order', () async {
    final media = await fixture(12);
    network.delay = (path) => path == '/0.ts' ? 220 : 100;
    final sequential = Stopwatch()..start();
    final expected = <int>[];
    for (var i = 0; i < media.parts.length; i++) {
      expected.addAll(await client.segment(media, i));
    }
    sequential.stop();
    network.finished.clear();
    final parallel = Stopwatch()..start();
    await run(media);
    parallel.stop();
    debugPrint(
      'HLS fixture 12: sequential=${sequential.elapsedMilliseconds}ms '
      'balanced=${parallel.elapsedMilliseconds}ms peak=${network.peak}',
    );
    expect(network.peak, 4);
    expect(network.finished.first, isNot('/0.ts'));
    expect(parallel.elapsed, lessThan(sequential.elapsed));
    expect(await partial.readAsBytes(), expected);
  });

  for (final mode in HlsSpeed.values) {
    test('stored ${mode.name} applies at start; changing settings does not resize a running transfer', () async {
      expect(queue.hls.mode, HlsSpeed.balanced);
      await queue.hls.settings(false, false, 0, mode);
      expect(StorageService.getString('hls_parallelism'), mode.name);
      final media = await fixture(8);
      network.delay = (_) => 50;
      final started = run(media);
      final replacement = mode == HlsSpeed.fast ? HlsSpeed.stable : HlsSpeed.fast;
      await queue.hls.settings(false, false, 0, replacement);
      await started;
      expect(network.peak, mode.initial);
      expect(queue.hls.mode, replacement);
      saved.clear();
      network.peak = 0;
      await run(media);
      expect(network.peak, replacement.initial);
    });
  }
  test('automatic backs off on stalls and retries, then recovers within 2–8', () {
    final window = HlsWindow(HlsSpeed.automatic);
    for (var i = 0; i < 100; i++) {
      window.observe(100);
    }
    expect(window.size, 8);
    window.observe(1400);
    expect(window.size, 4);
    window.observe(5, failed: true);
    window.observe(5, failed: true);
    expect(window.size, 2);
    for (var i = 0; i < 4; i++) {
      window.observe(100);
    }
    expect(window.size, 3);
  });
  test('speed limit is shared across parallel segments', () async {
    final media = await fixture(4);
    client.close();
    client = open(limit: segment.length * 2);
    final clock = Stopwatch()..start();
    await run(media);
    expect(clock.elapsedMilliseconds, greaterThanOrEqualTo(1950));
    expect(saved.first.rate, isNull);
    expect(saved.last.rate, greaterThan(0));
    expect(saved.last.rate, lessThanOrEqualTo(segment.length * 2 + 2));
  });
  test('speed, honest ETA and one percentage for 12/460', () async {
    final base = (await japanese()).task(await fixture(2), false);
    final task = base.copyWith(
      status: DownloadStatus.downloading,
      downloadedBytes: 1024,
      totalBytes: 8192,
      hls: {...base.hls!, 'done': 12, 'count': 460},
    );
    expect(hlsProgressText(task, true), '12/460 potongan · 2% · Menghitung kecepatan…');
    expect(hlsProgressText(task, false), isNot(contains('time left')));
    final measured = task.copyWith(bytesPerSecond: 1024);
    expect(hlsProgressText(measured, true), contains('Kecepatan: 1.0 KB/s · Perkiraan sisa waktu: 00:07'));
    expect(hlsProgressText(measured, false), contains('Speed: 1.0 KB/s · Estimated time left: 00:07'));
    expect(measured.copyWith(status: DownloadStatus.paused).bytesPerSecond, isNull);
    expect(DownloadTask.fromJson(measured.toJson()).bytesPerSecond, isNull);
  });

  for (final status in [403, 429, 503, 200]) {
    test('parallel gap $status preserves successes beyond the gap and limits retries', () async {
      final media = await fixture(8);
      network.delay = (path) => path == '/0.ts' ? 90 : 15;
      final good = network.files['/0.ts']!;
      network.files['/0.ts'] = status == 200 ? 'broken media' : status;
      await expectLater(
        run(media),
        throwsA(switch (status) {
          403 => HlsFailure.expired,
          429 => HlsFailure.busy,
          200 => HlsFailure.segment,
          _ => HlsFailure.network,
        }),
      );
      expect(network.requests.where((r) => r.uri.path == '/0.ts'), hasLength(status == 503 ? 2 : 1));
      expect(network.active, 0);
      expect(network.requests.where((r) => r.uri.path == '/4.ts'), isEmpty);
      expect(saved, isEmpty);
      client.close();
      client = open();
      network.files['/0.ts'] = good;
      network.files['/main.m3u8'] = network.files['/main.m3u8'].toString().replaceAll('old', 'fresh');
      await run((await client.load()).single);
      for (var i = 1; i < 8; i++) {
        expect(network.requests.where((r) => r.uri.path == '/$i.ts'), hasLength(1));
      }
      final data = await partial.readAsBytes();
      expect([for (var i = 0; i < 8; i++) data[i * segment.length + 12]], List.generate(8, (i) => i));
    });
  }
  for (final revoke in [false, true]) {
    test(
      'in-flight ${revoke ? "VPN revocation" : "cancel"} drains the parallel window without refilling',
      () async {
        final media = await fixture(12);
        network.delay = (_) {
          if (network.active == 4) {
            if (revoke) {
              VpnRoute.close();
              VpnRoute.blocked = false;
            } else {
              client.cancel.cancel();
            }
          }
          return 80;
        };
        await expectLater(run(media), throwsA(HlsFailure.route));
        expect(network.peak, 4);
        expect(network.active, 0);
        expect(network.finished, hasLength(4));
        expect(saved, isEmpty);
        expect(await partial.length(), 0);
      },
    );
  }
  test('one transient failure retries the missing position only', () async {
    final media = await fixture(6);
    var attempts = 0;
    final good = network.files['/1.ts']!;
    network.delay = (path) {
      if (path == '/1.ts') network.files[path] = ++attempts == 1 ? 503 : good;
      return 30;
    };
    await run(media);
    expect(attempts, 2);
    expect(network.finished, hasLength(7));
    expect(saved.last.done, 6);
  });

  test('invalid prefetched bytes are discarded after pause, valid siblings are reused', () async {
    final media = await fixture(5);
    network.delay = (path) => path == '/0.ts' ? 110 : 10;
    await expectLater(run(media, pause: true), throwsA(HlsFailure.route));
    await hlsSlot(partial, 1).writeAsBytes(Uint8List(64 + segment.length));
    client.close();
    client = open();
    await run(media);
    expect(network.requests.where((r) => r.uri.path == '/1.ts'), hasLength(2));
    expect(network.requests.where((r) => r.uri.path == '/2.ts'), hasLength(1));
    expect(await partial.length(), segment.length * 5);
  });
  for (final id in [true, false]) {
    testWidgets('speed choices ${id ? "ID" : "EN"} expose labels at large text size', (tester) async {
      var choice = HlsSpeed.balanced;
      await tester.pumpWidget(
        MaterialApp(
          locale: Locale(id ? 'id' : 'en'),
          localizationsDelegates: S.localizationsDelegates,
          supportedLocales: S.supportedLocales,
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(2)),
              child: SingleChildScrollView(
                child: SizedBox(
                  width: 300,
                  child: StatefulBuilder(
                    builder: (_, update) =>
                        HlsSpeedOptions(value: choice, onChanged: (v) => update(() => choice = v)),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      expect(find.text(id ? 'Kecepatan unduhan HLS' : 'HLS download speed'), findsOneWidget);
      expect(find.textContaining(id ? 'dilanjutkan' : 'resumes'), findsOneWidget);
      final labels = id
          ? ['Stabil', 'Seimbang', 'Cepat', 'Otomatis']
          : ['Stable', 'Balanced', 'Fast', 'Automatic'];
      for (final mode in HlsSpeed.values) {
        final label = find.text(labels[mode.index]);
        await tester.ensureVisible(label);
        await tester.pumpAndSettle();
        await tester.tap(label);
        await tester.pumpAndSettle();
        expect(choice, mode);
      }
      expect(tester.takeException(), isNull);
    });
  }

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
    final media = await fixture(6);
    network.delay = (_) => 30;
    await expectLater(run(media), throwsA(HlsFailure.wifi));
    expect(saved.last.done, 4);
    expect(network.requests.where((r) => r.uri.path == '/4.ts'), isEmpty);
    client.close();
    client = open(allowNetwork: () async => true);
    await run(media);
    expect(network.requests.where((r) => r.uri.path == '/0.ts'), hasLength(1));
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
    final ahead = await hlsSlot(temp, 3).writeAsBytes(segment);
    final keep = await File('$path.txt').writeAsString('keep');
    await queue.initialize();
    final restored = queue.tasks.singleWhere((t) => t.isHls);
    expect(restored.progress, .5);
    expect(restored.status, DownloadStatus.pending);
    await queue.pauseTask(task.id);
    await queue.hls.cancel(task);
    expect(await temp.exists(), isFalse);
    expect(await ahead.exists(), isFalse);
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
