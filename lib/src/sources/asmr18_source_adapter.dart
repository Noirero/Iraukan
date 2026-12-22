import 'package:dio/dio.dart';

import '../models/work.dart';
import '../utils/source_request_headers.dart';
import 'catalog_filter.dart';
import 'catalog_pager.dart';
import 'html_audio_site_source_adapter.dart';
import 'labeled_audio_metadata.dart';
import 'source_html_parser.dart';
import 'unified_source_models.dart';
import 'virtual_chapters.dart';

class Asmr18Chapter {
  final String id;
  final String title;
  final int startSeconds;
  final int? endSeconds;
  final int? durationSeconds;

  const Asmr18Chapter({
    required this.id,
    required this.title,
    required this.startSeconds,
    this.endSeconds,
    this.durationSeconds,
  });
}

class Asmr18PageParser {
  const Asmr18PageParser._();

  static String? canonicalId(String html) =>
      SourceHtmlParser.extractCanonicalId(html);

  static String title(String html, {String? fallback, String? canonical}) {
    var value = SourceHtmlParser.extractTitle(html) ?? fallback ?? '';
    value = SourceHtmlParser.stripTags(value)
        .replaceFirst(
          RegExp(
            r'\s*[\-–—|]\s*(?:男子向け|乙女向け|全年齢向け)?\s*'
            r'[\-–—|]?\s*同人ボイス\s+ASMR\+18\s*$',
            caseSensitive: false,
          ),
          '',
        )
        .trim();
    if (canonical != null && canonical.isNotEmpty) {
      value = value
          .replaceAll(
            RegExp(RegExp.escape(canonical), caseSensitive: false),
            ' ',
          )
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
    }
    return value.isEmpty ? (canonical ?? fallback ?? '') : value;
  }

  static LabeledAudioMetadata metadata(String html) =>
      LabeledAudioMetadata(html, source: UnifiedSourceKind.asmr18.id);

  static String? releaseDate(String html, {String? canonical}) => metadata(html).release;

  static List<String> voiceActors(String html, {String? canonical}) =>
      metadata(html).vas?.map((v) => v.name).toList() ?? const [];

  static String? circle(String html, {String? canonical}) => metadata(html).circle;

  static List<String> genres(String html, {String? canonical}) =>
      metadata(html).tags?.map((t) => t.name).toList() ?? const [];

  static Map<int, String> _chapterTitles(String markup) {
    final titles = <int, String>{};

    final anchors = RegExp(
      r'''<a\b[^>]*>(.*?)</a>''',
      caseSensitive: false,
      dotAll: true,
    );
    for (final match in anchors.allMatches(markup)) {
      final text = SourceHtmlParser.stripTags(match.group(1) ?? '')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      final time = RegExp(r'(\d{1,2}:\d{2}:\d{2})\s*$').firstMatch(text);
      if (time == null) continue;
      final start = _timestampSeconds(time.group(1)!);
      if (start == null) continue;
      final chapterTitle = text.substring(0, time.start).trim();
      if (chapterTitle.isNotEmpty && !_looksLikeChapterTitle(chapterTitle)) continue;
      if (chapterTitle.isNotEmpty && titles[start]?.isNotEmpty == true && titles[start] != chapterTitle) {
        return const {};
      }
      // A timestamp-only control can precede the named link at the same time.
      if (titles[start]?.isNotEmpty != true) titles[start] = chapterTitle;
    }

    return titles;
  }

