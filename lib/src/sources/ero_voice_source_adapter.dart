import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;

import '../models/work.dart';
import '../services/audio_file_url_resolver.dart';
import '../services/ero_voice_file.dart';
import 'labeled_audio_metadata.dart';
import 'source_adapter.dart';
import 'source_html_parser.dart';
import 'unified_source_models.dart';

class _Post {
  _Post(String raw, this.base, {this.cached = false}) : document = html.parse(raw) {
    LabeledAudioMetadata.removeNonContent(document.documentElement!);
    body =
        document.querySelector('.post-body, .entry-content') ??
        document.querySelector('article') ??
        document.body!;
  }

  final Uri base;
  final bool cached;
  final dom.Document document;
  late final dom.Element body;

  String? get title {
    final value =
        (document.querySelector('.post-title')?.text ??
                document.querySelector('meta[property="og:title"]')?.attributes['content'] ??
                document.querySelector('h1')?.text ??
                document.querySelector('title')?.text)
            ?.trim();
    return value != null && value.isNotEmpty && LabeledAudioMetadata.cleanText(value)
        ? value
        : null;
  }

  String? get cover {
    final raw =
        document.querySelector('meta[property="og:image"]')?.attributes['content'] ??
        body.querySelector('img[src]')?.attributes['src'];
    final uri = raw == null ? null : base.tryResolve(raw);
    return uri != null && AudioFileUrlResolver.httpUri(uri.toString()) != null
        ? uri.toString()
        : null;
  }

  String _normalize(String text) {
    final line = text.trim().replaceFirst(
      RegExp(r'^Release(?: Date)?\s*[:：]\s*', caseSensitive: false),
      'Release Date: ',
    );
    if (!line.startsWith('Release Date: ')) return line;
    final date = RegExp(r'^Release Date: ([a-zA-Z]{3})/(\d\d?)/(\d{4})$').firstMatch(line);
    if (date == null) return line;
    const months = [
      'jan',
      'feb',
      'mar',
      'apr',
      'may',
      'jun',
      'jul',
      'aug',
      'sep',
      'oct',
      'nov',
      'dec',
    ];
    final month = months.indexOf(date[1]!.toLowerCase()) + 1;
    if (month == 0) return line;
    return 'Release Date: ${date[3]}-${month.toString().padLeft(2, '0')}-${date[2]!.padLeft(2, '0')}';
  }

  late final metadata = _metadata();
  LabeledAudioMetadata _metadata() {
    final content = body.clone(true);
    for (final link in content.querySelectorAll('audio, a[download], a[href]')) {
      final path = Uri.tryParse(link.attributes['href'] ?? '')?.path ?? '';
      final ext = EroVoiceFile.extension(path);
      if (link.localName == 'audio' ||
          _shortener(Uri.tryParse(link.attributes['href'] ?? '')?.host) ||
          link.attributes.containsKey('download') ||
          EroVoiceFile.audio.contains(ext) ||
          EroVoiceFile.archives.contains(ext)) {
        link.remove();
      }
    }
    for (final node in content.querySelectorAll('br, p, div, li, tr, h1, h2')) {
      node.nodes.add(dom.Text('\n'));
    }
    final rows = content.text.split(RegExp(r'\n|[|｜]')).map(_normalize);
    final description =
        content.querySelector('.description, [itemprop="description"]')?.text ??
        document.querySelector('meta[name="description"]')?.attributes['content'];
    return LabeledAudioMetadata.detail(
      source: UnifiedSourceKind.eroVoice.id,
      title: title ?? '',
      rows: rows,
      summary: description?.split(RegExp(r'\n|[|｜]')).map(_normalize).join('\n'),
    );
  }

  static bool _shortener(String? host) => host == 'ouo.io' || host == 'ouo.press';

