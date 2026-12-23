import 'dart:async';
import 'dart:io' show SocketException;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kikoeru_flutter/src/extensions/asmr18_audio_extension.dart';
import 'package:kikoeru_flutter/src/extensions/asmr_hentai_net_audio_extension.dart';
import 'package:kikoeru_flutter/src/extensions/audio_extension_manifest.dart';
import 'package:kikoeru_flutter/src/extensions/japanese_asmr_audio_extension.dart';
import 'package:kikoeru_flutter/src/models/audio_track.dart';
import 'package:kikoeru_flutter/src/services/log_service.dart';
import 'package:kikoeru_flutter/src/services/source_subtitle_service.dart';
import 'package:kikoeru_flutter/src/services/vpn_route.dart';
import 'package:kikoeru_flutter/src/sources/asmr18_source_adapter.dart';
import 'package:kikoeru_flutter/src/sources/asmr_hentai_net_source_adapter.dart';
import 'package:kikoeru_flutter/src/sources/ero_voice_source_adapter.dart';
import 'package:kikoeru_flutter/src/sources/hentai_asmr_source_adapter.dart';
import 'package:kikoeru_flutter/src/sources/japanese_asmr_source_adapter.dart';
import 'package:kikoeru_flutter/src/sources/source_html_parser.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_models.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_registry.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_service.dart';
import 'package:kikoeru_flutter/src/sources/virtual_chapters.dart';
import 'package:kikoeru_flutter/src/utils/source_request_headers.dart';

import 'fixtures/detail_pages.dart';

// Exercise Dio's status validation rather than resolving a redirect as a success.
class _ArchiveHttp implements HttpClientAdapter {
  _ArchiveHttp(this.respond);

  final ResponseBody Function(Uri) respond;
  final requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? body,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return respond(options.uri);
  }

  @override
  void close({bool force = false}) {}
}

Dio _catalogClient(String Function(Uri) read) {
  return Dio()
    ..interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) {
          final body = read(request.uri);
          if (body.isEmpty) {
            handler.reject(DioException(requestOptions: request));
            return;
          }
          handler.resolve(Response<String>(requestOptions: request, statusCode: 200, data: body));
        },
      ),
    );
}

String _japaneseCards(List<String> codes, {int? next}) =>
    '''
  <a href="/999999/">Sidebar RJ999999</a>
  ${codes.map((code) => '''
    <li class="site-archive-post">
      <h2 class="entry-title"><a href="/${code.substring(2)}/">Work [$code]</a></h2>
      <strong>[260910][Studio] Work [$code]</strong>
    </li>''').join()}
  ${next == null ? '' : '<a href="/page/$next/">Next</a>'}
''';