  static List<Asmr18Chapter> chapters(String html, {int? totalDuration}) {
    final markup = LabeledAudioMetadata.visibleMarkup(html);
    final titles = _chapterTitles(markup);
    if (titles.isEmpty) return const [];

    // v1 progress keys counted every timestamp, including hidden controls.
    // Reserve their slots without using them as playback boundaries.
    final legacy = markup == html ? titles : _chapterTitles(html);
    final slots = legacy.keys.toList()..sort();
    final ids = {for (final (i, start) in slots.indexed) start: i + 1};
    final starts = titles.keys
        .where((s) => titles[s]!.isNotEmpty && (totalDuration == null || s < totalDuration))
        .toList()..sort();
    final declaredDurations = _declaredTrackDurations(markup);
    final number = RegExp(r'^(?:track\s*)?(\d+)(?=$|[\s_.])', caseSensitive: false);
    final result = <Asmr18Chapter>[];

    for (final (index, start) in starts.indexed) {
      final title = titles[start]!;
      final id = ids.putIfAbsent(start, () => ids.length + 1);
      final key = number.firstMatch(title)?[1];
      final declared = key == null ? null : declaredDurations[int.tryParse(key)];
      int? end;
      if (index + 1 < starts.length) {
        end = starts[index + 1];
      } else if (totalDuration != null && totalDuration > start) {
        end = totalDuration;
      } else if (declared != null) {
        end = start + declared;
      }
      result.add(
        Asmr18Chapter(
          id: 'chapter-$id',
          title: title,
          startSeconds: start,
          endSeconds: end,
          durationSeconds: end == null ? null : end - start,
        ),
      );
    }
    return result;
  }

  static bool _looksLikeChapterTitle(String value) {
    final normalized = value.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (normalized.isEmpty || normalized.length > 220) return false;

    final lower = normalized.toLowerCase();
    const scriptSignals = <String>[
      'string.fromcharcode',
      'tostring(36)',
      'function(',
      '=>',
      'document.',
      'window.',
      'eval(',
      'replace(/',
    ];
    if (scriptSignals.any(lower.contains)) return false;

    // A real chapter title may contain punctuation, but dense JavaScript-like
    // punctuation around a timestamp is a strong signal that an ad/player
    // script leaked into the anchor scan.
    final scriptPunctuation =
        RegExp(r'[{};=]').allMatches(normalized).length;
    if (scriptPunctuation >= 4) return false;

    return true;
  }

  static int? totalDurationSeconds(String html) =>
      metadata(html).duration ?? chapters(html).lastOrNull?.endSeconds;

  static List<String> playableCandidates(
    String html, {
    required Uri pageUri,
  }) {
    final result = <String>{
      ...SourceHtmlParser.extractPlayableUrls(html, base: pageUri),
    };
    final unpacked = unpackPlayerScripts(html);
    for (final script in unpacked) {
      result.addAll(SourceHtmlParser.extractPlayableUrls(script, base: pageUri));
    }
    return result.toList(growable: false);
  }

  static List<String> unpackPlayerScripts(String html) {
    final normalized = html.replaceAll(r'\/', '/');
    final packed = RegExp(
      r'''eval\(function\(p,a,c,k,e,d\)\{.*?\}\((.*?)\)\)''',
      caseSensitive: false,
      dotAll: true,
    );
    final result = <String>[];
    for (final match in packed.allMatches(normalized)) {
      final args = match.group(1) ?? '';
      final wordsMatch = RegExp(
        r'''['"]([^'"]+)['"]\.split\(['"]\|['"]\)''',
      ).firstMatch(args);
      final codeMatch = RegExp(r'''^\s*['"]([^'"]*)['"]''').firstMatch(args);
      if (wordsMatch == null || codeMatch == null) continue;

      final words = wordsMatch.group(1)!.split('|');
      var code = codeMatch.group(1)!;
      code = code.replaceAllMapped(RegExp(r'\b([0-9a-z]+)\b'), (tokenMatch) {
        final token = tokenMatch.group(1)!;
        final index = int.tryParse(token, radix: 36);
        if (index == null || index < 0 || index >= words.length) return token;
        final replacement = words[index];
        return replacement.isEmpty ? token : replacement;
      });
      result.add(code);
    }
    return result;
  }

