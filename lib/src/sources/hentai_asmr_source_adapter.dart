import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:html/dom.dart' show Element;
import 'package:html/parser.dart' as html;

import '../models/work.dart';
import '../services/log_service.dart';
import '../services/vpn_route.dart';
import 'catalog_filter.dart';
import 'catalog_pager.dart';
import 'labeled_audio_metadata.dart';
import 'source_adapter.dart';
import 'source_html_parser.dart';
import 'unified_source_models.dart';
import 'virtual_chapters.dart';

part 'hentai_asmr_detail_reader.dart';

class HentaiAsmrChallenge implements Exception {}

class HentaiAsmrSourceAdapter
    with PagedCatalog
    implements UnifiedSourceAdapter, CatalogCountAwareSourceAdapter {
  static const String baseUrl = 'https://hentaiasmr.moe';
  static const int _sitePageSize = 15;

  final Dio _dio;
  final Map<String, int> _lastSitePageCache = <String, int>{};
  final Map<String, int> _totalCountCache = <String, int>{};

  HentaiAsmrSourceAdapter({Dio? dio}) : _dio = dio ?? Dio() {
    _dio.options
      ..connectTimeout = const Duration(seconds: 12)
      ..receiveTimeout = const Duration(seconds: 20)
      ..headers['User-Agent'] = 'Hiraukan/3.8 UnifiedSources'
      ..headers['Accept'] = 'text/html,application/xhtml+xml';
  }

  @override
  UnifiedSourceKind get kind => UnifiedSourceKind.hentaiAsmr;

  @override
  int? knownTotalCount(String keyword) =>
      _totalCountCache[keyword.trim().toLowerCase()];

  @override
  Future<SourceSearchPage> browse({
    required int page,
    required int pageSize,
    required String feed,
    CatalogFilter filter = CatalogFilter.all,
  }) {
    final reader = feed == 'reader';
    // Mixed video/audio archives have a variable number of RJ links. A
    // fixed offset into 15 results repeats or drops works at page boundaries.
    return pagerFor(feed).read(
      filter: filter,
      page: page,
      pageSize: pageSize,
      maxRounds: (pageSize / 10).ceil() + 2,
      // An 18-post page can be followed by a 15-post page containing only
      // already seen works. Keep the same request budget across the overlap.
      allowFullOverlap: true,
      // A single-source page can retry in place. Combined results can
      // advance on other providers, so keep any verified rows there.
      keepPartialOnError: page == 1 || feed.startsWith('combined:'),
      load: (sitePage) async {
        final String html;
        try {
          html = reader ? await _readArchive(sitePage) : await _getHtml(_catalogUrl('', sitePage));
        } on DioException catch (error) {
          reportCatalogFailure(kind, sitePage, error, reader: reader);
          rethrow;
        }
        final current = RegExp(r'''<a class=["']current["']>(\d+)</a>''').firstMatch(html);
        if ((reader || current != null) && current?[1] != '$sitePage') {
          throw const FormatException('Unexpected HentaiASMR page');
        }
        final items = _parseCatalogPage(html, reader: reader);
        if (items.isEmpty && !html.contains('data-video-uid')) {
          throw const FormatException('No HentaiASMR catalog found');
        }
        return SourceSearchPage(
          items: items,
          totalCount: items.length,
          hasMore: _parseLastSitePage(html, fallback: sitePage) > sitePage,
        );
      },
    );
  }

  // The catalog reader takes a page number only. Detail consent is separate.
  Future<String> _readArchive(int page) async {
    final url = _catalogUrl('', page);
    final response = await _dio.fetch<String>(RequestOptions(
      path: 'https://r.jina.ai/$url',
      connectTimeout: _dio.options.connectTimeout,
      receiveTimeout: _dio.options.receiveTimeout,
      followRedirects: false,
      responseType: ResponseType.plain,
      headers: const {
        'User-Agent': 'Hiraukan/3.8 UnifiedSources',
        'Accept': 'text/html',
        'X-Return-Format': 'html',
      },
    ));
    final html = response.data ?? '';
    final canonical = page == 1 ? baseUrl : url;
    if (!html.contains('<link rel="canonical" href="$canonical">')) {
      throw const FormatException('Unexpected HentaiASMR archive');
    }
    return html;
  }

  @override
  Future<SourceSearchPage> search({
    required String keyword,
    required int page,
    required int pageSize,
  }) async {
    final trimmedKeyword = keyword.trim();
    final cacheKey = trimmedKeyword.toLowerCase();
    final logicalPage = page < 1 ? 1 : page;
    final logicalPageSize = pageSize < 1 ? 1 : pageSize;
    if (trimmedKeyword.isEmpty) {
      return browse(page: logicalPage, pageSize: logicalPageSize, feed: 'single');
    }
    final startIndex = (logicalPage - 1) * logicalPageSize;

    final cachedTotal = _totalCountCache[cacheKey];
    if (logicalPage > 1 && cachedTotal != null && startIndex >= cachedTotal) {
      return SourceSearchPage(
        items: const [],
        totalCount: cachedTotal,
        hasMore: false,
      );
    }

    final firstSitePage = (startIndex ~/ _sitePageSize) + 1;
    final offsetInFirstSitePage = startIndex % _sitePageSize;
    final firstHtml = await _getHtml(
      _catalogUrl(trimmedKeyword, firstSitePage),
    );
    final firstItems = _parseCatalogPage(firstHtml);
    if (firstItems.isEmpty && SourceHtmlParser.unavailableCatalog(firstHtml)) {
      throw const FormatException('Invalid HentaiASMR search response');
    }

    final discoveredLastSitePage =
        _parseLastSitePage(firstHtml, fallback: firstSitePage);
    int lastSitePage;
    if (logicalPage == 1) {
      // Page one contains the provider's "last" navigation link. Refresh it
      // instead of keeping an old session count forever, because HentaiASMR's
      // archive grows independently from Hiraukan releases.
      lastSitePage = discoveredLastSitePage;
      _lastSitePageCache[cacheKey] = lastSitePage;
      _totalCountCache.remove(cacheKey);
    } else {
      lastSitePage =
          _lastSitePageCache[cacheKey] ?? discoveredLastSitePage;
      if (lastSitePage < firstSitePage) lastSitePage = firstSitePage;
      _lastSitePageCache[cacheKey] = lastSitePage;
    }

    final requestedEndIndex = startIndex + logicalPageSize - 1;
    var finalSitePage = (requestedEndIndex ~/ _sitePageSize) + 1;
    if (finalSitePage > lastSitePage) finalSitePage = lastSitePage;

    final parsedPages = <int, List<SourceWorkCandidate>>{
      firstSitePage: firstItems,
    };
    final pagesToFetch = <int>{};
    for (var sitePage = firstSitePage + 1;
        sitePage <= finalSitePage;
        sitePage++) {
      pagesToFetch.add(sitePage);
    }

    // Resolve the provider-authoritative archive size by also reading its last
    // page. HentaiASMR serves 15 entries per catalog page. The final page can
    // contain fewer entries, so reading it prevents the Hiraukan pager from
    // truncating the archive.
    final needsTotalCount = !_totalCountCache.containsKey(cacheKey);
    if (needsTotalCount && lastSitePage != firstSitePage) {
      pagesToFetch.add(lastSitePage);
    }

    if (pagesToFetch.isNotEmpty) {
      final pageNumbers = pagesToFetch.toList()..sort();
      final htmlPages = await Future.wait(
        pageNumbers.map(
          (sitePage) => _getHtml(_catalogUrl(trimmedKeyword, sitePage)),
        ),
      );
      for (var index = 0; index < pageNumbers.length; index++) {
        parsedPages[pageNumbers[index]] = _parseCatalogPage(htmlPages[index]);
      }
    }

    var totalCount = _totalCountCache[cacheKey];
    if (totalCount == null) {
      final lastItems =
          parsedPages[lastSitePage] ?? const <SourceWorkCandidate>[];
      // If the provider changes the markup on an old final page, prefer a
      // conservative upper bound over hiding that page completely. Once the
      // page is parseable again the exact count replaces this value.
      final lastPageCount =
          lastItems.isEmpty && lastSitePage > 1 ? _sitePageSize : lastItems.length;
      totalCount =
          ((lastSitePage - 1) * _sitePageSize) + lastPageCount;
      _totalCountCache[cacheKey] = totalCount;
    }

    final combined = <SourceWorkCandidate>[];
    for (var sitePage = firstSitePage;
        sitePage <= finalSitePage;
        sitePage++) {
      combined.addAll(parsedPages[sitePage] ?? const <SourceWorkCandidate>[]);
    }

    final items = combined
        .skip(offsetInFirstSitePage)
        .take(logicalPageSize)
        .toList(growable: false);
    final hasMore = finalSitePage < lastSitePage ||
        combined.length > offsetInFirstSitePage + items.length;

    return SourceSearchPage(
      items: items,
      totalCount: totalCount,
      hasMore: hasMore,
    );
  }

  String _catalogUrl(String keyword, int sitePage) {
    // The archive redirects /page/N/ to /page/N, including keyword searches.
    final url = sitePage <= 1 ? '$baseUrl/' : '$baseUrl/page/$sitePage';
    return keyword.isEmpty ? url : '$url?s=${Uri.encodeQueryComponent(keyword)}';
  }

  int _parseLastSitePage(String html, {required int fallback}) {
    var lastPage = fallback;
    final pagePattern = RegExp(
      r'''/page/(\d+)(?=[/?#"'<\s]|$)''',
      caseSensitive: false,
    );
    for (final match in pagePattern.allMatches(html)) {
      final value = int.tryParse(match.group(1)!);
      if (value != null && value > lastPage) lastPage = value;
    }
    return lastPage;
  }

  List<SourceWorkCandidate> _parseCatalogPage(String html, {bool reader = false}) {
    final base = Uri.parse(baseUrl);
    final anchorPattern = RegExp(
      r'''<a\b[^>]*href=["']([^"']+)["'][^>]*>(.*?)</a>''',
      caseSensitive: false,
      dotAll: true,
    );

    // HentaiASMR has used more than one permalink shape over its lifetime:
    // current entries commonly use /RJxxxx.html while older archive entries
    // can use /RJxxxx/. Parsing every work anchor by canonical ID keeps both
    // generations visible instead of silently dropping the older archive.
    final entries = <String, _CatalogEntryBuilder>{};
    final order = <String>[];
    for (final match in anchorPattern.allMatches(html)) {
      final rawUrl = SourceHtmlParser.decodeEntities(match.group(1)!.trim());
      final body = match.group(2)!;
      final canonical = SourceHtmlParser.extractCanonicalId(rawUrl) ??
          SourceHtmlParser.extractCanonicalId(body);
      if (canonical == null ||
          !_looksLikeWorkDetailUrl(rawUrl, canonical, base: base)) {
        continue;
      }

      final localId = canonical.toUpperCase();
      final detailUrl =
          SourceHtmlParser.resolveUrl(rawUrl, base: base) ?? rawUrl;
      if (reader && !detailUrl.startsWith('$baseUrl/')) continue;
      final plain = SourceHtmlParser.stripTags(body);
      final candidateTitle = _cleanCatalogTitle(plain, canonical);
      final duration = SourceHtmlParser.parseDurationSeconds(plain);
      var cover = SourceHtmlParser.extractFirstImage(body, base: base);
      if (reader && cover != null && !cover.startsWith('$baseUrl/')) cover = null;

      final existing = entries[localId];
      if (existing == null) {
        order.add(localId);
        entries[localId] = _CatalogEntryBuilder(
          localId: localId,
          canonicalId: canonical,
          detailUrl: detailUrl,
          title: candidateTitle,
          durationSeconds: duration,
          coverUrl: cover,
        );
      } else {
        existing.absorb(
          title: candidateTitle,
          durationSeconds: duration,
          coverUrl: cover,
        );
      }
    }

    return order.map((localId) {
      final entry = entries[localId]!;
      final title = entry.title.isEmpty ? entry.canonicalId : entry.title;
      final ref = UnifiedSourceRef(
        source: kind,
        localId: entry.localId,
        canonicalId: entry.canonicalId,
        detailUrl: entry.detailUrl,
        coverUrl: entry.coverUrl,
        title: title,
        durationSeconds: entry.durationSeconds,
      );
      final work = Work(
        id: SourceHtmlParser.stableNegativeId('hentai:${entry.localId}'),
        title: title,
        age: 'R18',
        duration: entry.durationSeconds,
        images: entry.coverUrl == null ? null : [entry.coverUrl!],
        sourceUrl: entry.detailUrl,
        sourceId: entry.canonicalId,
      );
      return SourceWorkCandidate(work: work, ref: ref);
    }).toList(growable: false);
  }

  bool _looksLikeWorkDetailUrl(
    String rawUrl,
    String canonical, {
    required Uri base,
  }) {
    final resolved = SourceHtmlParser.resolveUrl(rawUrl, base: base);
    final uri = Uri.tryParse(resolved ?? rawUrl);
    if (uri == null) return false;

    final host = uri.host.toLowerCase().replaceFirst('www.', '');
    if (host.isNotEmpty && host != 'hentaiasmr.moe') return false;

    // Requiring the ID in the path rejects search links such as /?s=RJxxxx
    // while accepting both /RJxxxx.html and the legacy /RJxxxx/ permalink.
    return uri.path.toUpperCase().contains(canonical.toUpperCase());
  }

  String _cleanCatalogTitle(String plain, String canonical) {
    var title = plain;
    title = title.replaceAll(
      RegExp(RegExp.escape(canonical), caseSensitive: false),
      ' ',
    );
    title = title
        .replaceFirst(
          RegExp(
            r'^\s*\d+\s+(?:(?:\d{1,2}:)?\d{1,2}:\d{2})\s+\d+\s+',
          ),
          '',
        )
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return title;
  }

  Future<(Uri, String)> _page(UnifiedSourceRef ref) async {
    final expected = ref.canonicalId ?? ref.localId;
    final base = SourceHtmlParser.publicDetailUri(ref.detailUrl, baseUrl, expected);
    final html = await _getHtml(base.toString(), detail: true);
    final title = SourceHtmlParser.extractTitle(html);
    if (RegExp(r'^(Just a moment|Attention Required|Verify you are human)', caseSensitive: false)
            .hasMatch(title ?? '') ||
        html.contains('/cdn-cgi/challenge-platform/')) {
      throw HentaiAsmrChallenge();
    }
    SourceHtmlParser.requireMatchingWork(expected, title);
    return (base, html);
  }

  @override
  Future<Work> loadDetail(UnifiedSourceRef ref) async => (await loadPage(ref)).work;

  Future<({Work work, List<dynamic> files})> loadPage(UnifiedSourceRef ref) async {
    final (base, html) = await _page(ref).onError<DioException>((error, _) {
      if (error.response?.statusCode == 403 &&
          HentaiDetailDenied._eligible(ref, error.requestOptions.uri)) {
        throw HentaiDetailDenied._(ref, this);
      }
      throw error;
    });
    final rawTitle = SourceHtmlParser.extractTitle(html) ?? ref.title ?? ref.localId;
    final canonical = ref.canonicalId ?? SourceHtmlParser.extractCanonicalId('$rawTitle $html');
    final title = _cleanDetailTitle(rawTitle, canonical);
    final cover = SourceHtmlParser.extractFirstImage(html, base: base) ?? ref.coverUrl;
    final metadata = LabeledAudioMetadata(html, source: kind.id);
    final description = metadata.description;
    final repeatedTitle =
        description != null &&
        _cleanDetailTitle(description, canonical).toLowerCase() == title.toLowerCase();

    final work = Work(
      id: SourceHtmlParser.stableNegativeId('hentai:${canonical ?? ref.localId}'),
      title: title,
      name: metadata.circle ?? ref.circle,
      vas: metadata.vas,
      tags: metadata.tags,
      release: metadata.release,
      age: metadata.age,
      duration: metadata.duration ?? ref.durationSeconds,
      images: cover == null ? null : [cover],
      sourceUrl: base.toString(),
      sourceId: canonical,
      description: repeatedTitle ? null : description,
      children: _audioFiles(html, base, ref),
    );
    return (work: work, files: VirtualChapters.expand(trackFiles(work.children!), html, work.duration));
  }

  List<AudioFile> _audioFiles(String html, Uri base, UnifiedSourceRef ref) {
    // Preserve the URL extractor's order: the existing playback IDs use it.
    final urls = SourceHtmlParser.extractAudioUrls(html, base: base);
    final key = SourceHtmlParser.canonicalMatchKey(ref.canonicalId ?? base.path);
    final titles = <String, String>{};
    final durations = <String, int>{};
    final elements = RegExp(
      r'<a\b([^>]*)>(.*?)</a>|<(?:audio|source)\b([^>]*)>',
      caseSensitive: false,
      dotAll: true,
    );
    final attributes = RegExp(
      r'''(?:^|\s)(href|src|data-title|title|data-duration)\s*=\s*(['"])(.*?)\2''',
      caseSensitive: false,
      dotAll: true,
    );
    for (final element in elements.allMatches(LabeledAudioMetadata.visibleMarkup(html))) {
      final fields = {
        for (final attr in attributes.allMatches(element[1] ?? element[3]!))
          attr[1]!.toLowerCase(): attr[3]!,
      };
      final url = SourceHtmlParser.resolveUrl(fields['href'] ?? fields['src'], base: base);
      if (url == null) continue;
      final text = SourceHtmlParser.stripTags(element[2] ?? '');
      final timed = RegExp(r'^(.*?)\s*[(（](\d+:[\d:]+)[)）]$').firstMatch(text);
      final time = fields['data-duration'] ?? timed?[2] ?? '';
      final seconds = RegExp(r'^\d{1,6}$').hasMatch(time)
          ? int.parse(time)
          : LabeledAudioMetadata.clockDuration(time);
      if (seconds != null && seconds > 0) durations[url] = seconds;
      final explicit = fields['data-title'] ?? (element[3] != null ? fields['title'] : null);
      if (explicit == null && timed != null && seconds == null) continue;
      final label = explicit ?? timed?.group(1) ?? text;
      final name = SourceHtmlParser.stripTags(label);
      if (name.isNotEmpty &&
          name.length <= 220 &&
          !name.contains('://') &&
          !RegExp(
            r'^(?:play\b|listen\b|download\b|再生|ダウンロード|[\d:]+$)',
            caseSensitive: false,
          ).hasMatch(name)) {
        if (explicit != null || !titles.containsKey(url)) titles[url] = name;
      }
    }
    return [
      for (final (index, url) in urls.indexed)
        if (!SourceHtmlParser.conflictsWithWork(key, Uri.tryParse(url)?.path))
          AudioFile(
            title: titles[url] ?? SourceHtmlParser.basenameFromUrl(url, index),
            type: 'audio',
            hash: '${kind.id}:${ref.localId}:$index',
            mediaDownloadUrl: url,
            duration: durations[url],
          ),
    ];
  }

  String _cleanDetailTitle(String rawTitle, String? canonical) {
    var title = SourceHtmlParser.stripTags(rawTitle).trim();
    if (canonical != null && canonical.isNotEmpty) {
      final escaped = RegExp.escape(canonical);
      title = title
          .replaceFirst(
            RegExp(
              '^\\s*[\\[（(]?\\s*$escaped\\s*[\\]）)]?\\s*[-:：|]?\\s*',
              caseSensitive: false,
            ),
            '',
          )
          .trim();
    }

    // WordPress page titles may append the provider name. It is useful as a
    // browser title but noisy in Hiraukan where the source is already shown.
    title = title
        .replaceFirst(
          RegExp(r'\s*[-|｜]\s*HentaiASMR.*$', caseSensitive: false),
          '',
        )
        .trim();

    return title.isEmpty ? (canonical ?? refallback(rawTitle)) : title;
  }

  String refallback(String value) {
    final cleaned = SourceHtmlParser.stripTags(value).trim();
    return cleaned.isEmpty ? 'HentaiASMR' : cleaned;
  }

  @override
  Future<List<dynamic>> loadTracks(UnifiedSourceRef ref) async {
    // Only an explicit detail request can offer the public reader on 403.
    final (base, html) = await _page(ref);
    final files = trackFiles(_audioFiles(html, base, ref));
    return VirtualChapters.expand(files, html, LabeledAudioMetadata(html, source: kind.id).duration ?? ref.durationSeconds);
  }

  static List<dynamic> trackFiles(List<AudioFile> files) {
    return files.asMap().entries.map((entry) {
      final file = entry.value;
      final url = file.mediaDownloadUrl!;
      return <String, dynamic>{
        'title': file.title,
        'downloadFileName': SourceHtmlParser.basenameFromUrl(url, entry.key),
        if (file.duration != null) 'duration': file.duration,
        'type': 'audio',
        'hash': file.hash,
        'mediaStreamUrl': url,
      };
    }).toList(growable: false);
  }

  @override
  Future<UnifiedSourceHealth> checkHealth() async {
    try {
      final response = await _dio.get<String>(
        '$baseUrl/',
        options: Options(
          responseType: ResponseType.plain,
          validateStatus: (status) => status != null && status < 500,
        ),
      );
      final status = response.statusCode ?? 0;
      return status >= 200 && status < 400
          ? UnifiedSourceHealth.healthy
          : UnifiedSourceHealth.degraded;
    } catch (_) {
      return UnifiedSourceHealth.broken;
    }
  }

  Future<String> _getHtml(String url, {bool detail = false}) async {
    try {
      final response = await _dio.get<String>(
        url,
        options: Options(
          responseType: ResponseType.plain,
          headers: {'Referer': '$baseUrl/'},
          followRedirects: false,
          validateStatus: (status) => status != null && status >= 200 && status < 300,
        ),
      );
      if (detail) _report(response);
      return response.data ?? '';
    } on DioException catch (error) {
      if (detail) _report(error.response, error.type);
      rethrow;
    }
  }

  void _report(Response? response, [DioExceptionType? error]) {
    final status = response?.statusCode;
    final mime = response?.headers['content-type']?.firstOrNull?.split(';').first.toLowerCase();
    final type = const {'text/html', 'text/plain', 'application/json'}.contains(mime) ? mime : 'other';
    final redirect = status != null && status >= 300 && status < 400;
    LogService.instance.info(
      'HentaiASMR direct detail: ${status == null ? error?.name : 'HTTP $status'} '
      'type=$type redirect=$redirect',
      tag: 'Source',
    );
  }
}

class _CatalogEntryBuilder {
  _CatalogEntryBuilder({
    required this.localId,
    required this.canonicalId,
    required this.detailUrl,
    required this.title,
    required this.durationSeconds,
    required this.coverUrl,
  });

  final String localId;
  final String canonicalId;
  final String detailUrl;
  String title;
  int? durationSeconds;
  String? coverUrl;

  void absorb({
    required String title,
    required int? durationSeconds,
    required String? coverUrl,
  }) {
    if (title.isNotEmpty && title.length > this.title.length) {
      this.title = title;
    }
    this.durationSeconds ??= durationSeconds;
    this.coverUrl ??= coverUrl;
  }
}