void main() {
  test('RJ01741351 uses the current feed behind a Blogger redirect, never stale mirrors', () async {
    const code = 'RJ01741351';
    var feed = eroFeed(code: code);
    final http = _ArchiveHttp((uri) {
      if (uri.path == '/feeds/posts/default') {
        return ResponseBody.fromString(feed, feed.isEmpty ? 503 : 200);
      }
      return ResponseBody.fromString('Moved Temporarily', 302, headers: {
        'location': ['https://www.blogger.com/interstitial/post'],
      });
    });
    final adapter = EroVoiceSourceAdapter(dio: Dio()..httpClientAdapter = http);
    final ref = (await adapter.search(keyword: code, page: 1, pageSize: 40)).items.single.ref;
    final detail = adapter.loadDetail(ref);
    final files = await adapter.loadTracks(ref);
    expect((await detail).children, isEmpty);
    expect(files.map((f) => f['title']), ['TeraBox', 'MEGA', 'Pixeldrain', 'MediaFire', 'ReSharer']);
    expect(files.map((f) => f['pageUrl']).toSet(), hasLength(5));
    expect(http.requests.where((r) => r.uri.path == '/feeds/posts/default'), hasLength(1));
    feed = eroFeed(code: code, links: '<a href="https://ouo.press/new">Updated</a>');
    expect((await adapter.loadTracks(ref)).single['pageUrl'], 'https://ouo.press/new');
    final restored = EroVoiceSourceAdapter(dio: Dio()..httpClientAdapter = http);
    expect((await restored.loadTracks(ref.copyWith())).single['pageUrl'], 'https://ouo.press/new');
    expect(http.requests.last.uri.queryParameters['q'], code);
    feed = eroFeed(code: code, path: 'other-post');
    expect(await adapter.loadTracks(ref), isEmpty);
    feed = eroFeed(path: '83517-niyaniya');
    expect(await adapter.loadTracks(ref), isEmpty);
    feed = '';
    expect(await adapter.loadTracks(ref), isEmpty);
    for (final request in http.requests) {
      expect(request.uri.host, 'e.erovoice.us');
      expect(request.followRedirects, isFalse);
      final headers = request.headers.keys.map((k) => k.toLowerCase());
      expect(headers, isNot(contains('authorization')));
      expect(headers, isNot(contains('cookie')));
    }
  });

  test('EroVoice never pairs an older detail with a new search for the same permalink', () async {
    var feed = eroFeed();
    final adapter = EroVoiceSourceAdapter(
      dio: _catalogClient((uri) => uri.path == '/feeds/posts/default' ? feed : ''),
    );
    Future<UnifiedSourceRef> search() async =>
        (await adapter.search(keyword: 'RJ01697569', page: 1, pageSize: 40)).items.single.ref;
    final old = await search();
    feed = eroFeed(links: '<a href="https://ouo.io/updated">New</a>');
    final current = await search();
    final previousDetail = adapter.loadDetail(old);
    final files = await adapter.loadTracks(current);
    await previousDetail;
    expect(files.map((f) => f['pageUrl']), ['https://ouo.io/updated']);
  });

  test('EroVoice prefers a readable permalink and consumes the search mirrors even then', () async {
    const code = 'RJ01697569';
    var feed = eroFeed();
    var page = '<article><a href="https://ouo.press/current">Latest</a></article>';
    final adapter = EroVoiceSourceAdapter(
      dio: _catalogClient((uri) => uri.path == '/feeds/posts/default' ? feed : page),
    );
    final ref = (await adapter.search(keyword: code, page: 1, pageSize: 40)).items.single.ref;
    expect((await adapter.loadTracks(ref)).single['pageUrl'], 'https://ouo.press/current');
    page = '';
    feed = '';
    expect(await adapter.loadTracks(ref), isEmpty);
  });

  test('RJ01697569 preserves five original ad labels even when mirrors share an href', () async {
    const ref = UnifiedSourceRef(
      source: UnifiedSourceKind.eroVoice,
      localId: 'RJ01697569', canonicalId: 'RJ01697569',
      detailUrl: 'https://e.erovoice.us/fixture.html',
    );
    final adapter = EroVoiceSourceAdapter(dio: fixtureClient('''
      <h1>RJ01697569</h1><article>
        <a href="https://ouo.io/a">TeraBox</a>
        <a href="https://ouo.io/b">MEGA</a>
        <a href="https://ouo.io/c"><b>Pixeldrain</b></a>
        <a href="https://ouo.io/c">MediaFire</a>
        <a href="https://ouo.io/d?x=1&amp;y=2#keep">ReSharer</a>
      </article>
    '''));
    final rows = await adapter.loadTracks(ref);
    expect(rows.map((r) => r['title']), ['TeraBox', 'MEGA', 'Pixeldrain', 'MediaFire', 'ReSharer']);
    expect(rows.map((r) => r['pageUrl']), [
      'https://ouo.io/a', 'https://ouo.io/b', 'https://ouo.io/c',
      'https://ouo.io/c', 'https://ouo.io/d?x=1&y=2#keep',
    ]);
    for (final row in rows) {
      expect(row.keys, unorderedEquals(['type', 'title', 'pageUrl']));
      expect(row['type'], 'downloadPage');
    }
    expect((await adapter.loadDetail(ref)).children, isEmpty);
  });

  test('Only original HTTPS pages qualify; a short URL is never a direct audio file', () async {
    Future<List<dynamic>> rows(String html) =>
        EroVoiceSourceAdapter(dio: fixtureClient(html)).loadTracks(eroRef);
    final invalid = [
      'javascript:alert(1)', 'http://ouo.press/x', 'https://ouo.io.evil.test/x',
      'intent://ouo.io/x', 'file:///a', 'content://local/x', 'https://me@ouo.io/x',
      'https://ouo.io@evil.test/x', 'https://ouo.io/', 'https://ouo.io:444/x',
    ].map((url) => '<a href="$url">Bad</a>').join();
    expect(await rows(invalid), isEmpty);
    final mixed = await rows('$invalid<a href="https://ouo.press/a.mp3">MH</a>'
        '<a href="https://files.test/real.zip">Album</a>');
    expect(mixed, hasLength(2));
    expect(mixed.first['type'], 'archive');
    expect(mixed.last['pageUrl'], 'https://ouo.press/a.mp3');
    expect(mixed.last['mediaDownloadUrl'], isNull);
  });

  test('EroVoice rejects a different work returned at the same post URL', () async {
    final adapter = EroVoiceSourceAdapter(
      dio: fixtureClient(eroPage.replaceAll('RJ123456', 'RJ654321')),
    );
    await expectLater(adapter.loadTracks(eroRef), throwsFormatException);
    await expectLater(adapter.loadDetail(eroRef), throwsFormatException);
  });

  test('EroVoice does not read download labels as credits or repeat the release row', () async {
    final adapter = EroVoiceSourceAdapter(
      dio: fixtureClient('''
      <article><p><a href="/Rain.zip">Voice Actor: Download</a></p>
      <div class="description">Release: Sep/02/2026<br>Evening rain.</div></article>
    '''),
    );
    final work = await adapter.loadDetail(eroRef);
    expect(work.vas, isNull);
    expect(work.release, '2026-09-02');
    expect(work.description, 'Evening rain.');
  });

  test('EroVoice fresh retry cannot reuse an older in-flight response', () async {
    final client = Dio();
    final first = Completer<void>();
    final release = Completer<void>();
    client.interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) async {
          final old = !first.isCompleted;
          if (old) {
            first.complete();
            await release.future;
          }
          handler.resolve(
            Response<String>(
              requestOptions: request,
              statusCode: 200,
              data: old ? eroPage : eroPage.replaceAll('Rain.mp3', 'Wind.mp3'),
            ),
          );
        },
      ),
    );
    final adapter = EroVoiceSourceAdapter(dio: client);
    final original = adapter.loadTracks(eroRef);
    await first.future;
    final fresh = adapter.loadTracks(eroRef);
    release.complete();
    expect((await original).first['title'], 'Rain.mp3');
    expect((await fresh).first['title'], 'Wind.mp3');
  });

  test('EroVoice reads labeled post data and real downloads, never streaming URLs', () async {
    final adapter = EroVoiceSourceAdapter(dio: fixtureClient(eroPage));
    final work = await adapter.loadDetail(eroRef);
    expect((work.name, work.age, work.release), ('North Studio', 'R18', '2026-09-02'));
    expect(work.vas!.single.name, 'Nara');
    expect(work.tags!.map((t) => t.name), ['Rain', 'Garden']);
    expect(work.description, 'Quiet footsteps in a rainy garden.');
    final files = await adapter.loadTracks(eroRef);
    expect(files.map((f) => f['title']), ['Rain.mp3', 'Garden.zip']);
    expect(files.map((f) => f['type']), ['audio', 'archive']);
    expect(files.first['size'], 2048);
    expect(files.last['sizeLabel'], '4 MB');
    expect(files.last['mediaDownloadUrl'], 'https://e.erovoice.us/Garden.zip');
    expect(files.every((f) => f['mediaStreamUrl'] == null), isTrue);
    expect(work.children!.map((f) => f.hash), files.map((f) => f['hash']));
  });

  test('EroVoice skips absent metadata, unrelated origins and hidden content', () async {
    final adapter = EroVoiceSourceAdapter(
      dio: fixtureClient('''
      <article><h1>Night</h1><div hidden>Rating: R18</div>
      <nav>Circle: Unknown</nav><a href="javascript:fake()">a.mp3</a>
      <a href="https://user@files.invalid/a.mp3">Link</a></article>
    '''),
    );
    final work = await adapter.loadDetail(eroRef);
    expect([
      work.age,
      work.release,
      work.vas,
      work.tags,
      work.name,
      work.description,
    ], everyElement(isNull));
    expect(await adapter.loadTracks(eroRef), isEmpty);
    expect(EroVoiceSourceAdapter.publicPage('https://erovoice.us.example.org/work'), isNull);
    expect(
      EroVoiceSourceAdapter.publicPage('${eroRef.detailUrl}?token=private#detail').toString(),
      eroRef.detailUrl,
    );
  });

  test(
    'EroVoice link identity ignores order, labels and expiry but keeps file selectors',
    () async {
      Future<List<dynamic>> files(String html) =>
          EroVoiceSourceAdapter(dio: fixtureClient(html)).loadTracks(eroRef);
      final original = await files(eroPage);
      final updated = await files('''
      <a href="/Garden.zip">Another title</a>
      <a href="https://files.invalid/audio/Rain.mp3?expires=567&amp;sig=new">Wind</a>
      <a href="https://files.invalid/audio/Rain.mp3?part=2">Part two</a>
    ''');
      expect(updated[0]['hash'], original[1]['hash']);
      expect(updated[1]['hash'], original[0]['hash']);
      expect(updated[1]['hash'], isNot(updated[2]['hash']));
      expect(updated[1]['mediaDownloadUrl'], endsWith('sig=new'));
    },
  );

  const directRef = UnifiedSourceRef(
    source: UnifiedSourceKind.hentaiAsmr,
    localId: 'RJ123456',
    canonicalId: 'RJ123456',
    detailUrl: 'https://hentaiasmr.moe/rj123456.html',
  );
  const chapterRef = UnifiedSourceRef(
    source: UnifiedSourceKind.asmr18,
    localId: 'RJ123456',
    canonicalId: 'RJ123456',
    detailUrl: 'https://asmr18.fans/boys/rj123456/',
  );

  for (final (source, page) in [(directRef, directPage), (chapterRef, chapterPage)]) {
    test('${source.source.label} limits History requests to the public detail page', () async {
      final dio = fixtureClient(page);
      final requests = <RequestOptions>[];
      dio.interceptors.insert(
        0,
        InterceptorsWrapper(
          onRequest: (request, handler) {
            requests.add(request);
            handler.next(request);
          },
        ),
      );
      final adapter = source == directRef
          ? HentaiAsmrSourceAdapter(dio: dio)
          : Asmr18SourceAdapter(dio: dio);
      final restored = source.copyWith(detailUrl: '${source.detailUrl}?session=private#saved');
      final detail = await adapter.loadDetail(restored);
      final files = await adapter.loadTracks(restored);
      expect(requests.take(2).map((r) => r.uri.toString()), [source.detailUrl, source.detailUrl]);
      expect(detail.sourceUrl, source.detailUrl);
      expect(files, isNotEmpty);
      for (final request in requests) {
        expect(request.followRedirects, isFalse);
        expect(request.headers.toString(), isNot(contains('private')));
      }
      expect(files.first['headers'].toString(), isNot(contains('private')));
      final count = requests.length;
      final foreign = source.copyWith(detailUrl: 'https://unrelated.invalid/rj123456/');
      await expectLater(adapter.loadDetail(foreign), throwsFormatException);
      await expectLater(adapter.loadTracks(foreign), throwsFormatException);
      expect(requests, hasLength(count));
    });
  }

  for (final source in [directRef, chapterRef, japaneseRef]) {
    test(
      '${source.source.label} rejects a conflicting work title before using its media',
      () async {
        final dio = fixtureClient('''
        <h1>[RJ654321] Another work</h1>
        <audio src="/public.mp3"></audio>
      ''');
        final adapter = switch (source.source) {
          UnifiedSourceKind.hentaiAsmr => HentaiAsmrSourceAdapter(dio: dio),
          UnifiedSourceKind.asmr18 => Asmr18SourceAdapter(dio: dio),
          _ => JapaneseAsmrSourceAdapter(dio: dio),
        };
        await expectLater(adapter.loadDetail(source), throwsFormatException);
        await expectLater(adapter.loadTracks(source), throwsFormatException);
      },
    );
  }

  test('JapaneseASMR cover headers require the matching HTTPS origin', () {
    for (final origin in ['http://pic.weeabo0.xyz', 'https://pic.weeabo0.xyz:9443']) {
      expect(sourceImageHeadersFor('$origin/cover.jpg'), isNull);
    }
  });

  test('ASMR+18 only probes the provider or its public media origin', () async {
    final dio = fixtureClient('''
      <audio src="https://cdn3.cloudintech.net.invalid/ad.mp3"></audio>
      <audio src="https://cdn3.cloudintech.net/file/RJ123456/1.m3u8"></audio>
    ''');
    final hosts = <String>[];
    dio.interceptors.insert(
      0,
      InterceptorsWrapper(
        onRequest: (request, handler) {
          hosts.add(request.uri.host);
          handler.next(request);
        },
      ),
    );
    final files = await Asmr18SourceAdapter(dio: dio).loadTracks(chapterRef);
    expect(hosts, ['asmr18.fans', 'cdn3.cloudintech.net']);
    expect(files.single['mediaStreamUrl'], endsWith('/RJ123456/1.m3u8'));
  });

  for (final source in [directRef, chapterRef]) {
    test('${source.source.label} skips media explicitly belonging to another work', () async {
      final dio = fixtureClient('''
        <h1>RJ123456 Garden</h1>
        <audio src="/file/RJ654321/other.mp3"></audio>
        <audio src="/file/RJ0123456/rain.mp3"></audio>
      ''');
      final adapter = source == directRef
          ? HentaiAsmrSourceAdapter(dio: dio)
          : Asmr18SourceAdapter(dio: dio);
      final files = await adapter.loadTracks(source);
      expect(files.map((f) => f['title']), ['rain.mp3']);
      if (source == directRef) {
        expect(files.single['hash'], 'hentai_asmr:RJ123456:1');
        expect((await adapter.loadDetail(source)).children!.single.title, 'rain.mp3');
      } else {
        expect(files.single['sourceTrackId'], 'media-2');
      }
    });
  }

  test('ASMR Hentai rejects transcript cues outside the playable duration', () {
    const track = AudioTrack(id: 'a_one', title: 'Rain', url: '', duration: Duration(seconds: 10));
    final result = SourceSubtitleService.parseAsmrHentaiTranscript({
      'b': [
        {'a': 10, 'b': 'At the end'},
        {'a': 12, 'b': 'Too late'},
      ],
    }, track: track);
    expect(result, isNull);
  });

  test('HentaiASMR matches names and durations by URL, not page position', () async {
    final adapter = HentaiAsmrSourceAdapter(dio: fixtureClient(directPage));
    final work = await adapter.loadDetail(directRef);
    final files = await adapter.loadTracks(directRef);
    expect((work.title, work.description), ('Rain & Wind', null));
    expect((work.duration, work.age), (5536, 'R18'));
    expect(files.map((f) => f['title']), ['1.mp3', 'Rainfall', 'Wind']);
    expect(files.map((f) => f['duration']), [null, 258, 125]);
    for (var i = 0; i < files.length; i++) {
      final file = files[i];
      final child = work.children![i];
      expect(file['hash'], 'hentai_asmr:RJ123456:$i');
      expect(file['mediaStreamUrl'], 'https://hentaiasmr.moe/audio/${i + 1}.mp3');
      expect(
        (child.title, child.duration, child.mediaDownloadUrl),
        (file['title'], file['duration'], file['mediaStreamUrl']),
      );
    }
  });

  test('HentaiASMR keeps six generic filenames and skips unsupported metadata', () async {
    final html =
        '''
      <h1>Rain</h1><meta name="description" content="Rain after sunset.">
      <meta property="og:image" content="/cover.jpg">
      <p>Rating: 4.8 | Duration: 1:66:00 | Release Date: 2026-02-30</p>
      ${[for (var i = 1; i <= 6; i++) '<audio src="/$i.mp3"></audio>'].join()}
      <div>Related</div><p>Circle: Other</p>
    ''';
    final work = await HentaiAsmrSourceAdapter(dio: fixtureClient(html)).loadDetail(directRef);
    expect(work.children!.map((f) => f.title), [for (var i = 1; i <= 6; i++) '$i.mp3']);
    expect(work.children!.every((f) => f.duration == null), isTrue);
    expect(work.images, ['https://hentaiasmr.moe/cover.jpg']);
    expect(work.description, 'Rain after sunset.');
    expect([
      work.age,
      work.release,
      work.name,
      work.tags,
      work.vas,
      work.duration,
    ], everyElement(isNull));
  });

  test('HentaiASMR reads only explicit credits and work fields', () async {
    const html = '''
      <h1>Rain</h1>
      <p>Circle: Blue Circle Studio<br>CV: One、Two<br>Tags: Rain, Stereo</p>
      <p>Release Date: 2026-06-01</p>
      <script>var junk = "Rating: R18";</script>
    ''';
    final work = await HentaiAsmrSourceAdapter(dio: fixtureClient(html)).loadDetail(directRef);
    expect((work.name, work.release, work.age), ('Blue Circle Studio', '2026-06-01', null));
    expect(work.vas!.map((v) => v.name), ['One', 'Two']);
    expect(work.tags!.map((t) => t.name), ['Rain', 'Stereo']);
  });

  test('HentaiASMR separates plain link text from player actions and invalid clocks', () async {
    const html = '''
      <h1>Rain</h1>
      <meta name="description" content="Rain; wind | water.">
      <a href="/1.mp3">After the rain</a>
      <a href="/2.mp3">Play</a>
      <a href="/3.mp3">Three (03:99)</a>
      <a href="/4.mp3">4.mp3</a>
      <a href="/5.mp3">Summer (2026)</a>
    ''';
    final work = await HentaiAsmrSourceAdapter(dio: fixtureClient(html)).loadDetail(directRef);
    expect(work.description, 'Rain; wind | water.');
    expect(work.children!.map((f) => f.title), [
      'After the rain',
      '2.mp3',
      '3.mp3',
      '4.mp3',
      'Summer (2026)',
    ]);
    expect(work.children!.every((f) => f.duration == null), isTrue);
  });

  test('ASMR+18 splits labeled description and keeps narrative and chapter identity', () async {
    final adapter = Asmr18SourceAdapter(dio: fixtureClient(chapterPage));
    final work = await adapter.loadDetail(chapterRef);
    expect((work.description, work.name), ('A quiet evening.', 'Studio A'));
    expect(work.vas!.single.name, 'Nara');
    expect(work.tags!.map((t) => t.name), ['Rain', 'Garden', 'Stereo']);
    expect((work.release, work.age, work.duration), ('2026-09-18', '全年齢', 900));
    final files = await adapter.loadTracks(chapterRef);
    expect(files.map((f) => f['title']), ['02 Rain', '03 Garden', '06-α', '06-β', 'EX']);
    expect(files.map((f) => f['duration']), [120, 180, 120, 180, 120]);
    expect(files.map((f) => f['hash']).toSet(), hasLength(1));
    expect(files.map((f) => f['sourceTrackId']), [for (var i = 1; i <= 5; i++) 'chapter-$i']);
    expect(files.first['startOffset'], 180);
    expect(files.last['endOffset'], 900);
    expect(files.first['headers'].keys, unorderedEquals(['Referer', 'Origin', 'User-Agent']));
  });

  test('ASMR+18 reads unlinked Japanese fields without collecting unrelated links', () async {
    const html = '''
      <meta name="description" content="声優：葵、翠 サークル：夕空 ジャンル：自然、雨、自然">
      <h1>Rain</h1>
      <p>発売日：2026年4月9日</p>
      <p>コメント</p><a href="/circle/">Other</a>
    ''';
    final work = await Asmr18SourceAdapter(dio: fixtureClient(html)).loadDetail(chapterRef);
    expect((work.name, work.release, work.description), ('夕空', '2026-04-09', null));
    expect(work.vas!.map((v) => v.name), ['葵', '翠']);
    expect(work.tags!.map((t) => t.name), ['自然', '雨']);
    expect((work.age, work.duration), (null, null));
  });

  test('ASMR+18 separates adjacent plain credits without colon delimiters', () async {
    const html = '''
      <meta name="description" content="Voice Actor 葵 Circle 夕空 Genre 自然、雨、風">
    ''';
    final work = await Asmr18SourceAdapter(dio: fixtureClient(html)).loadDetail(chapterRef);
    expect((work.name, work.description), ('夕空', null));
    expect(work.vas!.single.name, '葵');
    expect(work.tags!.map((t) => t.name), ['自然', '雨', '風']);
  });

  test('ASMR+18 requires evidence for 01 and never takes a duration by list position', () {
    const later = '''
      <a href="#t2">02 Rain00:03:00</a>
      <a href="#t3">03 Garden00:05:00</a>
      <p>Track2 Rain (02:00)</p><p>Track3 Garden (01:18)</p>
    ''';
    final without = Asmr18PageParser.chapters(later);
    expect(without.map((c) => c.title), ['02 Rain', '03 Garden']);
    expect(without.last.durationSeconds, 78);
    final withFirst = Asmr18PageParser.chapters('<a href="#t1">01 Wind00:00:00</a>$later');
    expect(withFirst.first.title, '01 Wind');
    expect(withFirst.first.durationSeconds, 180);
    expect(Asmr18PageParser.chapters('<a>00:00:00</a>$later').first.title, '02 Rain');
    expect(Asmr18PageParser.chapters('$later<a>EX00:06:18</a>').last.durationSeconds, isNull);
    final duplicate = Asmr18PageParser.chapters('''
      <a href="#start">00:00:00</a>
      <a href="#t1">01 Wind00:00:00</a>$later
    ''');
    expect(duplicate.map((c) => c.title), ['01 Wind', '02 Rain', '03 Garden']);
    expect(duplicate[1].id, 'chapter-2');
  });

  test(
    'ASMR+18 ignores script anchors and uses the work title for an unsegmented stream',
    () async {
      const html = '''
      <h1>Night garden</h1>
      <script>const ad = '<a>01 Ad00:00:00</a>';
        const stream = 'https://cdn3.cloudintech.net/main.m3u8';</script>
    ''';
      final files = await Asmr18SourceAdapter(dio: fixtureClient(html)).loadTracks(chapterRef);
      expect(files.single['title'], 'Night garden');
      expect(files.single['sourceTrackId'], 'full');
      expect(files.single['startOffset'], isNull);
    },
  );

  test('ASMR+18 keeps linked credits across line breaks and prefers an explicit release', () async {
    const html = '''
      <h1>Rain</h1>
      <div>2026年10月2日4時</div>
      <p>声優
        <a href="/cv/one/">One</a>
        <a href="/cv/two/">Two</a>
      </p>
      <p>発売日：2026年10月1日</p>
      <p>ジャンル：<a href="/genre/rain/">Rain</a></p>
      <p>Related works</p><p>サークル：Other</p>
    ''';
    final work = await Asmr18SourceAdapter(dio: fixtureClient(html)).loadDetail(chapterRef);
    expect(work.vas!.map((v) => v.name), ['One', 'Two']);
    expect(work.tags!.single.name, 'Rain');
    expect(work.release, '2026-10-01');
    expect(work.name, isNull);
  });

  test('HentaiASMR prefers explicit audio labels over duplicate filename links', () async {
    const html = '''
      <a href="/1.mp3">1.mp3</a>
      <audio src="/1.mp3" data-title="Forest" data-duration="130"></audio>
      <a href="/1.mp3">1.mp3</a>
    ''';
    final files = await HentaiAsmrSourceAdapter(dio: fixtureClient(html)).loadTracks(directRef);
    expect(files.single['title'], 'Forest');
    expect(files.single['downloadFileName'], '1.mp3');
    expect(files.single['duration'], 130);
  });

  test('ASMR+18 keeps ordinary prose out of the credits', () async {
    const prose = 'A voice actor joins a circle of friends.';
    final work = await Asmr18SourceAdapter(
      dio: fixtureClient('<meta name="description" content="$prose">'),
    ).loadDetail(chapterRef);
    expect((work.description, work.name, work.vas), (prose, null, null));
  });

  test('ASMR+18 ignores hidden links without shifting saved chapter IDs', () {
    const html = '''
      <script>const ad = '<a>Promo00:00:00</a>';</script>
      <a>02 Rain00:03:00</a>
      <a>03 Wind00:04:00</a>
    ''';
    final chapters = Asmr18PageParser.chapters(html);
    expect(chapters.map((c) => c.title), ['02 Rain', '03 Wind']);
    expect(chapters.map((c) => c.id), ['chapter-2', 'chapter-3']);
    expect(chapters.first.durationSeconds, 60);
  });

  test('additional audio extensions expose conservative capabilities', () {
    final japanese = createJapaneseAsmrAudioExtension().manifest;
    final asmr18 = createAsmr18AudioExtension().manifest;
    final hentaiNet = createAsmrHentaiNetAudioExtension().manifest;

    expect(japanese.id, 'miyorare.audio.japanese_asmr');
    expect(japanese.capabilities, contains(AudioExtensionCapability.playback));
    expect(japanese.capabilities, contains(AudioExtensionCapability.download));

    expect(asmr18.id, 'miyorare.audio.asmr18');
    expect(asmr18.capabilities, contains(AudioExtensionCapability.playback));
    expect(asmr18.capabilities, isNot(contains(AudioExtensionCapability.download)));

    expect(hentaiNet.id, 'miyorare.audio.asmr_hentai_net');
    expect(hentaiNet.capabilities, contains(AudioExtensionCapability.detail));
    expect(hentaiNet.capabilities, contains(AudioExtensionCapability.playback));
    expect(hentaiNet.capabilities, contains(AudioExtensionCapability.subtitles));
    expect(
      hentaiNet.capabilities,
      isNot(contains(AudioExtensionCapability.download)),
    );
  });

  test('playable URL parser keeps direct audio and HLS without duplicates', () {
    const html = '''
      <audio src="/audio/track.m4a"></audio>
      <video><source src="https://cdn.example.test/work/main.m3u8"></video>
      <script>var backup = "https://cdn.example.test/work/main.m3u8";</script>
    ''';

    final urls = SourceHtmlParser.extractPlayableUrls(
      html,
      base: Uri.parse('https://example.test/work/'),
    );

    expect(urls, contains('https://example.test/audio/track.m4a'));
    expect(urls, contains('https://cdn.example.test/work/main.m3u8'));
    expect(
      urls.where((url) => url == 'https://cdn.example.test/work/main.m3u8'),
      hasLength(1),
    );
  });

  test('cover extraction prefers the media poster over a site-wide og image', () {
    const html = '''
      <meta property="og:image" content="/site-default.jpg">
      <video poster="/work-cover.jpg"></video>
    ''';
    expect(
      SourceHtmlParser.extractFirstImage(
        html,
        base: Uri.parse('https://example.test/work/1'),
      ),
      'https://example.test/work-cover.jpg',
    );
  });

  test('RJ01778597 shape: nine synthetic chapter rows over one 1:40:01 stream', () async {
    const ref = UnifiedSourceRef(
      source: UnifiedSourceKind.japaneseAsmr, localId: 'RJ01778597', canonicalId: 'RJ01778597',
      detailUrl: 'https://japaneseasmr.com/123456/',
    );
    const times = ['00:00:00','00:01:45','00:08:20','00:19:30','00:32:10','00:47:55','01:03:30','01:15:30','01:35:00'];
    final page = '''
      <title>Fixture [RJ01778597]</title>
      <article><p>Total duration: 1:40:01</p>
      <audio src="https://v.weeab0o.xyz/RJ01778597.m3u8"></audio>
      Tracklist
      ${[for (final (i, time) in times.indexed) '| $time | Part ${i+1} |'].join('\n')}
      </article>
    ''';
    final files = await JapaneseAsmrSourceAdapter(dio: fixtureClient(page)).loadTracks(ref);
    expect(files.map((f) => f['title']), [for (var i = 1; i <= 9; i++) 'Part $i']);
    expect(files.map((f) => f['mediaStreamUrl']).toSet(), hasLength(1));
    expect(files.map((f) => f['hash']).toSet(), hasLength(1));
    expect(files.map((f) => f['sourceTrackId']).toSet(), hasLength(9));
    final table = '<table>${[
      for (final (i, time) in times.indexed) '<tr><td>$time</td><td>Part ${i+1}</td></tr>'
    ].join()}</table>';
    final html = JapaneseAsmrPageParser.chapters(table, totalDurationSeconds: 6001);
    expect(files.map((f) => f['sourceTrackId']), html.map((c) => c.id));
    expect(files.first['duration'], 105);
    expect(files.last['startOffset'], 5700);
    expect(files.last['duration'], 301);
    expect(files.last['endOffset'], 6001);
  });

  test('shared tracklists reject ambiguous, broken and unrelated clocks', () {
    final file = {'type':'audio', 'hash':'one', 'mediaStreamUrl':'https://example.test/a.mp3'};
    for (final page in [
      '', '00:00:00\n00:01:00', '00:00 Start', '00:01 Start\n00:20 Finish', '00:00 A\n00:15 B\n00:10 C',
      '00:00 A\n00:15 B\n00:15 C', '00:00 A\n00:15 B\n00:60 C', '00:00 A\n00:30 B',
      '00:00 A\n00:20 B\n00:99 C', '<aside>00:00 A<br>00:10 B</aside>',
      'Track 1 00:12\nTrack 2 00:15', '00:00 A\nUnrelated\n00:10 B',
    ]) {
      expect(VirtualChapters.expand([file], page, 30), [file], reason: page);
    }
    const valid = '<p>00:00 Dawn<br>00:10 Day<br>00:10 Day</p>';
    expect(VirtualChapters.expand([file,file], valid, 30), [file,file]);
    final tracks = VirtualChapters.expand([file], valid, null);
    expect(tracks.map((t) => t['title']), ['Dawn', 'Day']);
    expect(tracks.last['duration'], isNull);
    expect(tracks.first['duration'], 10);
    expect(VirtualChapters.read('Tracklist\nDawn 00:00\nDay 00:10', 30), {0: 'Dawn', 10: 'Day'});
  });

  test('HentaiASMR uses only this article for its single downloadable stream', () async {
    final adapter = HentaiAsmrSourceAdapter(dio: fixtureClient('''
      <title>[RJ01790699] Rain</title>
      <article><audio src="/rain.mp3" data-duration="600"></audio>
      <p>00:00 Dawn<br>05:00 Noon</p></article>
      <article>00:00 Unrelated<br>02:00 Bonus</article>
    '''));
    final files = await adapter.loadTracks(readerRef);
    expect(files.map((f) => f['title']), ['Dawn', 'Noon']);
    expect(files.map((f) => f['duration']), [300, 300]);
    expect(files.map((f) => f['hash']).toSet(), hasLength(1));
  });

  test('single Opus file keeps transcript requests on its media ID and chapter-relative time', () async {
    final dio = netClient(info: {
      'g': 'Tracklist<br>00:00 Dawn<br>00:30 Day',
      'h': [
        {'a': 'Disc', 'b': [{'a':'m1','b':'Audio','c':60}]},
      ],
    }, transcript: (id) async {
      expect(id, 'm1');
      return {'b': [{'a':0,'b':'before'}, {'a':32,'b':'during'}, {'a':60,'b':'after'}]};
    });
    final files = await AsmrHentaiNetSourceAdapter(dio: dio).loadTracks(netRef);
    final last = files.single['children'].last;
    expect(last['title'], 'Day');
    final subtitle = await SourceSubtitleService(dio: dio).load(AudioTrack(
      title: last['title'], id: 'part', url: last['mediaStreamUrl'],
      sourceWorkId: netRef.localId, sourceKey: netRef.source.id, sourceTrackId: last['sourceTrackId'],
      startOffset: const Duration(seconds: 30), endOffset: const Duration(seconds: 60),
    ));
    expect(subtitle!.lyrics.single.startTime, const Duration(seconds: 2));
    expect(subtitle.lyrics.single.text, 'during');
  });

  test('JapaneseASMR excludes page clocks but preserves saved chapter slots', () async {
    final adapter = JapaneseAsmrSourceAdapter(dio: fixtureClient(japanesePage));
    final files = await adapter.loadTracks(japaneseRef);
    expect(files.map((f) => f['title']), ['Rain', 'Garden', 'Wind']);
    expect(files.map((f) => f['sourceTrackId']), ['chapter-1', 'chapter-3', 'chapter-4']);
    expect(files.map((f) => f['startOffset']), [0, 240, 480]);
    expect(files.map((f) => f['duration']), [240, 240, 270]);
    expect(files.map((f) => f['hash']).toSet(), hasLength(1));
    expect(files.first['headers'], {
      'Referer': japaneseRef.detailUrl,
      'Origin': JapaneseAsmrSourceAdapter.baseUrl,
      'User-Agent': 'Hiraukan/3.8 UnifiedSources',
    });
  });

  test('JapaneseASMR accepts a real one-second chapter, not an orphan timestamp', () {
    const html = '''
      <style>
        /* 00:00:02 stylesheet */
      </style>
      <p>00:00:03</p><div>Next post</div>
      <p>00:00:04 Subscribe</p>
      <table>
        <tr><td>00:00:00</td><td>Chime</td></tr>
        <tr><td>00:00:01</td><td>River</td></tr>
        <tr><td>00:00:05</td><td></td></tr>
        <tr><td>00:00:06</td><td>GMT")}}function m(b){window.location.hostname</td></tr>
        <tr><td>00:00:07</td><td>&lt;script&gt;bad()&lt;/script&gt;</td></tr>
        <tr hidden><td>00:00:08</td><td>Hidden</td></tr>
        <tr><td>00:00:09</td><td>Third</td></tr>
        <tr><td>00:00:12</td><td>Past the end</td></tr>
      </table>
      <div class="ad"><table><tr><td>00:00:10</td><td>Sale</td></tr></table></div>
      <p>Total duration: 00:00:11</p>
    ''';
    final chapters = JapaneseAsmrPageParser.chapters(html, totalDurationSeconds: 11);
    expect(chapters.map((c) => c.title), ['Chime', 'River', 'Third']);
    expect(chapters.map((c) => c.durationSeconds), [1, 8, 2]);
  });

  test('JapaneseASMR reads paired player links and ignores empty controls', () {
    const html = '''
      <div class="plyr-chapter-playlist">
        <a href="#">00:00:00</a><a href="#">Dawn</a>
        <a href="#">00:01:00</a><a href="#">Morning</a>
        <a href="#">00:02:00</a>
      </div>
      <footer>Newsletter</footer>
    ''';
    final chapters = JapaneseAsmrPageParser.chapters(html);
    expect(chapters.map((c) => c.title), ['Dawn', 'Morning']);
    expect(chapters.last.durationSeconds, isNull);
  });

  test('JapaneseASMR deduplicates only known tag pairs and strips repeated credits', () async {
    final detail = await JapaneseAsmrSourceAdapter(
      dio: fixtureClient(japanesePage),
    ).loadDetail(japaneseRef);
    expect((detail.title, detail.description), ('Evening rain', 'A quiet evening.'));
    expect((detail.age, detail.duration), ('R15', 750));
    expect((detail.name, detail.release), ('Studio A', '2026-09-10'));
    expect(detail.vas!.single.name, 'Nara');
    expect(detail.tags!.map((tag) => tag.name), [
      'Ear Licking',
      'Whispering',
      'Healing',
      'Ear Cleaning',
    ]);
  });

  test(
    'JapaneseASMR skips script metadata and does not name a stream after its playlist',
    () async {
      const html = '''
      <title>Still water</title>
      <meta name="description" content="window.location.hostname">
      <script>
        [260913][Fake] Fake
        CV: Fake
      </script>
      <p>[260231][River] Still water [RJ123456]</p><p>CV:</p>
      <div>Player 1</div>
      <audio src="https://v.weeab0o.xyz/RJ123456.m3u8"></audio>
    ''';
      final adapter = JapaneseAsmrSourceAdapter(dio: fixtureClient(html));
      final detail = await adapter.loadDetail(japaneseRef);
      expect([
        detail.release,
        detail.vas,
        detail.description,
        detail.duration,
        detail.age,
      ], everyElement(isNull));
      final files = await adapter.loadTracks(japaneseRef);
      expect((files.single['title'], files.single['sourceTrackId']), ('Still water', 'full'));
    },
  );

  test('JapaneseASMR ignores foreign media before sending provider headers', () async {
    final dio = fixtureClient('''
      <p>RJ123456</p>
      <audio src="https://v.weeab0o.xyz.invalid/offer.mp3"></audio>
      <audio src="https://v.weeab0o.xyz/real.mp3"></audio>
    ''');
    final requests = <RequestOptions>[];
    dio.interceptors.insert(
      0,
      InterceptorsWrapper(
        onRequest: (request, handler) {
          requests.add(request);
          handler.next(request);
        },
      ),
    );
    final files = await JapaneseAsmrSourceAdapter(dio: dio).loadTracks(japaneseRef);
    expect(files.single['mediaStreamUrl'], 'https://v.weeab0o.xyz/real.mp3');
    expect(requests.map((r) => r.uri.host), ['japaneseasmr.com', 'v.weeab0o.xyz']);
    for (final request in requests) {
      expect(request.followRedirects, isFalse);
      expect(request.headers.keys.map((k) => k.toLowerCase()), isNot(contains('authorization')));
      expect(request.headers.keys.map((k) => k.toLowerCase()), isNot(contains('cookie')));
    }
  });

  test('JapaneseASMR keeps the matching player URL when it is only in script', () async {
    final adapter = JapaneseAsmrSourceAdapter(
      dio: fixtureClient(r'''
      <p>RJ123456</p>
      <script>
        var ad = "https://v.weeab0o.xyz/RJ654321.m3u8";
        var src = "https:\/\/v.weeab0o.xyz\/RJ123456.m3u8";
      </script>
    '''),
    );
    final files = await adapter.loadTracks(japaneseRef);
    expect(files.single['mediaStreamUrl'], 'https://v.weeab0o.xyz/RJ123456.m3u8');
  });

  test('JapaneseASMR snapshot RJ01683949 supplies credits and a single stream offline', () async {
    final item = JapaneseAsmrLastKnownGood.candidates().singleWhere(
      (item) => item.ref.localId == 'RJ01683949',
    );
    final adapter = JapaneseAsmrSourceAdapter(dio: fixtureClient(''));
    final detail = await adapter.loadDetail(item.ref);
    expect((detail.name, detail.release), ('オトヨメ', '2026-09-12'));
    expect(detail.vas!.single.name, 'Yuka Hinata');
    expect([detail.age, detail.description, detail.duration], everyElement(isNull));
    final files = await adapter.loadTracks(item.ref);
    expect(files.single['mediaStreamUrl'], 'https://v.weeab0o.xyz/RJ01683949.m3u8');
    expect(files.single['sourceTrackId'], 'full');
    expect(files.single['title'], detail.title);
    expect(files.single['headers']['Referer'], item.ref.detailUrl);
  });

  test('ASMR Hentai shares concurrent Info but refreshes completed detail', () async {
    final info = {...netInfo};
    final dio = netClient(info: info);
    var requests = 0;
    dio.interceptors.insert(0, InterceptorsWrapper(onRequest: (request, handler) {
      requests++;
      handler.next(request);
    }));
    final adapter = AsmrHentaiNetSourceAdapter(dio: dio);
    final first = adapter.loadDetail(netRef);
    final files = adapter.loadTracks(netRef);
    expect((await first).title, netInfo['b']);
    expect(await files, isNotEmpty);
    expect(requests, 1);
    info['b'] = 'Updated title';
    expect((await adapter.loadDetail(netRef)).title, 'Updated title');
    expect(requests, 2);
  });

  test('ASMR Hentai separates labeled credits without changing media IDs', () async {
    final adapter = AsmrHentaiNetSourceAdapter(dio: netClient());
    final detail = await adapter.loadDetail(netRef);
    expect(detail.vas!.map((v) => v.name), ['Nara', 'Aoi']);
    expect(detail.description, (netInfo['g'] as String).split('<br>').last);
    expect(detail.tags!.map((t) => t.name), ['Rain', 'Stereo']);
    expect(
      (detail.release, detail.age, detail.name, detail.duration),
      ('2026-09-08', 'R15', 'Studio B', 360),
    );
    final files = await adapter.loadTracks(netRef);
    expect(files.map((f) => f['title']), ['Dusk', 'a_nk0', 'Bell & wind']);
    expect(files.map((f) => f['sourceTrackId']), ['a_one', 'a_nk0', 'a_end']);
    expect(files[1]['hash'], 'asmr_hentai_net:RJ123456:a_nk0');
    expect(files[1]['mediaStreamUrl'], endsWith('/RJ123456/a_nk0.opus'));
    expect(files[1]['headers'].keys, unorderedEquals(['Referer', 'Origin', 'User-Agent']));
  });

  test('ASMR Hentai keeps unlabeled narrative and omits incomplete totals', () async {
    const story = 'A voice actor reads a story. She writes CV: Nara in a notebook.';
    final adapter = AsmrHentaiNetSourceAdapter(
      dio: netClient(
        info: {
          'b': 'Short story',
          'g': story,
          'h': [
            {
              'b': [
                {'a': 'a_nk0', 'b': 'The book', 'c': 35},
                {'a': 'a_two', 'c': -1},
                {'a': '', 'c': 100},
              ],
            },
          ],
        },
      ),
    );
    final detail = await adapter.loadDetail(netRef);
    expect(detail.description, story);
    expect([
      detail.vas,
      detail.age,
      detail.release,
      detail.duration,
      detail.tags,
    ], everyElement(isNull));
    final tracks = await adapter.loadTracks(netRef);
    expect(tracks.map((f) => f['title']), ['The book', 'a_two']);
    expect(tracks.first['sourceTrackId'], 'a_nk0');
    expect(tracks.last.containsKey('duration'), isFalse);
  });

  test('ASMR Hentai recognizes explicit Japanese credits without swallowing the story', () async {
    final detail = await AsmrHentaiNetSourceAdapter(
      dio: netClient(info: {'b': 'Rain', 'g': '雨の音。\n声優：葵\n\n雨の後。'}),
    ).loadDetail(netRef);
    expect(detail.vas!.single.name, '葵');
    expect(detail.description, '雨の音。\n\n雨の後。');
  });

  test('ASMR Hentai does not guess a total across alternative folders', () async {
    final adapter = AsmrHentaiNetSourceAdapter(
      dio: netClient(
        info: {
          'b': 'Rain',
          'd': 'unknown',
          'e': 1788825600000,
          'g': 'VA: Aoi<br>A quiet room.',
          'h': [
            {
              'a': 'Mix A',
              'b': [
                {'a': 'a_1', 'c': 100},
              ],
            },
            {
              'a': 'Mix B',
              'b': [
                {'a': 'a_2', 'c': 110},
              ],
            },
          ],
        },
      ),
    );
    final detail = await adapter.loadDetail(netRef);
    expect([detail.age, detail.release, detail.duration], everyElement(isNull));
    expect(detail.vas!.single.name, 'Aoi');
    expect(detail.description, 'A quiet room.');
    expect(detail.children!.map((c) => c.title), ['Mix A', 'Mix B']);
  });

  test('JapaneseASMR restores zero-padded streams without accepting a different RJ', () async {
    final item = JapaneseAsmrLastKnownGood.candidates().singleWhere(
      (item) => item.ref.localId == 'RJ01683949',
    );
    final restored = item.ref.copyWith(canonicalId: 'RJ1683949');
    const expected = 'https://v.weeab0o.xyz/RJ01683949.m3u8';
    for (final page in [
      '',
      '''
        <title>Rain [RJ01683949]</title>
        <audio src="https://v.weeab0o.xyz/RJ01683948.m3u8"></audio>
        <script>var src = "$expected";</script>
      ''',
    ]) {
      final files = await JapaneseAsmrSourceAdapter(dio: fixtureClient(page)).loadTracks(restored);
      expect(files.single['mediaStreamUrl'], expected);
      expect(files.single['sourceTrackId'], 'full');
      expect(files.single['title'], isNot(contains('RJ01683949')));
    }
  });

  test('JapaneseASMR keeps player labels out of credits and ignores CSS-hidden rows', () async {
    const html = '''
      <article>
        <p>RJ123456</p>
        <script>
          const ad = "&#99999999;";
        </script>
        <p style="display: none">CV: Sponsor</p>
        <table>
          <tr><td>00:00:00</td><td>Duration: 00:01</td></tr>
          <tr style="display:none!important"><td>00:00:01</td><td>Promo</td></tr>
          <tr><td>00:01:00</td><td><a href="/tag/end/">CV: Finale</a></td></tr>
        </table>
        <audio src="https://v.weeab0o.xyz/RJ123456.m3u8"></audio>
      </article>
    ''';
    final adapter = JapaneseAsmrSourceAdapter(dio: fixtureClient(html));
    final detail = await adapter.loadDetail(japaneseRef);
    expect([detail.vas, detail.tags, detail.duration], everyElement(isNull));
    final files = await adapter.loadTracks(japaneseRef);
    expect(files.map((file) => file['title']), ['Duration: 00:01', 'CV: Finale']);
    expect(files.map((file) => file['duration']), [60, null]);
  });

  test('ASMR Hentai malformed display entities cannot break playback', () async {
    final adapter = AsmrHentaiNetSourceAdapter(
      dio: netClient(
        info: {
          'h': [
            {
              'b': [
                {'a': 'a_nk0', 'b': '&#99999999;', 'c': 15},
              ],
            },
          ],
        },
      ),
    );
    final track = (await adapter.loadTracks(netRef)).single;
    expect(track['title'], 'a_nk0');
    expect(track['mediaStreamUrl'], endsWith('/RJ123456/a_nk0.opus'));
  });

  test('ASMR Hentai transcript requests never forward a restored URL or its query', () async {
    final requests = <RequestOptions>[];
    final dio = netClient(transcript: (_) async => netTranscript);
    dio.interceptors.insert(
      0,
      InterceptorsWrapper(
        onRequest: (request, handler) {
          requests.add(request);
          handler.next(request);
        },
      ),
    );
    const track = AudioTrack(
      id: 'old',
      title: 'Rain',
      url: 'https://newapi.asmrhentai.net/storage/RJ123456/a_nk0.opus',
      sourceKey: 'asmr_hentai_net',
      sourceWorkId: 'https://asmrhentai.net/RJ123456?session=private',
      sourceTrackId: 'a_nk0',
    );
    final service = SourceSubtitleService(dio: dio);
    final result = await service.load(track);
    final request = requests.single;
    expect(request.uri.origin, AsmrHentaiNetSourceAdapter.apiBaseUrl);
    expect(request.followRedirects, isFalse);
    expect(request.headers.keys.map((k) => k.toLowerCase()), isNot(contains('authorization')));
    expect(request.headers.keys.map((k) => k.toLowerCase()), isNot(contains('cookie')));
    expect(AsmrHentaiApiCodec.decode(request.data as List<int>), {
      'a': 'ja',
      'b': 'RJ123456',
      'c': 'a_nk0',
    });
    expect(result!.sourceUri, 'source://asmr_hentai_net/RJ123456/a_nk0');
    expect(await service.load(track.copyWith(sourceTrackId: 'a_nk0?session=private')), isNull);
    expect(requests, hasLength(1));
  });

  test('JapaneseASMR parser reads real chapter-style metadata', () {
    const html = '''
      <html>
        <head>
          <meta property="og:title" content="Chapter Work – Japanese ASMR">
          <meta property="og:image" content="/cover.jpg">
        </head>
        <body>
          <p>[260913][Another] Chapter Work [RJ01717942]</p>
          <p>CV: Kosuzu Momoka, Second Voice</p>
          <div>Player 1</div>
          <iframe src="/embed/player-one"></iframe>
          <table>
            <tr><td>00:00:00</td><td>track1_First</td></tr>
            <tr><td>00:04:18</td><td>track2_Second</td></tr>
            <tr><td>00:11:23</td><td>track3_Third</td></tr>
          </table>
          <p>総再生時間: 1時間19分38秒</p>
          <a href="/tag/ear-cleaning/">Ear Cleaning</a>
          <div>Video Ads</div>
          <iframe src="https://ads.example.test/video-player"></iframe>
        </body>
      </html>
    ''';

    expect(JapaneseAsmrPageParser.canonicalId(html), 'RJ01717942');
    expect(
      JapaneseAsmrPageParser.title(
        html,
        canonical: 'RJ01717942',
      ),
      'Chapter Work',
    );
    expect(JapaneseAsmrPageParser.circle(html), 'Another');
    expect(JapaneseAsmrPageParser.releaseDate(html), '2026-09-13');
    expect(
      JapaneseAsmrPageParser.voiceActors(html),
      ['Kosuzu Momoka', 'Second Voice'],
    );
    expect(JapaneseAsmrPageParser.tags(html), contains('Ear Cleaning'));
    expect(JapaneseAsmrPageParser.totalDurationSeconds(html), 4778);

    final chapters = JapaneseAsmrPageParser.chapters(
      html,
      totalDurationSeconds: 4778,
    );
    expect(chapters, hasLength(3));
    expect(chapters[0].startSeconds, 0);
    expect(chapters[0].endSeconds, 258);
    expect(chapters[1].startSeconds, 258);
    expect(chapters[1].endSeconds, 683);
    expect(chapters[1].durationSeconds, 425);
    expect(chapters[2].endSeconds, 4778);

    expect(
      JapaneseAsmrPageParser.embeddedPlayerUrls(
        html,
        Uri.parse('https://japaneseasmr.com/150698/'),
      ),
      ['https://japaneseasmr.com/embed/player-one'],
    );
  });

  test('JapaneseASMR gateway retries HTTPS and HTTP upstream variants', () {
    expect(
      JapaneseAsmrGatewayParser.gatewayUrls('https://japaneseasmr.com/'),
      <String>[
        'https://r.jina.ai/https://japaneseasmr.com/',
        'https://r.jina.ai/http://japaneseasmr.com/',
      ],
    );
  });

  test('JapaneseASMR verified LKG stays browsable and playable', () {
    final items = JapaneseAsmrLastKnownGood.candidates();
    expect(items, hasLength(104));
    expect(items.first.ref.localId, 'RJ01717942');
    expect(items.first.ref.detailUrl, 'https://japaneseasmr.com/150698/');
    expect(items.length, greaterThan(100));

    final detail = JapaneseAsmrLastKnownGood.detailMarkdown(
      'https://japaneseasmr.com/150698/',
    );
    expect(detail, isNotNull);
    final normalized = JapaneseAsmrGatewayParser.normalizeDetail(detail!);
    expect(
      SourceHtmlParser.extractPlayableUrls(normalized),
      contains('https://v.weeab0o.xyz/RJ01717942.m3u8'),
    );
  });

  test('JapaneseASMR snapshot is only used after direct and gateway fail', () async {
    final requests = <Uri>[];
    final adapter = JapaneseAsmrSourceAdapter(
      dio: _catalogClient((uri) {
        requests.add(uri);
        return '';
      }),
    );

    final first = await adapter.search(keyword: '', page: 1, pageSize: 40);
    final third = await adapter.search(keyword: '', page: 3, pageSize: 40);

    expect(requests.first.toString(), 'https://japaneseasmr.com/');
    expect(requests.last.host, 'r.jina.ai');
    expect(first.isSnapshot, isTrue);
    expect(third.isSnapshot, isTrue);
    expect(first.items, hasLength(40));
    expect(first.totalCount, 104);
    expect(first.hasMore, isTrue);
    expect(third.items, hasLength(24));
    expect(third.totalCount, 104);
    expect(third.hasMore, isFalse);
  });

  test('JapaneseASMR fills logical pages in card order across uneven pages', () async {
    final requests = <String>[];
    final adapter = JapaneseAsmrSourceAdapter(
      dio: _catalogClient((uri) {
        requests.add(uri.toString());
        return switch (uri.path) {
          '/' => _japaneseCards(['RJ100000', 'RJ100009', 'RJ100008'], next: 2),
          '/page/2/' => _japaneseCards(['RJ00100008', 'RJ100007', 'RJ100006', 'RJ100005'], next: 3),
          '/page/3/' => _japaneseCards(['RJ100004', 'RJ100003']),
          _ => '',
        };
      }),
    );
    final a = await adapter.search(keyword: '', page: 1, pageSize: 5);
    expect(a.isSnapshot, isFalse);
    expect(a.items.map((c) => c.ref.canonicalId), [
      'RJ100000',
      'RJ100009',
      'RJ100008',
      'RJ100007',
      'RJ100006',
    ]);
    expect(a.hasMore, isTrue);
    expect(requests, ['https://japaneseasmr.com/', 'https://japaneseasmr.com/page/2/']);
    final b = await adapter.search(keyword: '', page: 2, pageSize: 5);
    expect(b.items.map((c) => c.ref.canonicalId), ['RJ100005', 'RJ100004', 'RJ100003']);
    expect(requests, hasLength(3));
    expect(b.hasMore, isFalse);
    expect(b.totalCount, 8);
  });

  test('JapaneseASMR snapshot health and cursor are isolated from combined browse', () async {
    var online = false;
    final adapter = JapaneseAsmrSourceAdapter(
      dio: _catalogClient(
        (uri) => online ? _japaneseCards(['RJ100000', 'RJ100001', 'RJ100002']) : '',
      ),
    );
    final service = UnifiedSourceService(
      adapters: [adapter],
      registry: UnifiedSourceRegistry.instance,
    );
    addTearDown(service.registry.clear);
    Future<UnifiedSearchPage> read(int page, {bool combined = false}) => service.search(
      keyword: '',
      page: page,
      pageSize: 2,
      enabledSources: combined ? null : {adapter.kind},
    );
    final offline = await read(1);
    expect(offline.health[adapter.kind], UnifiedSourceHealth.degraded);
    online = true;
    expect((await read(1, combined: true)).health[adapter.kind], UnifiedSourceHealth.healthy);
    final continuation = await read(2);
    expect(continuation.health[adapter.kind], UnifiedSourceHealth.degraded);
    expect(continuation.works.first.sourceId, JapaneseAsmrLastKnownGood.entries[2].rj);
    final fresh = await read(1);
    expect(fresh.health[adapter.kind], UnifiedSourceHealth.healthy);
    expect(fresh.works.first.sourceId, 'RJ100000');
  });

  test('JapaneseASMR keyword search requests the actual query URL', () async {
    final requests = <Uri>[];
    final adapter = JapaneseAsmrSourceAdapter(
      dio: _catalogClient((uri) {
        requests.add(uri);
        return _japaneseCards(['RJ100123'], next: 2);
      }),
    );
    final result = await adapter.search(keyword: 'a & b', page: 1, pageSize: 40);
    expect(requests.single.toString(), 'https://japaneseasmr.com/?s=a+%26+b');
    expect(result.items.single.ref.canonicalId, 'RJ100123');
    expect(result.hasMore, isTrue);
  });

  test('JapaneseASMR cannot splice a snapshot into a live page or loop page one', () async {
    var repeat = false;
    final requests = <Uri>[];
    final adapter = JapaneseAsmrSourceAdapter(
      dio: _catalogClient((uri) {
        requests.add(uri);
        if (!repeat && uri.path != '/') return '';
        return _japaneseCards(['RJ100000', 'RJ100001'], next: repeat && uri.path != '/' ? 3 : 2);
      }),
    );
    final first = await adapter.search(keyword: '', page: 1, pageSize: 2);
    expect(first.hasMore, isTrue);
    await expectLater(adapter.search(keyword: '', page: 2, pageSize: 2), throwsStateError);
    repeat = true;
    await expectLater(adapter.search(keyword: '', page: 2, pageSize: 2), throwsStateError);
    expect(requests.where((uri) => uri.path == '/'), hasLength(1));
    expect(requests.last.path, '/page/2/');
  });

  test('JapaneseASMR does not accept a reader challenge as the next archive', () async {
    final http = _ArchiveHttp((uri) {
      if (uri.path == '/') {
        return ResponseBody.fromString(_japaneseCards(['RJ100000'], next: 2), 200);
      }
      if (uri.host == 'japaneseasmr.com') return ResponseBody.fromString('Denied', 403);
      if (uri.path.startsWith('/https:')) return ResponseBody.fromString('Title: Just a moment...', 200);
      return ResponseBody.fromString('## [Work RJ100001](https://japaneseasmr.com/100001/)', 200);
    });
    final adapter = JapaneseAsmrSourceAdapter(dio: Dio()..httpClientAdapter = http);
    await adapter.search(keyword: '', page: 1, pageSize: 1);
    final second = await adapter.search(keyword: '', page: 2, pageSize: 1);
    expect(second.items.single.ref.canonicalId, 'RJ100001');
    expect(second.isSnapshot, isFalse);
    expect(http.requests.map((r) => r.uri.toString()), [
      'https://japaneseasmr.com/',
      'https://japaneseasmr.com/page/2/',
      ...JapaneseAsmrGatewayParser.gatewayUrls('https://japaneseasmr.com/page/2/'),
    ]);
    for (final request in http.requests) {
      expect(request.followRedirects, isFalse);
      expect(request.headers.keys.map((k) => k.toLowerCase()), isNot(contains('authorization')));
      expect(request.headers.keys.map((k) => k.toLowerCase()), isNot(contains('cookie')));
    }
  });

  test('JapaneseASMR gateway keeps bracketed and image-only archive cards', () async {
    final adapter = JapaneseAsmrSourceAdapter(
      dio: _catalogClient(
        (uri) => uri.host != 'r.jina.ai'
            ? ''
            : '''
## [Sample [A]](https://japaneseasmr.com/100000/)
[![Image](https://pic.weeabo0.xyz/RJ100000_img_main.jpg)](https://japaneseasmr.com/100000/)
**[260910][Studio] Work [RJ100000]**

[![Image](https://pic.weeabo0.xyz/RJ100001_img_main.jpg)](https://japaneseasmr.com/100001/)
**[260910][Studio] Sequel to RJ100000 [RJ100001]**

[![Sidebar](https://pic.weeabo0.xyz/RJ100003_img_main.jpg)](https://japaneseasmr.com/100003/)

## Posts pagination
[![Other](https://pic.weeabo0.xyz/RJ100002_img_main.jpg)](https://japaneseasmr.com/100002/)
''',
      ),
    );
    final page = await adapter.search(keyword: '', page: 1, pageSize: 40);
    expect(page.items.map((c) => c.ref.canonicalId), ['RJ100000', 'RJ100001']);
    expect(page.items.first.work.title, 'Sample [A]');
    expect(page.items.last.ref.detailUrl, 'https://japaneseasmr.com/100001/');
  });

  test('JapaneseASMR uses only archive permalinks and the current work code', () async {
    final adapter = JapaneseAsmrSourceAdapter(
      dio: fixtureClient('''
      <li class="site-archive-post">
        <h2><a href="https://japanesewww.asmr.com/123456/">Unrelated RJ123456</a></h2>
      </li>
      <li class="site-archive-post">
        <h2><a href="/222222/">Sequel to RJ100000</a></h2>
        <strong>[260910][Studio] Sequel to RJ100000 [RJ100001]</strong>
      </li>
    '''),
    );
    final page = await adapter.search(keyword: '', page: 1, pageSize: 40);
    expect(page.items.single.ref.canonicalId, 'RJ100001');
    expect(page.items.single.ref.detailUrl, 'https://japaneseasmr.com/222222/');
  });

  test('ASMR+18 buffers unique category rows without rescanning the prefix', () async {
    final paths = <String>[];
    final adapter = Asmr18SourceAdapter(
      dio: _catalogClient((uri) {
        paths.add(uri.path);
        final category = uri.pathSegments.first;
        final n = int.tryParse(uri.pathSegments.elementAtOrNull(2) ?? '') ?? 1;
        final codes = switch (category) {
          'boys' => ['rj${100000 + n}', 'rj${200000 + n}'],
          'girls' => ['rj00${100000 + n}', 'bj${200000 + n}'],
          _ => ['rj${300000 + n}'],
        };
        return '${codes.map((id) => '<a href="/$category/$id/">Work</a>').join()}'
            '<a href="/$category/page/${n + 1}/">Next</a>';
      }),
    );
    for (var i = 1; i <= 12; i++) {
      final page = await adapter.search(keyword: '', page: i, pageSize: 4);
      expect(page.items.map((c) => c.ref.canonicalId), [
        'RJ${100000 + i}',
        'RJ${200000 + i}',
        'BJ${200000 + i}',
        'RJ${300000 + i}',
      ]);
      expect(page.hasMore, isTrue);
    }
    expect(paths.length, 36);
    expect(paths.toSet(), hasLength(36));
  });

  test('ASMR+18 reports a missing category and bounds a cold deep jump', () async {
    var requests = 0;
    final adapter = Asmr18SourceAdapter(
      dio: _catalogClient((uri) {
        requests++;
        if (uri.path.startsWith('/girls/')) return '';
        final page = int.tryParse(uri.pathSegments.elementAtOrNull(2) ?? '') ?? 1;
        return '<a href="/boys/rj${100000 + page}/">Work</a>'
            '<a href="/boys/page/${page + 1}/">Next</a>';
      }),
    );
    final first = await adapter.search(keyword: '', page: 1, pageSize: 1);
    expect(first.isPartial, isTrue);
    expect(requests, 3);
    await expectLater(adapter.search(keyword: '', page: 900, pageSize: 40), throwsStateError);
    expect(requests, lessThanOrEqualTo(11));
  });

  test('Discover refresh replaces the old count and rejects missing catalog data', () async {
    var count = 1;
    final client = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) {
            handler.resolve(
              Response<List<int>>(
                requestOptions: request,
                statusCode: 200,
                data: AsmrHentaiApiCodec.encode({
                  'b': [
                    for (var i = 0; i < count; i++) {'a': 'RJ${100000 + i}'},
                  ],
                  'c': 1,
                }),
              ),
            );
          },
        ),
      );
    final adapter = AsmrHentaiNetSourceAdapter(dio: client);
    Future<SourceSearchPage> refresh() => adapter.search(keyword: '', page: 1, pageSize: 1);
    expect((await refresh()).hasMore, isFalse);
    count = 2;
    expect((await refresh()).hasMore, isTrue);
    count = 0;
    await expectLater(refresh(), throwsFormatException);
  });

  test('A superseded Discover response cannot overwrite the newer count', () async {
    final started = Completer<void>();
    final resume = Completer<void>();
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (req, handler) async {
            final old = !started.isCompleted;
            if (old) {
              started.complete();
              await resume.future;
            }
            handler.resolve(
              Response<List<int>>(
                requestOptions: req,
                statusCode: 200,
                data: AsmrHentaiApiCodec.encode({
                  'b': [
                    {'a': 'RJ100000'},
                    if (!old) {'a': 'RJ100001'},
                  ],
                  'c': 1,
                }),
              ),
            );
          },
        ),
      );
    final adapter = AsmrHentaiNetSourceAdapter(dio: dio);
    Future<SourceSearchPage> refresh() => adapter.search(keyword: '', page: 1, pageSize: 1);
    final first = refresh();
    await started.future;
    expect((await refresh()).totalCount, 2);
    resume.complete();
    await first;
    expect(adapter.knownTotalCount(''), 2);
  });

  test('EroVoice does not treat a missing feed as a successful refresh', () async {
    final adapter = EroVoiceSourceAdapter(dio: fixtureClient('{}'));
    await expectLater(adapter.search(keyword: '', page: 1, pageSize: 40), throwsFormatException);
  });

  test('HentaiASMR pages count usable works, not a fixed number of posts', () async {
    final adapter = HentaiAsmrSourceAdapter(
      dio: _catalogClient((uri) {
        final first = uri.path == '/';
        return '<a href="/video-1.html">Video</a>'
            '${List.generate(first ? 17 : 8, (i) => '<a href="/rj${100000 + i + (first ? 0 : 17)}.html">Work</a>').join()}'
            '${first ? '<a href="/page/2/">Next</a>' : ''}';
      }),
    );
    final a = await adapter.search(keyword: '', page: 1, pageSize: 20);
    final b = await adapter.search(keyword: '', page: 2, pageSize: 20);
    expect(
      [...a.items, ...b.items].map((c) => c.ref.canonicalId),
      List.generate(25, (i) => 'RJ${100000 + i}'),
    );
    expect(b.hasMore, isFalse);
  });

  test('HentaiASMR advances past a fully overlapping numbered archive page', () async {
    final paths = <String>[];
    final adapter = HentaiAsmrSourceAdapter(
      dio: _catalogClient((uri) {
        paths.add(uri.path);
        final n = int.tryParse(uri.pathSegments.elementAtOrNull(1) ?? '') ?? 1;
        return '<a class="current">$n</a>'
            '<a href="/rj${n == 3 ? 100003 : 100001}.html">Work</a>'
            '${n == 1 ? '<a href="/rj100002.html">Second</a>' : ''}'
            '${n < 3 ? '<a href="/page/${n + 1}/">Next</a>' : ''}';
      }),
    );
    final page = await adapter.search(keyword: '', page: 1, pageSize: 3);
    expect(page.items.map((c) => c.ref.canonicalId), ['RJ100001', 'RJ100002', 'RJ100003']);
    expect(paths, ['/', '/page/2', '/page/3']);
  });

  test('HentaiASMR fills two 40-work pages without requesting redirecting archive URLs', () async {
    final http = _ArchiveHttp((uri) {
      if (uri.path != '/' && uri.path.endsWith('/')) {
        return ResponseBody.fromString(
          '',
          301,
          headers: {
            'location': [uri.path.substring(0, uri.path.length - 1)],
          },
        );
      }
      final n = uri.path == '/' ? 1 : int.parse(uri.pathSegments.last);
      final start = 100000 + (n - 1) * 13;
      return ResponseBody.fromString(
        '<a class="current">$n</a>'
        '${List.generate(14, (i) => '<a href="/RJ${start + i}.html">Work</a>').join()}'
        '<a href="/page/${n + 1}">Next</a>',
        200,
      );
    });
    final adapter = HentaiAsmrSourceAdapter(dio: Dio()..httpClientAdapter = http);
    final first = await adapter.search(keyword: '', page: 1, pageSize: 40);
    expect(first.items, hasLength(40));
    final next = await adapter.search(keyword: '', page: 2, pageSize: 40);
    expect(
      [...first.items, ...next.items].map((c) => c.ref.canonicalId),
      List.generate(80, (i) => 'RJ${100000 + i}'),
    );
    expect(http.requests.map((r) => r.uri.path), ['/', for (var n = 2; n <= 7; n++) '/page/$n']);
  });

  test('HentaiASMR keyword pagination keeps the encoded query on canonical pages', () async {
    final urls = <String>[];
    final adapter = HentaiAsmrSourceAdapter(
      dio: _catalogClient((uri) {
        urls.add(uri.toString());
        return '<a href="/RJ100001.html">Work</a><a href="/page/2?s=x">Next</a>';
      }),
    );
    await adapter.search(keyword: 'a & b', page: 1, pageSize: 15);
    expect(urls, ['https://hentaiasmr.moe/?s=a+%26+b', 'https://hentaiasmr.moe/page/2?s=a+%26+b']);
  });

  test('HentaiASMR blocks unsafe redirects and marks an interrupted prefix degraded', () async {
    for (final target in ['https://other.test/path', 'http://hentaiasmr.moe/page/2']) {
      var redirectFirst = false;
      final http = _ArchiveHttp((uri) {
        if (uri.path == '/' && !redirectFirst) {
          return ResponseBody.fromString(
            '<a href="/RJ100000.html">Work</a><a href="/page/2">Next</a>',
            200,
          );
        }
        return ResponseBody.fromString(
          '<a href="/RJ999999.html">Wrong</a>',
          302,
          headers: {
            'location': [target],
          },
        );
      });
      final adapter = HentaiAsmrSourceAdapter(dio: Dio()..httpClientAdapter = http);
      final result = await adapter.search(keyword: '', page: 1, pageSize: 40);
      expect(result.items.single.ref.canonicalId, 'RJ100000');
      expect(result.isPartial, isTrue);
      expect(result.hasMore, isFalse);
      redirectFirst = true;
      await expectLater(
        adapter.search(keyword: '', page: 1, pageSize: 40),
        throwsA(isA<DioException>()),
      );
      expect(http.requests.map((r) => r.uri.path), ['/', '/page/2', '/']);
      for (final req in http.requests) {
        expect(req.followRedirects, isFalse);
        expect(req.uri.origin, HentaiAsmrSourceAdapter.baseUrl);
        expect(req.headers.keys.map((k) => k.toLowerCase()), isNot(contains('authorization')));
        expect(req.headers.keys.map((k) => k.toLowerCase()), isNot(contains('cookie')));
      }
    }
  });

  test('HentaiASMR reader isolates headers and rejects redirects, challenges and wrong pages', () async {
    const root = '<link rel="canonical" href="https://hentaiasmr.moe">';
    const first = '<a class="current">1</a>';
    const work = '<a href="/RJ100000.html"><img src="https://other.test/img.jpg">A</a>';
    final replies = [
      ResponseBody.fromString('$root$first$work', 302, headers: {
        'location': ['https://other.test/'],
      }),
      ResponseBody.fromString('Just a moment...', 200),
      ResponseBody.fromString('$root<a class="current">2</a>$work', 200),
      ResponseBody.fromString('$first$work', 200),
      ResponseBody.fromString('$root$first$work<a href="https://other.test/RJ100001.html">B</a>', 200),
    ];
    final http = _ArchiveHttp((uri) => replies.removeAt(0));
    final dio = Dio(BaseOptions(headers: {'X-Provider-Only': 'fixture'}))..httpClientAdapter = http;
    final adapter = HentaiAsmrSourceAdapter(dio: dio);
    Future<SourceSearchPage> read() => adapter.browse(page: 1, pageSize: 40, feed: 'reader');
    await expectLater(read(), throwsA(isA<DioException>()));
    for (var i = 0; i < 3; i++) {
      await expectLater(read(), throwsFormatException);
    }
    final item = (await read()).items.single;
    expect(item.ref.detailUrl, 'https://hentaiasmr.moe/RJ100000.html');
    expect(item.ref.coverUrl, isNull);
    for (final request in http.requests) {
      expect(request.uri.toString(), 'https://r.jina.ai/https://hentaiasmr.moe/');
      expect(request.followRedirects, isFalse);
      expect(request.headers.keys.map((k) => k.toLowerCase()),
          unorderedEquals(['user-agent', 'accept', 'x-return-format']));
      expect(request.headers['X-Return-Format'], 'html');
    }
  });

  group('HentaiASMR public detail', () {
    const origin = HentaiAsmrSourceAdapter.baseUrl;
    late _ArchiveHttp http;
    late HentaiAsmrSourceAdapter adapter;
    late ResponseBody reply;

    ResponseBody page(String body) => ResponseBody.fromString(body, 200, headers: {
      'content-type': ['text/plain; charset=utf-8'],
    });

    setUp(() {
      reply = page(readerDetail);
      http = _ArchiveHttp((uri) => uri.host == 'r.jina.ai' ? reply : ResponseBody.fromString('', 403));
      final dio = Dio(BaseOptions(headers: {'Cookie': 'fixture', 'Authorization': 'fixture'}))
        ..httpClientAdapter = http
        ..interceptors.add(InterceptorsWrapper(onRequest: (r, h) {
          r.headers['X-Provider-Only'] = 'fixture';
          h.next(r);
        }));
      adapter = HentaiAsmrSourceAdapter(dio: dio);
    });

    Future<HentaiDetailDenied> offer() async {
      try {
        await adapter.loadDetail(readerRef);
        fail('Expected a manual offer');
      } on HentaiDetailDenied catch (value) {
        return value;
      }
    }

    test('only the denied permalink can be sent once, without account or provider headers', () async {
      await expectLater(adapter.search(keyword: 'fixture', page: 1, pageSize: 1), throwsA(isA<DioException>()));
      await expectLater(adapter.loadTracks(readerRef), throwsA(isA<DioException>()));
      final denied = await offer();
      expect(http.requests.map((r) => r.uri.origin), [origin, origin, origin]);
      final work = await denied.read();
      expect(work.sourceUrl, readerRef.detailUrl);
      expect(work.sourceId, readerRef.canonicalId);
      expect(work.images, isNull);
      expect(work.children, hasLength(8));
      await expectLater(denied.read(), throwsFormatException);
      expect(http.requests, hasLength(4));
      final request = http.requests.last;
      expect(request.method, 'GET');
      expect(request.uri.toString(), 'https://r.jina.ai/${readerRef.detailUrl}');
      expect(request.followRedirects, isFalse);
      expect(request.data, isNull);
      expect(request.headers, {
        'User-Agent': 'Hiraukan/3.8 UnifiedSources',
        'Accept': 'text/plain',
        'X-Respond-With': 'html',
        'X-Respond-Timing': 'html',
      });
    });

    test('reader preserves observed catalog punctuation in the denied public permalink', () async {
      final slug = Uri.encodeComponent('【雨】、。「音」『海』・〜！♡♪☆○');
      final url = '$origin/rj01790699-$slug.html';
      final ref = readerRef.copyWith(detailUrl: url);
      reply = page(readerDetail.replaceAll(readerRef.detailUrl, url));
      try {
        await adapter.loadDetail(ref);
        fail('Expected a manual offer');
      } on HentaiDetailDenied catch (denied) {
        expect(http.requests.single.uri.toString(), url);
        expect((await denied.read()).children, hasLength(8));
        await expectLater(denied.read(), throwsFormatException);
      }
      expect(http.requests, hasLength(2));
      final request = http.requests.last;
      expect(request.uri.toString(), 'https://r.jina.ai/$url');
      expect(request.headers.keys.map((k) => k.toLowerCase()),
          unorderedEquals(['user-agent', 'accept', 'x-respond-with', 'x-respond-timing']));
    });

    test('no offer for private, ambiguous, login, search or non-detail links', () async {
      for (final url in [
        'http://hentaiasmr.moe/rj01790699.html',
        'https://hentaiasmr.moe.invalid/rj01790699.html',
        'https://user:password@hentaiasmr.moe/rj01790699.html',
        '$origin/?s=RJ01790699', '$origin/wp-login.php', '$origin/account/rj01790699.html',
        '$origin/rj01790699.html?token=private', '$origin/rj01790699.html#private',
        '$origin/rj01790699-%3Fauth%3Dsecret.html', '$origin/rj01790699-%2Faccount.html',
        for (final suffix in ['【RJ888888】', '♡?token=x', '♪#fragment', '、/account', '【..】',
          '。%2f', '♡\\login', '♪\n', '【\u202e】', '☆@user', '○&token=x'])
          '$origin/rj01790699-${Uri.encodeComponent(suffix)}.html',
        '$origin/account/../rj01790699.html', '$origin/rj01790699%2F',
        '$origin/rj999999.html', '$origin/rj01790699-rj999999.html', '$origin/rj01790699.mp3',
      ]) {
        await expectLater(adapter.loadDetail(readerRef.copyWith(detailUrl: url)),
            throwsA(anyOf(isA<DioException>(), isA<FormatException>())));
      }
      expect(http.requests.every((r) => r.uri.origin == origin), isTrue);
    });

    test('VPN closed and stale offers fail before the reader transport', () async {
      final canceled = await offer();
      canceled.cancel();
      await expectLater(canceled.read(), throwsFormatException);
      final denied = await offer();
      final previous = VpnRoute.blocked;
      addTearDown(() => VpnRoute.blocked = previous);
      VpnRoute.blocked = true;
      await expectLater(denied.read(), throwsA(isA<SocketException>()));
      expect(http.requests.map((r) => r.uri.origin), [origin, origin]);
    });

    test('rejects redirects, denial, wrong MIME and oversized streamed responses', () async {
      for (final invalid in [
        ResponseBody.fromString(readerDetail, 302, headers: {'location': ['https://other.invalid']}),
        ResponseBody.fromString(readerDetail, 403),
        ResponseBody.fromString(readerDetail, 429),
        ResponseBody.fromString(readerDetail, 200, headers: {'content-type': ['application/json']}),
        ResponseBody(Stream.fromIterable([Uint8List(1024 * 1024), Uint8List(1)]), 200,
            headers: {'content-type': ['text/plain']}),
      ]) {
        reply = invalid;
        await expectLater((await offer()).read(), throwsA(anyOf(isA<DioException>(), isA<FormatException>())));
      }
      expect(http.requests, hasLength(10));
      expect(http.requests.every((r) => !r.followRedirects), isTrue);
    });

    test('Jina distinguishes an invalid response from a partial or unsafe playlist', () async {
      const plain = {'content-type': ['text/plain']};
      for (final (response, stage, tracks, urls) in [
        (ResponseBody.fromString('', 200, headers: {...plain, 'location': ['https://other.invalid']}),
            HentaiReaderStage.redirect, 0, 0),
        (ResponseBody.fromBytes([255], 200, headers: plain), HentaiReaderStage.encoding, 0, 0),
        (page(' '), HentaiReaderStage.empty, 0, 0),
        (page(readerDetail.replaceFirst('Rain', 'RJ999999')), HentaiReaderStage.identity, 0, 0),
        (page(readerDetail.replaceAll('playlist.push', 'missing')), HentaiReaderStage.playlist, 0, 0),
        (page(readerDetail.split('playlist.push').take(4).join('playlist.push')),
            HentaiReaderStage.setup, 3, 3),
        (page(readerDetail.replaceFirst('Track 4', 'Track 5')), HentaiReaderStage.track, 3, 4),
        for (final suffix in ['\n', '#fragment', '?token=private'])
          (page(readerDetail.replaceFirst(readerMedia(2), '${readerMedia(2)}$suffix')),
              HentaiReaderStage.cdn, 2, 1),
      ]) {
        reply = response;
        final denied = await offer();
        await expectLater(denied.read(), throwsFormatException);
        expect((denied.status, denied.stage, denied.validTracks, denied.validUrls),
            (200, stage, tracks, urls));
      }
    });

    test('Jina splits HTML class whitespace and never ignores conflicting body IDs', () async {
      for (final space in [' ', '\t', '\n', '\r', '\f']) {
        for (final classes in ['single${space}postid-123456', 'postid-123456${space}single',
          'postid-123456${space}postid-123456']) {
          reply = page(readerDetail.replaceFirst('single postid-123456', classes));
          expect((await (await offer()).read()).children, hasLength(8));
        }
        final data = readerWithoutPostId().replaceFirst('post-123456 type-post', 'post-123456${space}type-post');
        reply = page(data);
        expect((await (await offer()).read()).children, hasLength(8));
        for (final classes in ['single${space}postid-9', 'postid-123456${space}postid-9']) {
          reply = page(data.replaceFirst('class="single"', 'class="$classes"'));
          final denied = await offer();
          await expectLater(denied.read(), throwsFormatException);
          expect(denied.stage, HentaiReaderStage.article);
        }
        reply = page(data.replaceFirst('class="single"', 'class="single${space}login-action-login"'));
        await expectLater((await offer()).read(), throwsA(isA<HentaiAsmrChallenge>()));
      }
    });

    test('Jina without postid requires matching page, main article, player and CDN identities', () async {
      final data = readerWithoutPostId();
      final og = '<meta property="og:url" content="${readerRef.detailUrl}">';
      const shortlink = '<link rel="shortlink" href="$origin/?p=123456">';
      reply = page(data.replaceFirst(og, '$og$og$shortlink'));
      final accepted = await offer();
      expect((await accepted.read()).children, hasLength(8));
      expect((accepted.validTracks, accepted.validUrls, accepted.structure), (8, 8, null));
      for (final (invalid, stage) in [
        (data.replaceFirst(og, ''), HentaiReaderStage.article),
        (data.replaceFirst(og, '$og${shortlink.replaceFirst("123456", "9")}'), HentaiReaderStage.article),
        (data.replaceFirst(og, '$og<meta property="og:url" content="$origin/rj999999.html">'),
            HentaiReaderStage.metadata),
        (data.replaceFirst(readerRef.detailUrl, '$origin/rj999999.html'), HentaiReaderStage.canonical),
        (data.replaceFirst('Rain', 'RJ999999'), HentaiReaderStage.identity),
        (data.replaceFirst('post-123456 type-post', 'type-post'), HentaiReaderStage.article),
        (data.replaceFirst('post-123456 type-post', 'post-123456 post-9'), HentaiReaderStage.article),
        (data.replaceFirst('class="single"', 'class="single postid-9"'), HentaiReaderStage.article),
        (data.replaceFirst('class="single"', 'class="single postid-"'), HentaiReaderStage.article),
        (data.replaceFirst('type-post"', 'type-post" data-post-id="9"'), HentaiReaderStage.article),
        ('$data<article id="post-9"></article>', HentaiReaderStage.article),
        ('$data<div id="post-123456"></div>', HentaiReaderStage.article),
        ('<article></article>$data', HentaiReaderStage.article),
        ('$data<article data-post-id="123456"></article>', HentaiReaderStage.article),
        ('$data<article class="related\tpost-123456"></article>', HentaiReaderStage.article),
        (data.replaceFirst('<script>', '<article><script>').replaceFirst('</script>', '</script></article>'),
            HentaiReaderStage.playlist),
        (data.replaceFirst('<script>', '</article><article><script>'), HentaiReaderStage.playlist),
        ('$data<script>playlist.push({});</script>', HentaiReaderStage.playlist),
        (data.replaceFirst('Track 5', 'Track 8'), HentaiReaderStage.track),
        (data.replaceFirst('jwplayer(', 'missing('), HentaiReaderStage.setup),
        (data.replaceFirst('/mf/123456/', '/mf/9/'), HentaiReaderStage.cdn),
        (data.replaceFirst(readerMedia(4), readerMedia(5)), HentaiReaderStage.cdn),
        (data.replaceFirst('cdn.hentaiasmr.moe', 'other.invalid'), HentaiReaderStage.cdn),
        (data.replaceFirst(readerMedia(1), '${readerMedia(1)}?private'), HentaiReaderStage.cdn),
      ]) {
        reply = page(invalid);
        final denied = await offer();
        await expectLater(denied.read(), throwsFormatException);
        expect(denied.stage, stage);
        if (stage == HentaiReaderStage.cdn) expect(denied.structure!.entries, 8);
      }
    });

    test('Jina download-only rejects untrusted links, nested articles and partial players', () async {
      final data = readerWithoutPostId();
      final player = RegExp('<script>.*?</script>', dotAll: true);
      final link = '<a download href="${readerMedia(1)}">Download</a>';
      for (final body in [
        '<article>$link</article>', link.replaceFirst(' download', ''),
        link.replaceFirst('/mf/123456/', '/mf/9/'), link.replaceFirst('https:', 'http:'),
        link.replaceFirst('cdn.hentaiasmr.moe', 'other.invalid'),
        link.replaceFirst('.mp3', '.mp3?private'), link.replaceFirst('.mp3', '.zip'),
        link.replaceFirst('1.mp3', '1234567890123.mp3'),
        '<script>playlist.push({});</script><script>playlist.push({});</script>$link',
        '<script>const playlist = [];</script>$link',
      ]) {
        reply = page(data.replaceFirst(player, body));
        final denied = await offer();
        await expectLater(denied.read(), throwsFormatException);
        expect(denied.stage, HentaiReaderStage.playlist);
        expect(denied.structure, isNotNull);
      }
    });

    test('article diagnostics distinguish missing, malformed and conflicting identity markers', () async {
      final prefix = readerDetail.split('<article').first;
      for (final (data, articles, posts, valid, bodyIds, entries) in [
        (prefix, 0, 0, false, 1, 0),
        (readerDetail.replaceFirst('id="post-123456"', 'data-post-id="123456"'), 2, 0, false, 1, 8),
        (readerDetail.replaceFirst('post-123456', 'post-0123456'), 2, 1, false, 1, 8),
        ('$readerDetail<article id="post-123456"></article>', 3, 2, false, 1, 8),
        (readerDetail.replaceFirst('postid-', 'post-id-'), 2, 1, true, 0, 8),
        (readerDetail.replaceFirst('postid-', 'postid-9 postid-'), 2, 1, true, 2, 8),
        (readerDetail.replaceFirst('postid-123456', 'postid-9'), 2, 1, true, 1, 8),
      ]) {
        reply = page(data);
        final denied = await offer();
        await expectLater(denied.read(), throwsFormatException);
        expect((denied.stage, denied.validTracks, denied.validUrls), (HentaiReaderStage.article, 0, 0));
        final s = denied.structure!;
        expect((s.articles, s.postArticles, s.validId, s.bodyIds, s.entries),
            (articles, posts, valid, bodyIds, entries));
        expect(s.bodyMatches, isFalse);
        expect(s.missingEnd, data == prefix);
      }
    });

    test('page hints stay bounded and local to the rejected attempt', () async {
      final prefix = readerDetail.split('<article').first;
      reply = page('$prefix<form><input type="password"></form><div class="age-gate cf-turnstile"></div>'
          '<a id="show-downloads-button" href="#">Download</a>'
          '<script>location.replace("/other");${'playlist.push();' * 101}</script>');
      final denied = await offer();
      await expectLater(denied.read(), throwsFormatException);
      final s = denied.structure!;
      expect((s.password, s.challenge, s.ageGate, s.redirect), (true, true, true, true));
      expect((s.entries, s.downloadButton, s.downloads), (100, true, 0));
      reply = page(readerDetail);
      final next = await offer();
      expect((await next.read()).children, hasLength(8));
      expect(next.structure, isNull);
      expect(http.requests, hasLength(4));
    });

    test('rejects challenges, mixed identities and partial or unsafe player data', () async {
      for (final body in [
        '', '<title>Just a moment...</title>', '<h1>Login</h1>$readerDetail',
        '$readerDetail<script src="/cdn-cgi/challenge-platform/check"></script>',
        'URL Source: https://other.invalid/\n$readerDetail',
        readerDetail.replaceFirst('<h1>Rain', '<h1><a href="/rj999999.html">Rain</a>'),
        readerDetail.replaceFirst(readerRef.detailUrl, '$origin/rj01790699-other.html'),
        readerDetail.replaceFirst('Rain', 'RJ999999'), readerDetail.replaceFirst('post-123456', 'post-654321'),
        '$readerDetail<script>playlist.push({});</script>',
        readerDetail.replaceFirst('Track 4', 'Track 5'),
        readerDetail.replaceFirst(readerMedia(3), readerMedia(4)),
        readerDetail.replaceFirst(readerMedia(3), ''),
        readerDetail.replaceFirst(readerMedia(3), '${readerMedia(3)}?auth=secret'),
        readerDetail.replaceFirst('https://cdn.', 'http://cdn.'),
        readerDetail.replaceFirst('cdn.hentaiasmr.moe', 'other.invalid'),
        readerDetail.replaceFirst('/mf/123456/', '/mf/765432/'),
        readerDetail.replaceFirst('jwplayer(', 'other('),
        readerDetail.replaceFirst('postid-123456', 'postid-123456 postid-654321'),
        readerDetail.replaceFirst('postid-123456', 'postid-123456 login-action-login'),
        readerDetail.replaceFirst('playlist: playlist', 'playlist: playlist.slice(1)'),
        readerDetail.replaceFirst('playlist.push', 'playlist .push({}); playlist.push'),
        '${'<div>' * 9000}$readerDetail',
      ]) {
        reply = page(body);
        await expectLater((await offer()).read().then<void>((_) {}),
            throwsA(anyOf(isA<FormatException>(), isA<HentaiAsmrChallenge>())));
      }
    });
  });

  test('HentaiASMR page two and search resolve the same direct RJ01790699 detail', () async {
    const origin = HentaiAsmrSourceAdapter.baseUrl;
    const card = '<a href="/rj01790699.html">RJ01790699</a>';
    final http = _ArchiveHttp((uri) {
      if (uri.host == 'r.jina.ai') {
        final second = uri.path.endsWith('/page/2');
        return ResponseBody.fromString(
          '<link rel="canonical" href="$origin${second ? '/page/2' : ''}">'
          '<a class="current">${second ? 2 : 1}</a>'
          '${second ? card : '<a href="/RJ100000.html">A</a><a href="/page/2">Next</a>'}',
          200,
        );
      }
      if (uri.hasQuery) return ResponseBody.fromString(card, 200);
      if (uri.path == '/') return ResponseBody.fromString('Denied', 403);
      return ResponseBody.fromString(
        '<h1>RJ01790699</h1>${List.generate(8, (i) => '<audio src="/$i.mp3"></audio>').join()}',
        200,
        headers: {'content-type': ['text/html; charset=UTF-8']},
      );
    });
    final adapter = HentaiAsmrSourceAdapter(dio: Dio()..httpClientAdapter = http);
    await expectLater(adapter.search(keyword: '', page: 1, pageSize: 1), throwsA(isA<DioException>()));
    await adapter.browse(page: 1, pageSize: 1, feed: 'reader');
    final page = await adapter.browse(page: 2, pageSize: 1, feed: 'reader');
    final search = await adapter.search(keyword: 'RJ01790699', page: 1, pageSize: 1);
    final ref = page.items.single.ref;
    expect(ref.localId, 'RJ01790699');
    expect(ref.detailUrl, search.items.single.ref.detailUrl);
    expect(ref.detailUrl, '$origin/rj01790699.html');
    expect(await adapter.loadTracks(ref), hasLength(8));
    expect(http.requests.where((r) => r.uri.host == 'r.jina.ai'), hasLength(2));
    expect(http.requests.last.uri.origin, origin);
    expect(LogService.instance.logs.last.message,
        'HentaiASMR direct detail: HTTP 200 type=text/html redirect=false');
  });

  test('HentaiASMR retries the public root after a challenge and only logs the status', () async {
    var blocked = true;
    final http = _ArchiveHttp((uri) => blocked
        ? ResponseBody.fromString('Private response text', 403)
        : ResponseBody.fromString('<a href="/RJ100001.html">A</a>', 200));
    final adapter = HentaiAsmrSourceAdapter(dio: Dio()..httpClientAdapter = http);
    await expectLater(adapter.search(keyword: '', page: 1, pageSize: 40), throwsA(isA<DioException>()));
    expect(LogService.instance.logs.last.message, 'HentaiASMR direct page 1: HTTP 403');
    blocked = false;
    final page = await adapter.search(keyword: '', page: 1, pageSize: 40);
    expect(page.items.single.ref.localId, 'RJ100001');
    expect(http.requests, hasLength(2));
    for (final req in http.requests) {
      expect(req.uri.toString(), 'https://hentaiasmr.moe/');
      expect(req.followRedirects, isFalse);
      expect(req.headers['User-Agent'], 'Hiraukan/3.8 UnifiedSources');
      expect(req.headers['Referer'], 'https://hentaiasmr.moe/');
    }
  });

  test('HentaiASMR retries a rejected page instead of ending on the unread tail', () async {
    var blocked = true;
    final http = _ArchiveHttp((uri) {
      if (uri.path == '/') {
        return ResponseBody.fromString(
          '<a href="/RJ100000.html">A</a><a href="/RJ100001.html">B</a>'
          '<a href="/RJ100002.html">C</a><a href="/page/2">Next</a>', 200,
        );
      }
      if (blocked) return ResponseBody.fromString('Denied', 403);
      return ResponseBody.fromString('<a href="/RJ100003.html">D</a>', 200);
    });
    final adapter = HentaiAsmrSourceAdapter(dio: Dio()..httpClientAdapter = http);
    await adapter.search(keyword: '', page: 1, pageSize: 2);
    await expectLater(adapter.search(keyword: '', page: 2, pageSize: 2), throwsA(isA<DioException>()));
    blocked = false;
    final second = await adapter.search(keyword: '', page: 2, pageSize: 2);
    expect(second.items.map((row) => row.ref.canonicalId), ['RJ100002', 'RJ100003']);
    expect(second.isPartial, isFalse);
    expect(http.requests.map((r) => r.uri.path), ['/', '/page/2', '/page/2']);
  });

  test('Combined browse keeps the HentaiASMR tail when another provider succeeds', () async {
    final adapter = HentaiAsmrSourceAdapter(
      dio: _catalogClient((uri) => uri.path == '/'
          ? '<a href="/RJ100000.html">A</a><a href="/RJ100001.html">B</a>'
              '<a href="/RJ100002.html">C</a><a href="/page/2">Next</a>'
          : ''),
    );
    final other = JapaneseAsmrSourceAdapter(
      dio: _catalogClient((_) => _japaneseCards(['RJ200000', 'RJ200001', 'RJ200002'])),
    );
    final service = UnifiedSourceService(
      adapters: [adapter, other],
      registry: UnifiedSourceRegistry.instance,
    );
    await service.search(keyword: '', page: 1, pageSize: 2);
    final second = await service.search(keyword: '', page: 2, pageSize: 2);
    expect(second.works.map((w) => w.sourceId), unorderedEquals(['RJ100002', 'RJ200002']));
    expect(second.health[adapter.kind], UnifiedSourceHealth.degraded);
  });

  test('HentaiASMR bounds repeated numbered pages and rejects the wrong page', () async {
    var repeats = true;
    final paths = <String>[];
    final adapter = HentaiAsmrSourceAdapter(
      dio: _catalogClient((uri) {
        paths.add(uri.path);
        final n = paths.length;
        return '<a class="current">${repeats ? n : 1}</a>'
            '<a href="/RJ100000.html">Work</a><a href="/page/${n + 1}">Next</a>';
      }),
    );
    await expectLater(adapter.search(keyword: '', page: 1, pageSize: 40), throwsStateError);
    expect(paths, hasLength(6));
    paths.clear();
    repeats = false;
    final partial = await adapter.search(keyword: '', page: 1, pageSize: 40);
    expect(partial.isPartial, isTrue);
    expect(partial.items.single.ref.canonicalId, 'RJ100000');
    expect(paths, ['/', '/page/2']);
  });

  test('JapaneseASMR cover host receives required source headers', () {
    final headers = sourceImageHeadersFor(
      'https://pic.weeabo0.xyz/RJ01717942_img_main.jpg',
    );
    expect(headers, isNotNull);
    expect(headers!['Referer'], 'https://japaneseasmr.com/');
    expect(headers['Origin'], 'https://japaneseasmr.com');
    expect(
      sourceImageHeadersFor('https://example.test/cover.jpg'),
      isNull,
    );
  });

  test('JapaneseASMR gateway markdown keeps catalog, chapters and HLS', () {
    const catalogMarkdown = '''
Title: Japanese ASMR

## [Gateway Work](https://japaneseasmr.com/150698/)

[![Image 1](https://pic.weeabo0.xyz/RJ01717942_img_main.jpg)](https://japaneseasmr.com/150698/)

**[260913][Another] Gateway Work [RJ01717942]**

CV: Kosuzu Momoka
''';

    final candidates = JapaneseAsmrGatewayParser.catalog(
      catalogMarkdown,
      pageSize: 20,
    );
    expect(candidates, hasLength(1));
    expect(candidates.single.ref.localId, 'RJ01717942');
    expect(candidates.single.ref.canonicalId, 'RJ01717942');
    expect(candidates.single.ref.circle, 'Another');
    expect(
      candidates.single.ref.coverUrl,
      'https://pic.weeabo0.xyz/RJ01717942_img_main.jpg',
    );
    expect(candidates.single.work.release, '2026-09-13');

    const detailMarkdown = '''
Title: Gateway Work – Japanese ASMR

<script>
CV: Fake
[00:00:01](https://japaneseasmr.com/150698/#)[Ad](https://japaneseasmr.com/150698/#)
</script>
**[260913][Another] Gateway Work [RJ01717942]**
CV: Kosuzu Momoka

[Video 7](https://v.weeab0o.xyz/RJ01717942.m3u8)

[00:00:00](https://japaneseasmr.com/150698/#)[track1_First](https://japaneseasmr.com/150698/#)
[00:04:18](https://japaneseasmr.com/150698/#)[track2_Second](https://japaneseasmr.com/150698/#)
[00:11:23](https://japaneseasmr.com/150698/#)[track3_Third](https://japaneseasmr.com/150698/#)

総再生時間: 1時間19分38秒
''';

    final normalized =
        JapaneseAsmrGatewayParser.normalizeDetail(detailMarkdown);
    expect(
      JapaneseAsmrPageParser.title(
        normalized,
        canonical: 'RJ01717942',
      ),
      'Gateway Work',
    );
    expect(JapaneseAsmrPageParser.circle(normalized), 'Another');
    expect(JapaneseAsmrPageParser.releaseDate(normalized), '2026-09-13');
    expect(JapaneseAsmrPageParser.voiceActors(normalized), ['Kosuzu Momoka']);

    final chapters = JapaneseAsmrPageParser.chapters(
      normalized,
      totalDurationSeconds:
          JapaneseAsmrPageParser.totalDurationSeconds(normalized),
    );
    expect(chapters, hasLength(3));
    expect(chapters[0].title, 'track1_First');
    expect(chapters[1].startSeconds, 258);
    expect(chapters[2].endSeconds, 4778);

    expect(
      SourceHtmlParser.extractPlayableUrls(detailMarkdown),
      contains('https://v.weeab0o.xyz/RJ01717942.m3u8'),
    );
  });

  test('JapaneseASMR chapter parser de-duplicates repeated track tables', () {
    const html = '''
      <table>
        <tr><td>00:00:00</td><td>Track 1</td></tr>
        <tr><td>00:04:18</td><td>Track 2</td></tr>
      </table>
      <table>
        <tr><td>00:00:00</td><td>Track 1</td></tr>
        <tr><td>00:04:18</td><td>Track 2</td></tr>
      </table>
    ''';

    final chapters = JapaneseAsmrPageParser.chapters(
      html,
      totalDurationSeconds: 683,
    );
    expect(chapters, hasLength(2));
    expect(chapters[0].title, 'Track 1');
    expect(chapters[1].title, 'Track 2');
  });

  test('ASMR+18 parser reads chapter timeline and source metadata', () {
    const html = '''
      <html>
        <head>
          <meta property="og:title"
              content="Chapter Work - 男子向け - 同人ボイス ASMR+18">
          <meta property="og:image" content="/cover.jpg">
        </head>
        <body>
          <h1>Chapter Work</h1>
          <div>2026年9月18日4時</div>
          <div>RJ01717942</div>
          <a href="#bad">String.fromCharCode(c+29):c.toString(36));function(x){return x.replace(/a/g,'b')}00:00:00</a>
          <a href="#t1">track1_First00:00:00</a>
          <a href="#t2">track2_Second00:04:18</a>
          <a href="#t3">track3_Third00:11:23</a>
          <div>
            声優 <a href="/cv/voice/">Kosuzu Momoka</a>
            サークル <a href="/circle/another/">Another</a>
            シナリオ <a href="/scenario/x/">Writer</a>
            ジャンル <a href="/genre/ear/">Ear Cleaning</a>
          </div>
          <p>Track1 First (4:18)</p>
          <p>Track2 Second (7:05)</p>
          <p>Track3 Third (9:44)</p>
          <div>Comments</div>
        </body>
      </html>
    ''';

    expect(Asmr18PageParser.canonicalId(html), 'RJ01717942');
    expect(
      Asmr18PageParser.title(
        html,
        canonical: 'RJ01717942',
      ),
      'Chapter Work',
    );
    expect(
      Asmr18PageParser.releaseDate(html, canonical: 'RJ01717942'),
      '2026-09-18',
    );
    expect(
      Asmr18PageParser.voiceActors(html, canonical: 'RJ01717942'),
      ['Kosuzu Momoka'],
    );
    expect(
      Asmr18PageParser.circle(html, canonical: 'RJ01717942'),
      'Another',
    );
    expect(
      Asmr18PageParser.genres(html, canonical: 'RJ01717942'),
      contains('Ear Cleaning'),
    );

    final chapters = Asmr18PageParser.chapters(html);
    expect(chapters, hasLength(3));
    expect(chapters[0].startSeconds, 0);
    expect(chapters[0].endSeconds, 258);
    expect(chapters[1].startSeconds, 258);
    expect(chapters[1].endSeconds, 683);
    expect(chapters[1].durationSeconds, 425);
    expect(chapters[2].endSeconds, 1267);
    expect(Asmr18PageParser.totalDurationSeconds(html), 1267);
  });

  test('ASMR+18 media candidates prefer URLs exposed by page/player data', () {
    const html = '''
      <audio src="/media/work-part-1.mp3"></audio>
      <audio src="/media/work-part-2.mp3"></audio>
      <script>const stream = "https://cdn.example.test/work/master.m3u8";</script>
    ''';

    final candidates = Asmr18PageParser.playableCandidates(
      html,
      pageUri: Uri.parse('https://asmr18.fans/boys/rj01717942/'),
    );

    expect(
      candidates,
      containsAll(<String>[
        'https://asmr18.fans/media/work-part-1.mp3',
        'https://asmr18.fans/media/work-part-2.mp3',
        'https://cdn.example.test/work/master.m3u8',
      ]),
    );
  });

  test('ASMR Hentai wire codec round-trips API payloads', () {
    const payload = <String, dynamic>{
      'a': 'ja',
      'b': 0,
      'c': 0,
      'd': <String>[],
    };

    final encoded = AsmrHentaiApiCodec.encode(payload);
    final decoded = AsmrHentaiApiCodec.decode(encoded);

    expect(decoded, payload);
  });

  test('ASMR Hentai parser reads catalog and nested playable tracks', () {
    final entries = AsmrHentaiApiParser.catalogEntries(
      const <String, dynamic>{
        'a': <dynamic>[],
        'b': <dynamic>[
          <String, dynamic>{
            'a': 'RJ245055',
            'b': 'Healing Club',
            'c': 'Patissier',
            'd': 'Adult',
          },
        ],
        'c': 145,
      },
      discover: true,
    );
    expect(entries.single['a'], 'RJ245055');

    final tracks = AsmrHentaiApiParser.buildTrackTree(
      'RJ245055',
      const <dynamic>[
        <String, dynamic>{
          'a': '',
          'b': <dynamic>[],
          'c': <dynamic>[
            <String, dynamic>{
              'a': 'With sound effects',
              'b': <dynamic>[
                <String, dynamic>{
                  'a': 'a_x3n',
                  'b': 'A Request from the Students',
                  'c': 178,
                },
              ],
              'c': <dynamic>[],
            },
          ],
        },
      ],
    );

    final folder = Map<String, dynamic>.from(tracks.single as Map);
    final child = Map<String, dynamic>.from(
      (folder['children'] as List).single as Map,
    );
    expect(folder['type'], 'folder');
    expect(child['duration'], 178);
    expect(child['title'], 'A Request from the Students');
    expect(child['sourceTrackId'], 'a_x3n');
    expect(
      child['mediaStreamUrl'],
      'https://newapi.asmrhentai.net/storage/RJ245055/a_x3n.opus',
    );
    expect(child['startOffset'], 0);
    expect(child['endOffset'], 178);
  });

  test('ASMR Hentai source transcript maps timestamps to active track', () {
    const track = AudioTrack(
      id: 'asmr_hentai_net:RJ245055:a_x3n',
      title: 'A Request from the Students',
      url: 'https://newapi.asmrhentai.net/storage/RJ245055/a_x3n.opus',
      duration: Duration(seconds: 178),
      sourceKey: 'asmr_hentai_net',
      sourceWorkId: 'RJ245055',
      sourceTrackId: 'a_x3n',
      startOffset: Duration.zero,
      endOffset: Duration(seconds: 178),
    );

    final result = SourceSubtitleService.parseAsmrHentaiTranscript(const <String, dynamic>{
      'a': false,
      'b': <dynamic>[
        {'a': 'NaN', 'b': 'Invalid time'},
        {'a': 0, 'b': false},
        {'a': 1, 'b': ' '},
        <String, dynamic>{'a': 0.5, 'b': 'First line'},
        <String, dynamic>{'a': 4, 'b': 'Second line'},
      ],
    }, track: track);

    expect(result, isNotNull);
    expect(result!.lyrics, hasLength(2));
    expect(result.lyrics.first.startTime, const Duration(milliseconds: 500));
    expect(result.lyrics.first.endTime, const Duration(seconds: 4));
    expect(result.lyrics.last.endTime, const Duration(seconds: 178));
    expect(
      result.sourceUri,
      'source://asmr_hentai_net/RJ245055/a_x3n',
    );
    expect(result.aiGenerated, isFalse);
  });
}