  static Map<int, int> _declaredTrackDurations(String html) {
    final text = _plainText(html);
    final result = <int, int>{};
    final matches = RegExp(
      r'Track\s*(\d+)\b[^\n\r]{0,250}?'
      r'\((\d{1,2}:\d{2}(?::\d{2})?)\)',
      caseSensitive: false,
    ).allMatches(text);
    for (final match in matches) {
      final trackNumber = int.tryParse(match.group(1)!);
      final duration = _timestampSeconds(match.group(2)!);
      if (trackNumber != null && duration != null && duration > 0) {
        result.putIfAbsent(trackNumber, () => duration);
      }
    }
    return result;
  }

  static String _plainText(String html) {
    return html
        .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
        .replaceAll(
          RegExp(
            r'</(?:p|div|li|tr|td|th|h[1-6]|section|article)>',
            caseSensitive: false,
          ),
          '\n',
        )
        .split('\n')
        .map(SourceHtmlParser.stripTags)
        .where((line) => line.isNotEmpty)
        .join('\n');
  }

  static int? _timestampSeconds(String value) {
    final parts = value.split(':');
    if (parts.length != 2 && parts.length != 3) return null;
    final seconds = int.tryParse(parts.last);
    final minutes = int.tryParse(parts[parts.length - 2]);
    final hours = parts.length == 3 ? int.tryParse(parts.first) : 0;
    if (seconds == null || minutes == null || hours == null) return null;
    if (seconds > 59 || minutes > 59 || hours < 0) return null;
    return hours * 3600 + minutes * 60 + seconds;
  }
}

enum Asmr18CatalogCategory {
  all('all', 'Semua', null),
  boys('boys', 'Boys', 'boys'),
  girls('girls', 'Girls', 'girls'),
  allAges('allages', 'All Ages', 'allages');

  const Asmr18CatalogCategory(this.id, this.label, this.path);

  final String id;
  final String label;
  final String? path;
}

class Asmr18SourceAdapter extends HtmlAudioSiteSourceAdapter {
  static const String baseUrl = 'https://asmr18.fans';
  static const String _userAgent = 'Hiraukan/3.8 UnifiedSources';

  final Dio _client;

  factory Asmr18SourceAdapter({Dio? dio}) {
    final client = dio ?? Dio();
    return Asmr18SourceAdapter._(client);
  }

  Asmr18SourceAdapter._(Dio client)
      : _client = client,
        super(
          kind: UnifiedSourceKind.asmr18,
          baseUrl: baseUrl,
          cacheNamespace: 'asmr18',
          catalogUrlBuilder: _catalogUrl,
          detailUrlMatcher: _isDetailUrl,
          dio: client,
        );

  static const int _providerPageSize = 24;
  final _browse = <(Asmr18CatalogCategory, bool), CatalogPager>{};
  String? _query;
  CatalogPager _search = CatalogPager();

  @override
  Future<SourceSearchPage> search({
    required String keyword,
    required int page,
    required int pageSize,
  }) {
    return searchWithCategory(
      keyword: keyword,
      page: page,
      pageSize: pageSize,
      category: Asmr18CatalogCategory.all,
    );
  }

