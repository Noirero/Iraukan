import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:kikoeru_flutter/src/sources/asmr_hentai_net_source_adapter.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_models.dart';

const readerRef = UnifiedSourceRef(
  source: UnifiedSourceKind.hentaiAsmr,
  localId: 'RJ01790699',
  canonicalId: 'RJ01790699',
  detailUrl: 'https://hentaiasmr.moe/rj01790699-%E9%9B%A8.html',
);

// Synthetic post ID and media. The provider repeats the same RJ in both
// document titles and embeds the player in the main article.
String readerMedia(int n) => 'https://cdn.hentaiasmr.moe/mf/123456/$n.mp3';
final readerDetail = readerPage();

String readerPage({int count = 8}) => '''
<html><head><title>[RJ01790699] RJ01790699 Rain - HentaiASMR</title>
<link rel="canonical" href="${readerRef.detailUrl}">
<meta property="og:url" content="${readerRef.detailUrl}">
</head><body class="single postid-123456">
<article id="post-123456">
<html><head><title>RJ01790699 RJ01790699 Rain</title></head><body>
<script>
const playlist = [];
const trackListContainer = document.getElementById("tracks");
${[for (var n = 1; n <= count; n++) 'playlist.push({file: "${readerMedia(n)}", image: "https://example.invalid/cover", title: "Track $n"});'].join('\n')}
jwplayer("player").setup({playlist: playlist});
</script></body></html>
<h1>Rain</h1></article><article><a href="/rj999999.html">Related</a></article>
</body></html>''';

String readerWithoutPostId({int count = 8}) => readerPage(count: count)
    .replaceFirst('single postid-123456', 'single')
    .replaceFirst('id="post-123456"', 'id="post-123456" class="post-123456 type-post"');

// Synthetic pages using the same audio links and timestamp anchors as the
// parser fixtures. Neither page is a capture of a particular provider work.
const eroRef = UnifiedSourceRef(
  source: UnifiedSourceKind.eroVoice,
  localId: 'RJ123456',
  canonicalId: 'RJ123456',
  detailUrl: 'https://e.erovoice.us/2026/09/garden.html',
);

// Reduced Blogger entries from the Dec 19 feed. Keep the alternate permalinks,
// nested rows, spacing and shared href, but replace the short-link codes.
String eroFeed({String code = 'RJ01697569', String? links, String? path}) {
  final primary = code == 'RJ01697569';
  final slug = path ?? (primary ? '75694-atarimasu' : '83517-niyaniya');
  final mirrors = links ?? '''
    <div>Download link</div><div><div><a href="https://ouo.io/a">TeraBox </a>| <a href="https://ouo.io/b">MEGA </a>| <a href="https://ouo.io/c">Pixeldrain&nbsp;</a></div>
    <div><br /></div><div><a href="https://ouo.io/${primary ? 'c' : 'd'}">MediaFire </a>| <a href="https://ouo.io/e">ReSharer</a></div></div>''';
  return jsonEncode({
    'feed': {
      'entry': [
        {
          'title': {r'$t': '$code Fixture'},
          'content': {
            'type': 'html',
            r'$t': '<div class="separator" style="clear: both;">File Size : ${primary ? 346 : 330} MB</div>$mirrors',
          },
          'link': [
            {'rel': 'alternate', 'href': 'http://e.erovoice.us/2026/11/$slug.html'},
          ],
        },
      ],
    },
  });
}

const eroPage = '''
  <h1 class="post-title">[RJ123456] Evening garden</h1>
  <article class="post-body">
    <div>Circle: North Studio<br>Voice Actor: Nara<br>Release: Sep/02/2026<br>Rating: R18</div>
    <p>Tags: Rain、Garden</p>
    <p class="description">Quiet footsteps in a rainy garden.</p>
    <a href="https://files.invalid/audio/Rain.mp3?sig=old" data-size="2048">Rain</a>
    <a href="/Garden.zip">Garden (4 MB)</a>
    <a href="/Garden.zip#download">Download</a>
    <a href="/playlist.m3u8">Playlist</a>
    <a href="/redirect?file=voice.mp3">Interstitial</a>
    <aside><a href="/ad.mp3">Advertisement</a></aside>
    <script>const url = '/hidden.mp3';</script>
  </article>
  <a href="/another.mp3">Next post</a>
''';

const directPage = '''
  <h1>[RJ123456] Rain &amp; Wind - HentaiASMR</h1>
  <meta name="description" content="RJ123456: Rain &amp; Wind">
  <p>Duration: 1:32:16 | Rating: R18</p>
  <audio src="/audio/1.mp3"></audio>
  <a href="/audio/2.mp3">Rainfall (04:18)</a>
  <a href="/audio/1.mp3">Download</a>
  <audio src="/audio/3.mp3" title="Wind" data-duration="125"></audio>
''';