  List<Map<String, dynamic>> files({bool includePages = false}) {
    final files = <String, Map<String, dynamic>>{};
    final pages = <Map<String, dynamic>>[];
    for (final link in body.querySelectorAll('a[href], audio[src], audio source[src]')) {
      final raw = (link.attributes['href'] ?? link.attributes['src'])!.trim();
      if (raw.isEmpty || raw.startsWith('#') || raw.contains(r'\')) continue;
      final uri = base.tryResolve(raw)?.removeFragment();
      // A short URL is never media, even with an audio-looking suffix. Keep
      // the original href and every label; two mirrors can share one href.
      if (_shortener(uri?.host)) {
        if (includePages && link.localName == 'a' &&
            EroVoiceSourceAdapter.downloadPage(raw)) {
          final label = link.text.trim().replaceAll(RegExp(r'\s+'), ' ');
          pages.add({
            'type': 'downloadPage',
            'title': label.isEmpty || label.contains('://') ? uri!.host : label,
            'pageUrl': raw,
          });
        }
        continue;
      }
      if (uri == null || AudioFileUrlResolver.httpUri(uri.toString()) == null || uri.path.isEmpty) {
        continue;
      }
      String name;
      try {
        name = uri.pathSegments.last;
      } on FormatException {
        continue;
      }
      if (!name.contains('.') ||
          name.contains(RegExp(r'[/\\\x00-\x1f]')) ||
          !LabeledAudioMetadata.cleanText(name)) {
        continue;
      }
      final format = EroVoiceFile.extension(name);
      final audio = EroVoiceFile.audio.contains(format);
      if (!audio && !EroVoiceFile.archives.contains(format)) continue;
      final key = EroVoiceFile.key(uri);
      final size = int.tryParse(link.attributes['data-size'] ?? '');
      final label = RegExp(
        r'\b\d+(?:[.,]\d+)?\s*(?:[KMG]i?B|bytes?)\b',
        caseSensitive: false,
      ).firstMatch(link.text)?.group(0);
      files.putIfAbsent(
        key,
        () => {
          'title': name,
          'type': audio ? 'audio' : 'archive',
          'hash': 'ero_voice:$key',
          'mediaDownloadUrl': uri.toString(),
          if (size != null && size > 0) 'size': size,
          if (label != null) 'sizeLabel': label,
        },
      );
    }
    return [...files.values, ...pages];
  }
}

extension on Uri {
  Uri? tryResolve(String text) {
    final uri = Uri.tryParse(text);
    return uri == null ? null : resolveUri(uri);
  }
}

class EroVoiceSourceAdapter implements UnifiedSourceAdapter {
  static bool downloadPage(String raw) {
    final uri = AudioFileUrlResolver.httpUri(raw);
    return uri != null &&
        RegExp(r'^https://ouo\.(io|press)/[^\s/]').hasMatch(raw) &&
        !RegExp(r'[\x00-\x20\x7f]').hasMatch(raw) &&
        uri.path.length > 1 && _Post._shortener(uri.host);
  }

  static const List<String> _baseCandidates = [
    'https://e.erovoice.us',
    'http://e.erovoice.us',
  ];

  final Dio _dio;
  // A feed result belongs to that specific search, not every visit to its URL.
  final _entries = Expando<({String content, DateTime? freshUntil})>();
  String? _healthyBase;

  EroVoiceSourceAdapter({Dio? dio}) : _dio = dio ?? Dio() {
    _dio.options
      ..followRedirects = false
      ..headers = {}
      ..connectTimeout = const Duration(seconds: 10)
      ..receiveTimeout = const Duration(seconds: 18)
      ..headers['User-Agent'] = 'Hiraukan/3.8 UnifiedSources'
      ..headers['Accept'] = 'application/json,text/html,application/xhtml+xml';
  }

  @override
  UnifiedSourceKind get kind => UnifiedSourceKind.eroVoice;

  @override
  Future<SourceSearchPage> search({
    required String keyword,
    required int page,
    required int pageSize,
  }) async {
    final startIndex = ((page - 1) * pageSize) + 1;
    final trimmedKeyword = keyword.trim();
    final encoded = Uri.encodeQueryComponent(trimmedKeyword);
    Object? decoded;
    String? usedBase;

    for (final base in _orderedBases) {
      try {
        final query = StringBuffer(
          '$base/feeds/posts/default?alt=json&start-index=$startIndex&max-results=$pageSize',
        );
        if (trimmedKeyword.isNotEmpty) query.write('&q=$encoded');
        final response = await _dio.get<String>(
          query.toString(),
          options: Options(
            responseType: ResponseType.plain,
            validateStatus: (status) =>
                status != null && status >= 200 && status < 400,
          ),
        );
        decoded = jsonDecode(response.data ?? '{}');
        usedBase = base;
        _healthyBase = base;
        break;
      } catch (_) {
        continue;
      }
    }

    if (decoded is! Map) {
      throw StateError('EroVoice feed is currently unavailable');
    }

    final feed = decoded['feed'];
    if (feed is! Map) {
      throw const FormatException('Missing EroVoice feed');
    }

    final entries = (feed['entry'] as List?) ?? const [];
    final totalRaw = feed[r'openSearch$totalResults'];
    final totalText = totalRaw is Map ? totalRaw[r'$t']?.toString() : null;
    final totalCount = int.tryParse(totalText ?? '') ?? entries.length;
    final items = <SourceWorkCandidate>[];

    for (final raw in entries) {
      if (raw is! Map) continue;
      final titleMap = raw['title'];
      final title = titleMap is Map
          ? SourceHtmlParser.stripTags(titleMap[r'$t']?.toString() ?? '')
          : '';
      final contentMap = raw['content'] ?? raw['summary'];
      final content = contentMap is Map ? contentMap[r'$t']?.toString() ?? '' : '';
      final links = (raw['link'] as List?) ?? const [];
      String? detailUrl;
      for (final link in links) {
        if (link is Map && link['rel'] == 'alternate') {
          detailUrl = link['href']?.toString();
          if (detailUrl != null) break;
        }
      }
      detailUrl ??= raw['id'] is Map ? (raw['id'] as Map)[r'$t']?.toString() : null;
      if (detailUrl == null || publicPage(detailUrl) == null) continue;
      final post = _Post(content, Uri.parse(detailUrl));
      final canonical = SourceHtmlParser.extractCanonicalId('$title ${post.body.text}');

      final localId = canonical ?? detailUrl;
      final mediaThumbnail = raw[r'media$thumbnail'];
      final thumbnail = mediaThumbnail is Map
          ? mediaThumbnail['url']?.toString()
          : null;
      final cover = SourceHtmlParser.resolveUrl(
            thumbnail,
            base: Uri.tryParse(usedBase ?? _baseCandidates.first),
          ) ??
          post.cover;
      final metadata = post.metadata;
      final circle = metadata.circle;
      final effectiveTitle = title.isEmpty ? canonical ?? 'EroVoice' : title;
      final ref = UnifiedSourceRef(
        source: kind,
        localId: localId,
        canonicalId: canonical,
        detailUrl: detailUrl,
        coverUrl: cover,
        title: effectiveTitle,
        circle: circle,
      );
      if (content.isNotEmpty) {
        _entries[ref] = (
          content: content,
          freshUntil: DateTime.now().add(const Duration(minutes: 5)),
        );
      }
      final work = Work(
        id: SourceHtmlParser.stableNegativeId('erovoice:$localId'),
        title: effectiveTitle,
        name: circle,
        age: metadata.age,
        release: metadata.release,
        vas: metadata.vas,
        tags: metadata.tags,
        images: cover == null ? null : [cover],
        sourceUrl: detailUrl,
        sourceId: canonical,
      );
      items.add(SourceWorkCandidate(work: work, ref: ref));
    }

    return SourceSearchPage(
      items: items,
      totalCount: totalCount,
      hasMore: startIndex - 1 + entries.length < totalCount,
    );
  }

  @override
  Future<Work> loadDetail(UnifiedSourceRef ref) async {
    final post = await _post(ref);
    final title = post.title ?? ref.title ?? ref.canonicalId ?? kind.label;
    final canonical =
        ref.canonicalId ?? SourceHtmlParser.extractCanonicalId('$title ${post.body.text}');
    final cover = post.cover ?? ref.coverUrl;
    final metadata = post.metadata;

    return Work(
      id: SourceHtmlParser.stableNegativeId(
        'erovoice:${canonical ?? ref.localId}',
      ),
      title: title,
      name: metadata.circle ?? ref.circle,
      age: metadata.age,
      release: metadata.release,
      vas: metadata.vas,
      tags: metadata.tags,
      images: cover == null ? null : [cover],
      sourceUrl: ref.detailUrl,
      sourceId: canonical,
      description: metadata.description,
      children: post.files().map(AudioFile.fromJson).toList(growable: false),
    );
  }

  @override
  Future<List<dynamic>> loadTracks(UnifiedSourceRef ref) async {
    // Reserve the search result before awaiting the permalink. A concurrent
    // refresh must not inherit the same links if the detail request fails.
    final entry = _entries[ref];
    if (entry?.freshUntil != null) _entries[ref] = (content: entry!.content, freshUntil: null);
    _Post? post;
    try {
      post = await _post(ref, files: true);
    } on StateError {
      // A restored work can have a blocked permalink and no in-memory entry.
    }
    final fresh = entry?.freshUntil?.isAfter(DateTime.now()) == true;
    if (post != null && (!post.cached || fresh)) {
      final files = post.files(includePages: true);
      if (files.isNotEmpty || post.cached) return files;
    }

    // Blogger may return an interstitial instead of the post. Only use
    // mirrors from this search or a fresh feed match, never old metadata.
    final page = publicPage(ref.detailUrl)!;
    final id = ref.canonicalId ?? ref.localId;
    final content = fresh ? entry!.content : await _refreshEntry(id, page);
    if (content == null) return const [];
    final fallback = _Post(content, page);
    SourceHtmlParser.requireMatchingWork(id, fallback.title);
    final files = fallback.files(includePages: true);
    if (post?.cached == true) return files;
    return files.where((file) => file['type'] == 'downloadPage').toList();
  }

  Future<String?> _refreshEntry(String id, Uri page) async {
    final code = SourceHtmlParser.rjQuery(id);
    if (code == null) return null;
    final SourceSearchPage result;
    try {
      result = await search(keyword: code, page: 1, pageSize: 40);
    } on StateError {
      return null;
    }
    for (final item in result.items) {
      final other = publicPage(item.ref.detailUrl);
      if (other?.host == page.host && other?.path == page.path &&
          SourceHtmlParser.rjQuery(item.ref.canonicalId ?? '') == code) {
        return _entries[item.ref]?.content;
      }
    }
    return null;
  }

  // Pair only the detail and files from the same search result. Equal refs
  // from two searches may have different feed content.
  final _loading = Map<UnifiedSourceRef, ({bool files, Future<_Post> result})>.identity();

  Future<_Post> _post(UnifiedSourceRef ref, {bool files = false}) async {
    final previous = _loading.remove(ref);
    if (previous != null && previous.files != files) return previous.result;
    final result = _readPost(ref);
    _loading[ref] = (files: files, result: result);
    try {
      return await result;
    } finally {
      if (_loading[ref]?.result == result) _loading.remove(ref);
    }
  }

  Future<_Post> _readPost(UnifiedSourceRef ref) async {
    final page = publicPage(ref.detailUrl);
    if (page == null) throw const FormatException('Invalid EroVoice URL');
    final post = await _loadPageOrCachedContent(ref, page);
    final expected = SourceHtmlParser.canonicalMatchKey(ref.canonicalId ?? ref.localId);
    final actual = SourceHtmlParser.canonicalMatchKey(post.title);
    if (expected != null && actual != null && expected != actual) {
      throw const FormatException('EroVoice returned another work');
    }
    return post;
  }

  @override
  Future<UnifiedSourceHealth> checkHealth() async {
    for (final base in _orderedBases) {
      try {
        final response = await _dio.get<String>(
          '$base/feeds/posts/default?alt=json&max-results=1',
          options: Options(
            responseType: ResponseType.plain,
            validateStatus: (status) => status != null && status < 500,
          ),
        );
        final status = response.statusCode ?? 0;
        if (status >= 200 && status < 400) {
          final decoded = jsonDecode(response.data ?? '{}');
          if (decoded is Map && decoded['feed'] is Map) {
            _healthyBase = base;
            return UnifiedSourceHealth.healthy;
          }
          return UnifiedSourceHealth.degraded;
        }
        if (status > 0) return UnifiedSourceHealth.degraded;
      } catch (_) {
        continue;
      }
    }
    return UnifiedSourceHealth.broken;
  }

  Iterable<String> get _orderedBases sync* {
    final healthy = _healthyBase;
    if (healthy != null) yield healthy;
    for (final base in _baseCandidates) {
      if (base != healthy) yield base;
    }
  }

  Future<_Post> _loadPageOrCachedContent(UnifiedSourceRef ref, Uri page) async {
    try {
      return _Post(await _getHtml(ref.detailUrl), page);
    } catch (_) {
      final cached = _entries[ref]?.content;
      if (cached != null && cached.isNotEmpty) return _Post(cached, page, cached: true);
      rethrow;
    }
  }

  static Uri? publicPage(String url) {
    final uri = AudioFileUrlResolver.httpUri(url);
    if (uri == null ||
        uri.hasPort ||
        !(uri.host == 'erovoice.us' || uri.host.endsWith('.erovoice.us'))) {
      return null;
    }
    return Uri.parse(url.split(RegExp('[?#]')).first);
  }

  Future<String> _getHtml(String url) async {
    final candidates = <String>[url.split(RegExp('[?#]')).first];
    final uri = Uri.tryParse(url);
    if (uri != null && uri.host == 'e.erovoice.us') {
      final alternateScheme = uri.scheme == 'http' ? 'https' : 'http';
      candidates.add('$alternateScheme://${uri.host}${uri.path}');
    }

    Object? lastError;
    for (final candidate in candidates) {
      try {
        final response = await _dio.get<String>(
          candidate,
          options: Options(
            responseType: ResponseType.plain,
            followRedirects: false,
            validateStatus: (status) => status != null && status >= 200 && status < 300,
          ),
        );
        if (Uri.tryParse(candidate)?.host == 'e.erovoice.us') {
          _healthyBase = '${Uri.parse(candidate).scheme}://e.erovoice.us';
        }
        return response.data ?? '';
      } catch (error) {
        lastError = error;
      }
    }
    throw StateError('EroVoice page unavailable: $lastError');
  }
}