  Future<SourceSearchPage> searchWithCategory({
    required String keyword,
    required int page,
    required int pageSize,
    required Asmr18CatalogCategory category,
    CatalogFilter filter = CatalogFilter.all,
    bool combined = false,
  }) async {
    final logicalPage = page < 1 ? 1 : page;
    final logicalPageSize = pageSize < 1 ? 1 : pageSize;
    final categories = category.path == null
        ? const <String>['boys', 'girls', 'allages']
        : <String>[category.path!];

    final query = keyword.trim();
    final CatalogPager pager;
    if (query.isEmpty) {
      pager = _browse.putIfAbsent((category, combined), CatalogPager.new);
    } else {
      final key = '${category.id}:$query';
      if (_query != key) {
        _search = CatalogPager();
        _query = key;
      }
      pager = _search;
    }
    // The homepage has separate sections, not one chronological archive.
    // Preserve site order within each category and round, not response timing.
    var active = categories;
    return pager.read(
      filter: filter,
      page: logicalPage,
      pageSize: logicalPageSize,
      maxRounds: (logicalPageSize / _providerPageSize).ceil() + 2,
      load: (providerPage) async {
        final pages = await Future.wait([
          for (final path in active)
            _searchCategoryPage(category: path, keyword: query, page: providerPage),
        ]);
        final available = pages.whereType<SourceSearchPage>().toList();
        if (available.isEmpty) {
          throw StateError('ASMR+18 catalog categories are unavailable');
        }
        if (available.length == pages.length) {
          active = [
            for (var i = 0; i < pages.length; i++)
              if (pages[i]?.hasMore == true) active[i],
          ];
        }
        final items = available.expand((page) => page.items).toList();
        return SourceSearchPage(
          items: items,
          totalCount: items.length,
          hasMore: active.isNotEmpty,
          isPartial: pages.length != available.length,
        );
      },
    );
  }

  Future<SourceSearchPage?> _searchCategoryPage({
    required String category,
    required String keyword,
    required int page,
  }) async {
    try {
      final adapter = HtmlAudioSiteSourceAdapter(
        kind: UnifiedSourceKind.asmr18,
        baseUrl: baseUrl,
        cacheNamespace: 'asmr18:$category',
        catalogUrlBuilder: (query, providerPage) =>
            _categoryCatalogUrl(category, query, providerPage),
        detailUrlMatcher: _isDetailUrl,
        dio: _client,
      );
      final result = await adapter.search(keyword: keyword, page: page, pageSize: 200);
      return keyword.isEmpty && result.items.isEmpty ? null : result;
    } catch (_) {
      return null;
    }
  }

  Future<(Uri, String)> _page(UnifiedSourceRef ref) async {
    final expected = ref.canonicalId ?? ref.localId;
    final uri = SourceHtmlParser.publicDetailUri(ref.detailUrl, baseUrl, expected);
    if (!_isDetailUrl(uri)) throw const FormatException('Invalid ASMR+18 permalink');
    final html = await _getHtml(uri.toString());
    SourceHtmlParser.requireMatchingWork(expected, SourceHtmlParser.extractTitle(html));
    return (uri, html);
  }

  @override
  Future<Work> loadDetail(UnifiedSourceRef ref) async {
    final (pageUri, html) = await _page(ref);
    final canonical = ref.canonicalId ?? Asmr18PageParser.canonicalId(html);
    final parsedTitle = Asmr18PageParser.title(
      html,
      fallback: ref.title ?? ref.localId,
      canonical: canonical,
    );
    final cover =
        SourceHtmlParser.extractFirstImage(html, base: pageUri) ?? ref.coverUrl;
    final metadata = Asmr18PageParser.metadata(html);

    return Work(
      id: SourceHtmlParser.stableNegativeId(
        'asmr18:${canonical ?? ref.localId}',
      ),
      title: parsedTitle,
      name: metadata.circle ?? ref.circle,
      vas: metadata.vas,
      tags: metadata.tags,
      release: metadata.release,
      age: metadata.age,
      duration:
          metadata.duration ??
          Asmr18PageParser.chapters(html).lastOrNull?.endSeconds ??
          ref.durationSeconds,
      images: cover == null ? null : <String>[cover],
      description: metadata.description,
      sourceUrl: pageUri.toString(),
      sourceId: canonical,
    );
  }

