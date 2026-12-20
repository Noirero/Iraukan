part of 'hentai_asmr_source_adapter.dart';

/// A single-use offer for exactly the public detail GET that returned 403.
/// Never retain the denial body, provider headers or an account session.
class HentaiDetailDenied implements Exception {
  HentaiDetailDenied._(this.source, this._adapter);

  final UnifiedSourceRef source;
  final HentaiAsmrSourceAdapter _adapter;
  final _cancel = CancelToken();
  bool _used = false;

  static final _code = RegExp(r'(?:RJ|VJ|BJ)\d{5,10}', caseSensitive: false);
  static final _permalink = RegExp(
    r'^/(RJ\d{5,10})(?:-[\p{L}\p{N}_～~-]+)?(?:\.html|/)$',
    caseSensitive: false,
    unicode: true,
  );

  static bool _eligible(UnifiedSourceRef ref, Uri direct) {
    const origin = HentaiAsmrSourceAdapter.baseUrl;
    if (ref.source != UnifiedSourceKind.hentaiAsmr ||
        ref.detailUrl.length > 2048 ||
        !ref.detailUrl.startsWith('$origin/') ||
        ref.detailUrl.contains(RegExp(r'[?#\\\s]|%2f', caseSensitive: false)) ||
        Uri.tryParse(ref.detailUrl) != direct) {
      return false;
    }
    try {
      // Check the original path too, before Uri can collapse dot segments.
      final path = Uri.decodeComponent(ref.detailUrl.substring(origin.length));
      final id = _permalink.firstMatch(path)?[1];
      final key = SourceHtmlParser.canonicalMatchKey(id);
      return key != null &&
          _code.allMatches(path).length == 1 &&
          key == SourceHtmlParser.canonicalMatchKey(ref.canonicalId ?? ref.localId) &&
          !SourceHtmlParser.conflictsWithWork(key, ref.localId);
    } on FormatException {
      return false;
    }
  }

  void cancel() => _cancel.cancel();

  Future<Work> read() async {
    if (_used || _cancel.isCancelled) throw const FormatException('Expired reader offer');
    _used = true;
    VpnRoute.requireOpen();
    try {
      final data = await _fetch().timeout(const Duration(seconds: 30));
      VpnRoute.requireOpen();
      return _parse(data);
    } finally {
      cancel();
    }
  }

  Future<String> _fetch() async {
    // Reuse the VPN/proxy-aware transport, not Dio defaults or interceptors.
    final reader = Dio()..httpClientAdapter = _adapter._dio.httpClientAdapter;
    final response = await reader.fetch<ResponseBody>(RequestOptions(
      path: 'https://r.jina.ai/${Uri.parse(source.detailUrl)}',
      headers: const {
        'User-Agent': 'Hiraukan/3.8 UnifiedSources',
        'Accept': 'text/plain',
        'X-Respond-With': 'html',
        'X-Respond-Timing': 'html',
      },
      followRedirects: false,
      validateStatus: (status) => status == 200,
      receiveDataWhenStatusError: false,
      responseType: ResponseType.stream,
      connectTimeout: const Duration(seconds: 12),
      receiveTimeout: const Duration(seconds: 20),
      cancelToken: _cancel,
    ));
    final type = response.headers['content-type']?.singleOrNull?.split(';').first.trim().toLowerCase();
    if (response.isRedirect || response.redirects.isNotEmpty || response.headers['location'] != null ||
        (type != 'text/plain' && type != 'text/html')) {
      throw const FormatException('Unexpected reader response');
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.data!.stream) {
      if (bytes.length + chunk.length > 1024 * 1024) {
        throw const FormatException('Reader response too large');
      }
      bytes.add(chunk);
    }
    return utf8.decode(bytes.takeBytes());
  }

