part of 'hentai_asmr_source_adapter.dart';

enum HentaiReaderStage {
  target, request, redirect, mime, body, size, encoding, empty, origin, markup,
  document, canonical, metadata, identity, article, playlist, declaration,
  entry, track, cdn, setup, playback,
}

/// Hints from rejected pages only. These markers never authorize playback.
typedef HentaiReaderStructure = ({
  String size, bool ogUrl, int articles, int postArticles, bool validId,
  bool classMatches, int bodyIds, bool bodyMatches, bool rawPostId,
  bool password, bool challenge, bool ageGate, bool redirect,
  int entries, int downloads, bool downloadButton, bool missingEnd,
});

/// A single-use offer for exactly the public detail GET that returned 403.
/// Never retain the denial body, provider headers or an account session.
class HentaiDetailDenied implements Exception {
  HentaiDetailDenied._(this.source, this._adapter);

  final UnifiedSourceRef source;
  final HentaiAsmrSourceAdapter _adapter;
  final _cancel = CancelToken();
  bool _used = false;

  // Progress belongs to this one attempt. Expose only fixed stages and counts,
  // never response text, exceptions, headers or media addresses.
  HentaiReaderStage _stage = HentaiReaderStage.target;
  int? _status;
  int _validTracks = 0;
  int _validUrls = 0;
  int _bytes = 0;
  HentaiReaderStructure? _structure;
  HentaiReaderStructure? get structure => _structure;
  HentaiReaderStage get stage => _stage;
  int? get status => _status;
  int get validTracks => _validTracks;
  int get validUrls => _validUrls;

  static final _code = RegExp(r'(?:RJ|VJ|BJ)\d{5,10}', caseSensitive: false);
  // html's CssClassSet splits on spaces only. HTML has five ASCII separators.
  static Set<String> _classes(Element? element) =>
      (element?.attributes['class'] ?? '').split(RegExp(r'[ \t\n\r\f]+')).toSet();