  @override
  Future<List<dynamic>> loadTracks(UnifiedSourceRef ref) async {
    final (pageUri, html) = await _page(ref);
    final canonical = ref.canonicalId ?? Asmr18PageParser.canonicalId(html);
    final metadata = Asmr18PageParser.metadata(html);
    final chapters = Asmr18PageParser.chapters(html, totalDuration: metadata.duration ?? ref.durationSeconds);
    final media = await _resolveMediaCandidates(
      html,
      pageUri,
      canonical: canonical,
    );
    if (media.isEmpty) return const [];

    final headers = <String, String>{
      'Referer': pageUri.toString(),
      'Origin': baseUrl,
      'User-Agent': _userAgent,
    };

    // Multiple direct audio files on ASMR+18 are distinct tracks, not mirrors.
    // Keep all of them. Chapter segmentation is only meaningful when the page
    // resolves to one continuous media stream.
    if (media.length > 1 || (media.single.slot != null && chapters.isEmpty)) {
      final files = media.map((entry) {
        final url = entry.url;
        final mediaHash =
            'asmr18:${ref.localId}:media:${SourceHtmlParser.stableNegativeId(url).abs()}';
        return <String, dynamic>{
          'title': SourceHtmlParser.basenameFromUrl(url, entry.slot! - 1),
          'type': 'audio',
          'hash': mediaHash,
          'sourceTrackId': 'media-${entry.slot}',
          'mediaStreamUrl': url,
          'headers': headers,
        };
      }).toList(growable: false);
      return VirtualChapters.expand(files, html, metadata.duration ?? ref.durationSeconds);
    }

    final selectedMedia = media.single.url;
    final mediaHash =
        'asmr18:${ref.localId}:media:${SourceHtmlParser.stableNegativeId(selectedMedia).abs()}';

    if (chapters.isEmpty) {
      return VirtualChapters.expand(<dynamic>[
        <String, dynamic>{
          'title': _looksHls(selectedMedia)
              ? Asmr18PageParser.title(
                  html,
                  fallback: ref.title ?? ref.localId,
                  canonical: canonical,
                )
              : SourceHtmlParser.basenameFromUrl(selectedMedia, 0),
          if (metadata.duration != null) 'duration': metadata.duration,
          'type': 'audio',
          'hash': mediaHash,
          'sourceTrackId': 'full',
          'mediaStreamUrl': selectedMedia,
          'headers': headers,
        },
      ], html, metadata.duration ?? ref.durationSeconds);
    }

    return chapters.map((chapter) {
      return <String, dynamic>{
        'title': chapter.title,
        'type': 'audio',
        'hash': mediaHash,
        'sourceTrackId': chapter.id,
        'mediaStreamUrl': selectedMedia,
        'startOffset': chapter.startSeconds,
        if (chapter.endSeconds != null) 'endOffset': chapter.endSeconds!,
        if (chapter.durationSeconds != null)
          'duration': chapter.durationSeconds!,
        'headers': headers,
      };
    }).toList(growable: false);
  }

  Future<List<({String url, int? slot})>> _resolveMediaCandidates(
    String html,
    Uri pageUri, {
    required String? canonical,
  }) async {
    final candidates = <String>[
      ...Asmr18PageParser.playableCandidates(html, pageUri: pageUri),
    ];

    // Legacy CDN patterns are retained only as a verified fallback. Actual
    // URLs exposed by the current player/packed script always win.
    if (canonical != null && canonical.toUpperCase().startsWith('RJ')) {
      final id = canonical.toUpperCase();
      candidates.addAll(<String>[
        'https://cdn3.cloudintech.net/file/$id/$id.m3u8',
        'https://cdn3.cloudintech.net/file/$id/1.m3u8',
      ]);
    }

    final key = SourceHtmlParser.canonicalMatchKey(canonical ?? pageUri.path);
    final unique = candidates.toSet();
    final direct = unique.where((url) => !_looksHls(url)).toList();
    final hls = unique.where(_looksHls).toList();

    // Saved media-N progress uses the original direct-file order, before filtering.
    final reachableDirect = <({String url, int? slot})>[];
    for (final (index, candidate) in direct.indexed) {
      if (await _probe(candidate, pageUri, key)) {
        reachableDirect.add((url: candidate, slot: direct.length > 1 ? index + 1 : null));
      }
    }
    if (reachableDirect.isNotEmpty) return reachableDirect;

    // HLS entries are commonly alternate mirrors of the same continuous
    // player. Use the first reachable HLS to avoid duplicate logical tracks.
    for (final candidate in hls) {
      if (await _probe(candidate, pageUri, key)) return [(url: candidate, slot: null)];
    }
    return const [];
  }