const chapterPage = '''
  <h1>Night garden</h1>
  <meta name="description" content="A quiet evening. Voice Actor: Nara Circle: Studio A Genre: Rain、Garden、Stereo Release Date: 2026年9月18日 Rating: 全年齢 Duration: 15:00">
  <a href="#t2">02 Rain00:03:00</a>
  <a href="#t3">03 Garden00:05:00</a>
  <a href="#t4">06-α00:08:00</a>
  <a href="#t5">06-β00:10:00</a>
  <a href="#t6">EX00:13:00</a>
  <script>const stream = "https://cdn3.cloudintech.net/media/main.m3u8";</script>
''';

Dio fixtureClient(String html) {
  final dio = Dio();
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (request, handler) {
        handler.resolve(
          Response<String>(
            requestOptions: request,
            statusCode: 200,
            data: request.path.endsWith('.m3u8') ? '#EXTM3U' : html,
          ),
        );
      },
    ),
  );
  return dio;
}

const japaneseRef = UnifiedSourceRef(
  source: UnifiedSourceKind.japaneseAsmr,
  localId: 'RJ123456',
  canonicalId: 'RJ123456',
  detailUrl: 'https://japaneseasmr.com/123456/',
);
const netRef = UnifiedSourceRef(
  source: UnifiedSourceKind.asmrHentaiNet,
  localId: 'RJ123456',
  canonicalId: 'RJ123456',
  detailUrl: 'https://asmrhentai.net/RJ123456',
);

// The hidden clock used to occupy chapter-2. Its removal must not change
// saved progress for the real second chapter.
const japanesePage = '''
  <title>[260910][Studio A] Evening rain [RJ123456] – Japanese ASMR</title>
  <meta name="description" content="[260910][Studio A] Evening rain [RJ123456] | CV: Nara | A quiet evening.">
  <script>
    const ad = "00:00:01 GMT")}}function m(b){ea(b)&&window.location.hostname";
    const tags = '<a href="/tag/ad/">Promo</a>';
    CV: Unrelated
  </script>
  <article>
    <p>[260910][Studio A] Evening rain [RJ123456]</p>
    <p>CV：<a href="/tag/nara/">Nara</a></p>
    <a href="/tag/lick/">Ear Licking</a><a href="/tag/ear/">耳舐め</a>
    <a href="/tag/whisper/">ささやき</a><a href="/tag/soft/">Whispering</a>
    <a href="/tag/heal/">Healing</a><a href="/tag/rest/">癒し</a>
    <a href="/tag/clean/">Ear Cleaning</a>
    <p>Rating: R15</p><p>総再生時間: 12分30秒</p>
    <audio src="https://v.weeab0o.xyz/RJ123456.m3u8"></audio>
    <table>
      <tr><td>00:04:00</td><td><b>Garden</b></td></tr>
      <tr><td>00:00:00</td><td>Rain</td></tr>
      <tr><td>00:08:00</td><td>Wind</td></tr>
    </table>
  </article>
  <nav><a href="/tag/nav/">More</a>00:10:00 Next</nav>
  <aside><a href="/tag/ad/">Ad</a></aside>
''';

const netInfo = {
  'b': 'Rain at dusk',
  'c': 'Studio B',
  'd': 'R15',
  'e': 1788825600,
  'f': ['Rain', 'Stereo', 'Rain'],
  'g':
      'Circle: Studio B<br>Voice Actors: Nara、Aoi<br>Tags: Rain, Stereo<br>字幕：日本語<br>'
      'The rain falls softly on the garden path. The distant sound of the wind '
      'slowly fades as evening arrives. A small bell rings by the window.',
  'h': [
    {
      'a': '',
      'b': [
        {'a': 'a_one', 'b': 'Dusk', 'c': 120},
        {'a': 'a_nk0', 'b': '', 'c': 180},
        {'a': 'a_end', 'b': 'Bell &amp; wind', 'c': 60},
      ],
    },
  ],
};

const netTranscript = {
  'a': false,
  'b': [
    {'a': 0, 'b': '静かな雨です。'},
  ],
};

Dio netClient({
  Map<String, Object> info = netInfo,
  Future<Map<String, Object>> Function(String media)? transcript,
}) {
  final dio = Dio();
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (request, handler) async {
        final payload = AsmrHentaiApiCodec.decode(request.data as List<int>) as Map;
        final result = request.path.endsWith('/Core/Info')
            ? info
            : await transcript?.call(payload['c'] as String) ?? {'b': []};
        handler.resolve(
          Response<List<int>>(
            requestOptions: request,
            statusCode: 200,
            data: AsmrHentaiApiCodec.encode(result),
          ),
        );
      },
    ),
  );
  return dio;
}