  // Catalog slugs also contain Japanese punctuation and decorative symbols.
  // Keep a single segment and exclude URL delimiters even after decoding.
  static final _permalink = RegExp(
    r'^/(RJ\d{5,10})(?:-[\p{L}\p{N}_～~【】、。「」『』・〜！♡♪☆○-]+)?(?:\.html|/)$',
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

  bool matches(UnifiedWorkBundle? bundle) {
    final key = SourceHtmlParser.canonicalMatchKey(source.detailUrl);
    return key != null && bundle != null &&
        SourceHtmlParser.canonicalMatchKey(bundle.canonicalKey) == key &&
        bundle.sources.where((ref) => ref.source == source.source).singleOrNull == source;
  }

  void cancel() => _cancel.cancel();

  Future<Work> read() async => (await readPage()).work;

  Future<({Work work, List<dynamic> files})> readPage() async {
    if (_used || _cancel.isCancelled) throw const FormatException('Expired reader offer');
    _used = true;
    _stage = HentaiReaderStage.request;
    VpnRoute.requireOpen();
    try {
      final data = await _fetch().timeout(const Duration(seconds: 30));
      VpnRoute.requireOpen();
      final detail = _parse(data);
      _stage = HentaiReaderStage.playback;
      return detail;
    } on DioException catch (error) {
      _status ??= error.response?.statusCode;
      rethrow;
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
    _status = response.statusCode;
    if (response.isRedirect || response.redirects.isNotEmpty || response.headers['location'] != null) {
      _stage = HentaiReaderStage.redirect;
      throw const FormatException('Reader redirect');
    }
    final type = response.headers['content-type']?.singleOrNull?.split(';').first.trim().toLowerCase();
    if (type != 'text/plain' && type != 'text/html') {
      _stage = HentaiReaderStage.mime;
      throw const FormatException('Unexpected reader response');
    }
    _stage = HentaiReaderStage.body;
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.data!.stream) {
      if (bytes.length + chunk.length > 1024 * 1024) {
        _stage = HentaiReaderStage.size;
        throw const FormatException('Reader response too large');
      }
      bytes.add(chunk);
    }
    _stage = HentaiReaderStage.encoding;
    _bytes = bytes.length;
    return utf8.decode(bytes.takeBytes());
  }

  ({Work work, List<dynamic> files}) _parse(String data) {
    Never reject(HentaiReaderStage stage) {
      _stage = stage;
      throw const FormatException('Invalid public detail');
    }

    if (data.trim().isEmpty) reject(HentaiReaderStage.empty);
    final url = Uri.parse(source.detailUrl);
    final origins = RegExp(r'^URL Source:[ \t]*(\S+)', multiLine: true).allMatches(data);
    if (origins.any((m) => Uri.tryParse(m[1]!) != url)) {
      reject(HentaiReaderStage.origin);
    }
    if ('<'.allMatches(data).length > 8192) reject(HentaiReaderStage.markup);
    _stage = HentaiReaderStage.document;
    final doc = html.parse(data);
    final classes = _classes(doc.body);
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
    if (canonical.length != 1 || Uri.tryParse(canonical.single.attributes['href'] ?? '') != url) {
      reject(HentaiReaderStage.canonical);
    }
    final ogUrls = doc.querySelectorAll('meta[property="og:url"]');
    if (ogUrls.any((e) => Uri.tryParse(e.attributes['content'] ?? '') != url)) {
      reject(HentaiReaderStage.metadata);
    }
    if (titles.isEmpty || titles.first.length > 512 || !_code.hasMatch(titles.first) ||
        headings.expand(_code.allMatches).any((m) => SourceHtmlParser.canonicalMatchKey(m[0]) != key)) {
      reject(HentaiReaderStage.identity);
    }
    final posts = doc.querySelectorAll('article[id^="post-"]');
    final article = posts.singleOrNull;
    final post = RegExp(r'^post-([1-9]\d{0,11})$').firstMatch(article?.id ?? '')?[1];
    final bodyIds = classes.where((c) => c.startsWith('postid-')).take(2).toList();
    final bodyMatches = post != null && bodyIds.singleOrNull == 'postid-$post';
    final articleIds = _classes(article).where(RegExp(r'^post-\d').hasMatch).toList();
    final classMatches = post != null && articleIds.singleOrNull == 'post-$post';

    Never rejectStructure(HentaiReaderStage stage) {
      final download = RegExp(r'\bdownload\b|\.(?:zip|rar|7z)(?:[?#]|$)', caseSensitive: false);
      final links = doc.querySelectorAll('a[href]').where((a) {
        final href = a.attributes['href']!.trim();
        return href.isNotEmpty && !href.startsWith('#') &&
            !href.toLowerCase().startsWith('javascript:') &&
            (a.attributes.containsKey('download') || download.hasMatch(href) || download.hasMatch(a.text));
      });
      _structure = (
        size: _bytes <= 64 * 1024 ? '≤64 KiB' : _bytes <= 256 * 1024 ? '64–256 KiB' : '>256 KiB',
        ogUrl: ogUrls.isNotEmpty,
        articles: doc.querySelectorAll('article').length,
        postArticles: posts.length,
        validId: post != null,
        classMatches: classMatches,
        bodyIds: bodyIds.length,
        bodyMatches: bodyMatches,
        rawPostId: data.contains('postid-'),
        password: doc.querySelector('input[type="password"]') != null,
        challenge: doc.querySelector('.cf-turnstile, .g-recaptcha, .h-captcha, #challenge-form') != null,
        ageGate: RegExp(r'\bage[-_ ]?(gate|verif(?:y|ication)|check)|verify your age', caseSensitive: false)
            .hasMatch(data),
        redirect: RegExp(r'\blocation\s*\.\s*(replace|assign)\s*\(|\blocation(?:\.href)?\s*=')
            .hasMatch(data),
        entries: 'playlist.push'.allMatches(data).take(100).length,
        downloads: links.take(100).length,
        downloadButton: doc.querySelector('#show-downloads-button, #download-button-container') != null,
        // A nested player document may close even when the outer page is cut.
        missingEnd: RegExp(r'</html\s*>', caseSensitive: false).allMatches(data).length <
            RegExp(r'<html\b', caseSensitive: false).allMatches(data).length,
      );
      reject(stage);
    }

    if (article == null || post == null ||
        (articleIds.isNotEmpty && !classMatches) ||
        (article.attributes['data-post-id'] ?? post) != post ||
        doc.querySelectorAll('[id="post-$post"]').length != 1) {
      rejectStructure(HentaiReaderStage.article);
    }
    // A stripped body class is different from a contradictory one. Require
    // independent page and main-post evidence before inspecting any media.
    if (!bodyMatches) {
      final articles = doc.querySelectorAll('article');
      if (bodyIds.isNotEmpty || data.contains('postid-') || ogUrls.isEmpty || !classMatches ||
          articles.first != article || articles.skip(1).any((other) =>
              other.attributes['data-post-id'] == post || _classes(other).contains('post-$post')) ||
          doc.querySelectorAll('link[rel~="shortlink"]').any((e) =>
              Uri.tryParse(e.attributes['href'] ?? '') != url.resolve('/?p=$post'))) {
        rejectStructure(HentaiReaderStage.article);
      }
    }

    // Related posts can be nested in the main article. Only the nearest
    // article owns a player or download, even when the body ID matched.
    bool ownedByMain(Element element) {
      var parent = element.parent;
      while (parent != null && parent.localName != 'article') {
        parent = parent.parent;
      }
      return parent == article;
    }

    final media = RegExp(r'^https://cdn\.hentaiasmr\.moe/mf/([1-9]\d*)/([1-9]\d*)\.mp3$');
    final files = <AudioFile>[];
    Work detail() => Work(
      id: SourceHtmlParser.stableNegativeId('hentai:$id'),
      title: _adapter._cleanDetailTitle(titles.first, id),
      sourceUrl: url.toString(),
      sourceId: id,
      children: files,
      duration: source.durationSeconds,
      name: source.circle,
      images: source.coverUrl == null ? null : [source.coverUrl!],
    );

    // A download link is never proof of a playable track. Do not salvage
    // downloads from a broken player or follow placeholder/archive links.
    if (!RegExp(r'\bplaylist\s*[=:.]').hasMatch(data)) {
      final seen = <String>{};
      for (final a in article.querySelectorAll('a[download][href], #download-button-container a[href]')) {
        final href = a.attributes['href']!;
        final link = media.firstMatch(href);
        if (link == null || link[1] != post || link[2]!.length > 12 ||
            !ownedByMain(a) || !seen.add(href)) {
          continue;
        }
        files.add(AudioFile(
          title: '${link[2]}.mp3',
          type: 'download',
          hash: '${source.source.id}:${source.localId}:download:${link[2]}',
          mediaDownloadUrl: href,
        ));
      }
      if (files.isNotEmpty) return (work: detail(), files: [for (final file in files) file.toJson()]);
    }
    final scripts = doc.querySelectorAll('script').where((s) => s.text.contains('playlist.push'));
    final script = scripts.singleOrNull;
    if (script == null || script.attributes.containsKey('src') || !ownedByMain(script)) {
      rejectStructure(HentaiReaderStage.playlist);
    }

    // Match only contiguous literal entries in the player's own playlist.
    // Ignore images, related links and scripts; never evaluate JavaScript.
    final text = script.text;
    final declaration = RegExp(
      r'const playlist = \[\];\s*const trackListContainer = document\.getElementById\("[\w-]+"\);\s*',
    ).firstMatch(text);
    if (declaration == null || declaration.end != text.indexOf('playlist.push')) {
      rejectStructure(HentaiReaderStage.declaration);
    }
    final entry = RegExp(
      r'playlist\.push\(\s*\{\s*file:\s*"([^"\\]*)"'
      r'\s*,\s*image:\s*"[^"\\]*"\s*,\s*title:\s*"([^"\\]*)"\s*\}\s*\);\s*',
    );
    var offset = declaration.end;
    while (text.startsWith('playlist.push', offset)) {
      final match = entry.matchAsPrefix(text, offset);
      if (match == null) rejectStructure(HentaiReaderStage.entry);
      final n = files.length + 1;
      // Count each field checked through the first bad pair, not later entries.
      final link = media.firstMatch(match[1]!);
      final validUrl = link != null && link[1] == post && link[2] == '$n';
      if (validUrl) _validUrls++;
      if (match[2] != 'Track $n') rejectStructure(HentaiReaderStage.track);
      _validTracks++;
      if (!validUrl) rejectStructure(HentaiReaderStage.cdn);
      files.add(AudioFile(
        title: match[2]!,
        type: 'audio',
        hash: '${source.source.id}:${source.localId}:${files.length}',
        mediaDownloadUrl: match[1]!,
      ));
      offset = match.end;
    }
    final setup = RegExp(r'jwplayer\("[\w-]+"\)\.setup\(\{\s*playlist:\s*playlist\s*[,}]');
    if (setup.matchAsPrefix(text, offset) == null || text.indexOf('playlist.push', offset) != -1) {
      rejectStructure(HentaiReaderStage.setup);
    }
    return (
      work: detail(),
      files: VirtualChapters.expand(
        HentaiAsmrSourceAdapter.trackFiles(files), article.outerHtml, source.durationSeconds,
      ),
    );
  }
}