  Future<bool> _probe(String url, Uri referer, String? key) async {
    final uri = Uri.tryParse(url);
    if (playerSourceFor(uri) != kind || SourceHtmlParser.conflictsWithWork(key, uri?.path)) {
      return false;
    }
    final headers = <String, String>{
      'Referer': referer.toString(),
      'Origin': baseUrl,
      'User-Agent': _userAgent,
    };
    try {
      if (_looksHls(url)) {
        final response = await _client.get<String>(
          url,
          options: Options(
            responseType: ResponseType.plain,
            headers: headers,
            followRedirects: false,
            sendTimeout: const Duration(seconds: 8),
            receiveTimeout: const Duration(seconds: 8),
            validateStatus: (status) =>
                status != null && status >= 200 && status < 400,
          ),
        );
        return response.statusCode! < 300 && (response.data ?? '').contains('#EXTM3U');
      }

      final response = await _client.head<void>(
        url,
        options: Options(
          headers: headers,
          followRedirects: false,
          sendTimeout: const Duration(seconds: 8),
          receiveTimeout: const Duration(seconds: 8),
          validateStatus: (status) =>
              status != null && status >= 200 && status < 400,
        ),
      );
      return response.statusCode! < 300;
    } catch (_) {
      return _looksDirectAudio(url);
    }
  }

  bool _looksHls(String url) =>
      Uri.tryParse(url)?.path.toLowerCase().endsWith('.m3u8') == true;

  bool _looksDirectAudio(String url) {
    final path = Uri.tryParse(url)?.path.toLowerCase() ?? '';
    return const [
      '.mp3',
      '.m4a',
      '.aac',
      '.ogg',
      '.opus',
      '.wav',
      '.flac',
      '.m4b',
    ].any(path.endsWith);
  }

  Future<String> _getHtml(String url) async {
    final response = await _client.get<String>(
      url,
      options: Options(
        responseType: ResponseType.plain,
        followRedirects: false,
        headers: <String, String>{'Referer': '$baseUrl/', 'User-Agent': _userAgent},
        validateStatus: (status) => status != null && status >= 200 && status < 300,
      ),
    );
    return response.data ?? '';
  }
}

String _categoryCatalogUrl(
  String category,
  String keyword,
  int page,
) {
  final encoded = Uri.encodeQueryComponent(keyword);
  final prefix = '${Asmr18SourceAdapter.baseUrl}/$category/';
  if (keyword.isEmpty) {
    return page <= 1 ? prefix : '${prefix}page/$page/';
  }
  return page <= 1
      ? '${prefix}?s=$encoded'
      : '${prefix}page/$page/?s=$encoded';
}

String _catalogUrl(String keyword, int page) {
  final encoded = Uri.encodeQueryComponent(keyword);
  const prefix = '${Asmr18SourceAdapter.baseUrl}/boys/';
  if (keyword.isEmpty) {
    return page <= 1 ? prefix : '${prefix}page/$page/';
  }
  return page <= 1
      ? '$prefix?s=$encoded'
      : '${prefix}page/$page/?s=$encoded';
}

bool _isDetailUrl(Uri uri) {
  final host = uri.host.toLowerCase().replaceFirst('www.', '');
  if (host != 'asmr18.fans') return false;
  return RegExp(
    r'^/(?:boys|girls|allages|all-ages)/(?:rj|bj)\d+/?',
    caseSensitive: false,
  ).hasMatch(uri.path);
}