  Work _parse(String data) {
    const invalid = FormatException('Invalid public detail');
    final url = Uri.parse(source.detailUrl);
    final origins = RegExp(r'^URL Source:[ \t]*(\S+)', multiLine: true).allMatches(data);
    if (origins.any((m) => Uri.tryParse(m[1]!) != url) || '<'.allMatches(data).length > 8192) {
      throw invalid;
    }
    final doc = html.parse(data);
    final classes = doc.body?.classes ?? const <String>{};
    final titles = doc.querySelectorAll('title').map((e) => e.text.trim()).toList();
    final headings = [
      ...titles,
      ...doc.querySelectorAll('h1').map((e) => e.text),
      ...doc.querySelectorAll('h1 a').map((e) => e.attributes['href'] ?? ''),
      ...doc.querySelectorAll('meta[property="og:title"]').map((e) => e.attributes['content'] ?? ''),
    ];
    if (data.contains('/cdn-cgi/challenge-platform/') || data.contains('cf-chl-') ||
        classes.any((c) => c == 'login-page' || c.startsWith('login-action-')) ||
        doc.querySelector('base, meta[http-equiv="refresh"]') != null ||
        headings.any(RegExp(r'just a moment|attention required|verify you are human|captcha|'
            r'access denied|403 forbidden|sign in|log ?in', caseSensitive: false).hasMatch)) {
      throw HentaiAsmrChallenge();
    }
    final id = source.canonicalId ?? source.localId;
    final key = SourceHtmlParser.canonicalMatchKey(id);
    final canonical = doc.querySelectorAll('link[rel~="canonical"]');
    if (canonical.length != 1 || Uri.tryParse(canonical.single.attributes['href'] ?? '') != url ||
        doc.querySelectorAll('meta[property="og:url"]').any(
            (e) => Uri.tryParse(e.attributes['content'] ?? '') != url) ||
        titles.isEmpty || titles.first.length > 512 || !_code.hasMatch(titles.first) ||
        headings.expand(_code.allMatches).any((m) => SourceHtmlParser.canonicalMatchKey(m[0]) != key)) {
      throw invalid;
    }
    final article = doc.querySelectorAll('article[id^="post-"]').singleOrNull;
    final post = RegExp(r'^post-([1-9]\d{0,11})$').firstMatch(article?.id ?? '')?[1];
    final scripts = doc.querySelectorAll('script').where((s) => s.text.contains('playlist.push'));
    final script = scripts.singleOrNull;
    if (article == null || post == null || script == null || script.attributes.containsKey('src') ||
        !article.querySelectorAll('script').contains(script) ||
        classes.where((c) => c.startsWith('postid-')).singleOrNull != 'postid-$post') {
      throw invalid;
    }

    // Match only contiguous literal entries in the player's own playlist.
    // Ignore images, related links and scripts; never evaluate JavaScript.
    final text = script.text;
    final declaration = RegExp(
      r'const playlist = \[\];\s*const trackListContainer = document\.getElementById\("[\w-]+"\);\s*',
    ).firstMatch(text);
    if (declaration == null || declaration.end != text.indexOf('playlist.push')) {
      throw invalid;
    }
    final entry = RegExp(
      r'playlist\.push\(\s*\{\s*file:\s*"(https://cdn\.hentaiasmr\.moe/mf/([1-9]\d*)/([1-9]\d*)\.mp3)"'
      r'\s*,\s*image:\s*"[^"\\]*"\s*,\s*title:\s*"(Track \d+)"\s*\}\s*\);\s*',
    );
    final files = <AudioFile>[];
    var offset = declaration.end;
    while (text.startsWith('playlist.push', offset)) {
      final match = entry.matchAsPrefix(text, offset);
      final n = files.length + 1;
      if (match == null || match[2] != post || match[3] != '$n' || match[4] != 'Track $n') {
        throw invalid;
      }
      files.add(AudioFile(
        title: match[4]!,
        type: 'audio',
        hash: '${source.source.id}:${source.localId}:${files.length}',
        mediaDownloadUrl: match[1]!,
      ));
      offset = match.end;
    }
    final setup = RegExp(r'jwplayer\("[\w-]+"\)\.setup\(\{\s*playlist:\s*playlist\s*[,}]');
    if (setup.matchAsPrefix(text, offset) == null || text.indexOf('playlist.push', offset) != -1) {
      throw invalid;
    }
    return Work(
      id: SourceHtmlParser.stableNegativeId('hentai:$id'),
      title: _adapter._cleanDetailTitle(titles.first, id),
      sourceUrl: url.toString(),
      sourceId: id,
      children: files,
      duration: source.durationSeconds,
      name: source.circle,
      images: source.coverUrl == null ? null : [source.coverUrl!],
    );
  }
}
