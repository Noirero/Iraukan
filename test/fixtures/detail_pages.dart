import 'package:dio/dio.dart';

// Synthetic pages using the same audio links and timestamp anchors as the
// parser fixtures. Neither page is a capture of a particular provider work.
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
  <script>const stream = "https://cdn.example.test/media/main.m3u8";</script>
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
