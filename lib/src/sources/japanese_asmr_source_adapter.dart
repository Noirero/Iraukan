import 'dart:async';

import 'package:dio/dio.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as parser;

import '../models/work.dart';
import '../utils/source_request_headers.dart';
import 'catalog_filter.dart';
import 'catalog_pager.dart';
import 'html_audio_site_source_adapter.dart';
import 'japanese_asmr_verified_catalog.dart';
import 'labeled_audio_metadata.dart';
import 'source_html_parser.dart';
import 'unified_source_models.dart';
import 'virtual_chapters.dart';

class JapaneseAsmrChapter {
  final String id;
  final String title;
  final int startSeconds;
  final int? endSeconds;

  const JapaneseAsmrChapter({
    required this.id,
    required this.title,
    required this.startSeconds,
    this.endSeconds,
  });

  int? get durationSeconds {
    final end = endSeconds;
    if (end == null || end < startSeconds) return null;
    return end - startSeconds;
  }
}

class JapaneseAsmrPageParser {
  JapaneseAsmrPageParser._(this._raw) : _page = parser.parse(_raw) {
    LabeledAudioMetadata.removeNonContent(_page.documentElement!);
  }

  final String _raw;
  final dom.Document _page;
  late final _body = _page.querySelector('article') ?? _page.body!;
  static final _clock = RegExp(r'^\d{1,2}:\d{2}:\d{2}$');

  // Track names may themselves contain labels such as "Duration:" or "CV:".
  // They must not set the work duration or turn into performers or tags.
  late final _credits = _creditContent();

  dom.Element _creditContent() {
    final content = _body.clone(true);
    for (final node in content.querySelectorAll('.plyr-chapter-playlist, tr')) {
      if (node.localName != 'tr' || _clock.hasMatch(node.querySelector('td')?.text.trim() ?? '')) {
        node.remove();
      }
    }
    return content;
  }

  late final _lines = _plainLines(
    _credits.innerHtml
        .replaceAll(RegExp(r'(?=<(?:p|div|li|tr|h[1-6])\b)'), '\n')
        .replaceAll(RegExp(r'\s+<a\b'), ' <a')
        .replaceAll(RegExp(r'</a>\s*<a\b'), '</a>、<a'),
  ).where(LabeledAudioMetadata.cleanText);
  late final _code = _lines
      .map(RegExp(r'^\[(\d{6})\]\[([^\]]+)\]').firstMatch)
      .whereType<RegExpMatch>()
      .firstOrNull;

  LabeledAudioMetadata _metadata(String title) => LabeledAudioMetadata.detail(
    source: 'japaneseasmr',
    title: title,
    rows: _lines,
    summary: _page.querySelector('meta[name="description"]')?.attributes['content'],
  );

  String? get _canonical =>
      SourceHtmlParser.extractCanonicalId(_lines.join('\n')) ??
      SourceHtmlParser.extractCanonicalId(_page.querySelector('title')?.text);

  static String? canonicalId(String html) => JapaneseAsmrPageParser._(html)._canonical;

  static String title(String html, {String? fallback, String? canonical}) =>
      JapaneseAsmrPageParser._(html)._title(fallback, canonical);

  String _title(String? fallback, String? canonical) {
    var value =
        _page.querySelector('meta[property="og:title"]')?.attributes['content'] ??
        _body.querySelector('h1')?.text ??
        _page.querySelector('title')?.text ??
        fallback ??
        '';
    value = value
        .replaceFirst(RegExp(r'^\s*\[\d{6}\]\[[^\]]+\]\s*'), '')
        .replaceFirst(RegExp(r'\s*[\-–—|]\s*Japanese\s+ASMR\s*$', caseSensitive: false), '')
        .trim();
    if (canonical != null && canonical.isNotEmpty) {
      final key = SourceHtmlParser.canonicalMatchKey(canonical);
      value = value
          .replaceAllMapped(RegExp(r'\[?\b(?:RJ|BJ|VJ)\d+\b\]?', caseSensitive: false), (match) {
            final id = match[0]!;
            return key != null && SourceHtmlParser.canonicalMatchKey(id) == key ? ' ' : id;
          })
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
    }
    return value.isEmpty || !LabeledAudioMetadata.cleanText(value) ? (canonical ?? '') : value;
  }

  static String? circle(String html) => JapaneseAsmrPageParser._(html)._code?[2]?.trim();

  static String? releaseDate(String html) => JapaneseAsmrPageParser._(html)._release;

  String? get _release => JapaneseAsmrLastKnownGood._releaseFromCode(_code?[1] ?? '');

  static List<String> voiceActors(String html) =>
      JapaneseAsmrPageParser._(html)._metadata('').vas?.map((va) => va.name).toList() ?? const [];

  static const _aliases = {
    'Ear Licking': ('耳舐め', 'Menjilat telinga'),
    'Whispering': ('ささやき', 'Bisikan'),
    'Healing': ('癒し', 'Relaksasi'),
  };

  static String tagLabel(String name, String language) {
    final pair = _aliases[name];
    if (pair == null) return name;
    return switch (language) {
      'ja' => pair.$1,
      'id' => pair.$2,
      _ => name,
    };
  }

  static List<String> tags(String html) {
    final page = JapaneseAsmrPageParser._(html);
    return page._tags(page._metadata(''));
  }

  List<String> _tags(LabeledAudioMetadata metadata) {
    final actors = metadata.vas?.map((va) => va.name.toLowerCase()).toSet() ?? const {};
    final result = <String, String>{};
    for (final value in [
      for (final link in _credits.querySelectorAll('a[href*="/tag/"]')) link.text.trim(),
      ...?metadata.tags?.map((tag) => tag.name),
    ]) {
      if (value.isEmpty ||
          !LabeledAudioMetadata.cleanText(value) ||
          actors.contains(value.toLowerCase())) {
        continue;
      }
      final name =
          _aliases.entries
              .where(
                (pair) => pair.key.toLowerCase() == value.toLowerCase() || pair.value.$1 == value,
              )
              .firstOrNull
              ?.key ??
          value;
      result.putIfAbsent(name.toLowerCase(), () => name);
    }
    return result.values.toList(growable: false);
  }

  static int? totalDurationSeconds(String html) => JapaneseAsmrPageParser._(html)._total;

  int? get _total {
    final text = _lines.join('\n');

    final japanese = RegExp(
      r'^(?:総再生時間|収録時間|再生時間)[ \t:：]*'
      r'(?:(\d{1,3}) *時間)? *(?:(\d{1,4}) *分)? *(?:(\d{1,4}) *秒)?$',
      multiLine: true,
    ).firstMatch(text);
    if (japanese != null) {
      final hours = int.tryParse(japanese.group(1) ?? '') ?? 0;
      final minutes = int.tryParse(japanese.group(2) ?? '') ?? 0;
      final seconds = int.tryParse(japanese.group(3) ?? '') ?? 0;
      final total = hours * 3600 + minutes * 60 + seconds;
      if (total > 0) return total;
    }

    final label = RegExp(
      r'^(?:total\s*(?:duration|time)|総再生時間|収録時間)[ \t:：]*'
      r'((?:\d{1,2}:)?\d{1,2}:\d{2})$',
      caseSensitive: false,
      multiLine: true,
    ).firstMatch(text);
    return label == null ? null : _timestampSeconds(label.group(1)!);
  }

  static List<JapaneseAsmrChapter> chapters(String html, {int? totalDurationSeconds}) =>
      JapaneseAsmrPageParser._(html)._chapters(totalDurationSeconds);

  List<JapaneseAsmrChapter> _chapters(int? total) {
    final titles = <int, String>{};
    var ambiguous = false;
    void add(String time, String label) {
      final start = _timestampSeconds(time);
      final title = label.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (start == null && title.isNotEmpty) ambiguous = true;
      if (start == null ||
          (total != null && start >= total) ||
          title.isEmpty ||
          _clock.hasMatch(title) ||
          !LabeledAudioMetadata.cleanText(title)) {
        return;
      }
      if (titles.putIfAbsent(start, () => title) != title) ambiguous = true;
    }

    for (final row in _body.querySelectorAll('tr')) {
      final cells = row.querySelectorAll('td');
      if (cells.length >= 2 && _clock.hasMatch(cells.first.text.trim())) {
        add(cells.first.text.trim(), cells[1].text);
      }
    }
    for (final list in _body.querySelectorAll('.plyr-chapter-playlist')) {
      for (final link in list.querySelectorAll('a')) {
        final next = link.nextElementSibling;
        if (_clock.hasMatch(link.text.trim()) && next?.localName == 'a') {
          add(link.text.trim(), next!.text);
        }
      }
      for (final line in _plainLines(list.innerHtml)) {
        final match = RegExp(r'^(\d{1,2}:\d{2}:\d{2})[\s|｜:：–—-]+(.+)$').firstMatch(line);
        if (match != null && !RegExp(r'\d+:\d{2}:\d{2}').hasMatch(match[2]!)) {
          add(match[1]!, match[2]!);
        }
      }
    }
    if (ambiguous) return const [];
    if (titles.length < 2) {
      final rows = VirtualChapters.read(_raw, total);
      final starts = rows.keys.toList();
      return [
        for (final (i, start) in starts.indexed)
          JapaneseAsmrChapter(
            id: 'offset-$start',
            title: rows[start]!,
            startSeconds: start,
            endSeconds: i + 1 < starts.length ? starts[i + 1] : total,
          ),
      ];
    }
    if (!titles.containsKey(0)) return const [];

    // Progress used the rank of every raw clock, even those in scripts.
    // Preserve those IDs, but never use rejected clocks as boundaries.
    final legacyClock = RegExp(r'\b(\d{1,2}:\d{2}:\d{2})\b');
    final slots =
        _plainLines(_raw)
            .map((line) => legacyClock.firstMatch(line)?[1])
            .whereType<String>()
            .map(_timestampSeconds)
            .whereType<int>()
            .toSet()
            .toList()
          ..sort();
    final ids = {for (final (i, start) in slots.indexed) start: i + 1};
    final starts = titles.keys.toList()..sort();
    final result = <JapaneseAsmrChapter>[];
    for (final (index, start) in starts.indexed) {
      final id = ids.putIfAbsent(start, () => ids.length + 1);
      result.add(
        JapaneseAsmrChapter(
          id: 'chapter-$id',
          title: titles[start]!,
          startSeconds: start,
          endSeconds: index + 1 < starts.length ? starts[index + 1] : total,
        ),
      );
    }
    return result;
  }

  static List<String> embeddedPlayerUrls(String html, Uri pageUri) {
    final result = <String>{};
    final iframes = RegExp(
      r'''<iframe\b[^>]*(?:src|data-src)=["']([^"']+)["'][^>]*>''',
      caseSensitive: false,
      dotAll: true,
    );
    for (final match in iframes.allMatches(html)) {
      final resolved = SourceHtmlParser.resolveUrl(match.group(1), base: pageUri);
      if (resolved == null) continue;
      final uri = Uri.tryParse(resolved);
      if (uri == null || !uri.hasScheme) continue;
      if (uri.scheme != 'http' && uri.scheme != 'https') continue;

      final contextStart = match.start > 1200 ? match.start - 1200 : 0;
      final context = SourceHtmlParser.stripTags(
        html.substring(contextStart, match.end),
      ).toLowerCase();
      final attributes = (match.group(0) ?? '').toLowerCase();
      final hint = '$context $attributes ${resolved.toLowerCase()}';
      final looksLikePlayer = hint.contains('player 1') ||
          hint.contains('player 2') ||
          hint.contains('audio player') ||
          hint.contains('audio-player') ||
          hint.contains('audioplayer');
      final looksLikeAd =
          context.contains('video ads') || hint.contains('doubleclick');
      if (!looksLikePlayer || looksLikeAd) continue;
      result.add(resolved);
    }
    return result.toList(growable: false);
  }

  static List<String> _plainLines(String html) {
    final separated = html
        .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
        .replaceAll(
          RegExp(
            r'</(?:p|div|li|tr|td|th|h[1-6]|table|section|article)>',
            caseSensitive: false,
          ),
          '\n',
        );
    return separated
        .split('\n')
        .map((line) {
          try {
            return SourceHtmlParser.stripTags(line);
          } on RangeError {
            // The legacy ID scan still sees raw scripts, including invalid
            // character references. Never lose the playlist to a broken row.
            return '';
          }
        })
        .where((line) => line.isNotEmpty)
        .toList(growable: false);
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

// A title can mention another work. The final bracket in the card's credit
// line identifies this post on both the HTML and reader surfaces.
String? _catalogCode(String? credits, String? title, String? cover) {
  final code = RegExp(
    r'\[((?:RJ|BJ|VJ)\d{5,10})\]\s*$',
    caseSensitive: false,
  ).firstMatch(credits ?? '')?[1];
  return code?.toUpperCase() ??
      SourceHtmlParser.extractCanonicalId(cover?.replaceAll('_', ' ')) ??
      SourceHtmlParser.extractCanonicalId(credits) ??
      SourceHtmlParser.extractCanonicalId(title);
}

class JapaneseAsmrGatewayParser {
  const JapaneseAsmrGatewayParser._();

  static const String gatewayBaseUrl = 'https://r.jina.ai/';

  static String gatewayUrl(String sourceUrl) => gatewayBaseUrl + sourceUrl;

  static List<String> gatewayUrls(String sourceUrl) {
    final uri = Uri.tryParse(sourceUrl);
    if (uri == null) return <String>[gatewayUrl(sourceUrl)];

    final httpsSource = uri.replace(scheme: 'https').toString();
    final httpSource = uri.replace(scheme: 'http').toString();
    return <String>{
      gatewayUrl(httpsSource),
      gatewayUrl(httpSource),
    }.toList(growable: false);
  }

  static String? coverUrl(String markdown) {
    return RegExp(
      r'''!\[[^\]]*\]\((https?://(?:pic|img|pic1)\.weeabo0\.xyz/[^)\s]+)\)''',
      caseSensitive: false,
    ).firstMatch(markdown)?.group(1);
  }

  static String normalizeDetail(String raw) {
    // Do not promote script or navigation text to visible credit/player rows
    // before the normal detail parser has a chance to remove it.
    final body = dom.Element.tag('div')..innerHtml = raw;
    LabeledAudioMetadata.removeNonContent(body);
    final markdown = body.text;
    final out = StringBuffer();

    final title = RegExp(
      r'^Title:\s*(.+)$',
      caseSensitive: false,
      multiLine: true,
    ).firstMatch(markdown)?.group(1)?.trim();
    if (title != null && title.isNotEmpty) {
      out.writeln('<title>${_escapeHtml(title)}</title>');
    }

    final metadata = RegExp(
      r'^\*\*(\[\d{6}\]\[[^\]]+\].*?)\*\*\s*$',
      multiLine: true,
    ).firstMatch(markdown)?.group(1)?.trim();
    if (metadata != null && metadata.isNotEmpty) {
      out.writeln('<p>${_escapeHtml(metadata)}</p>');
    }

    final voice = RegExp(
      r'^CV\s*:\s*(.+)$',
      caseSensitive: false,
      multiLine: true,
    ).firstMatch(markdown)?.group(0)?.trim();
    if (voice != null && voice.isNotEmpty) {
      out.writeln('<p>${_escapeHtml(voice)}</p>');
    }

    final cover = coverUrl(markdown);
    if (cover != null) {
      out.writeln('<img src="$cover">');
    }

    final chapters = RegExp(
      r'''^\[(\d{1,2}:\d{2}:\d{2})\]\([^)]+\)\[([^\]]+)\]\([^)]+\)\s*$''',
      multiLine: true,
    );
    for (final match in chapters.allMatches(markdown)) {
      out.writeln(
        '<p class="plyr-chapter-playlist">${match.group(1)} ${_escapeHtml(match.group(2) ?? '')}</p>',
      );
    }

    out.writeln(raw);
    return out.toString();
  }

  static List<SourceWorkCandidate> catalog(String markdown, {int page = 1, required int pageSize}) {
    // Some gateway pages omit the heading but keep the linked cover. Keep
    // both in the same card, and stop before the unrelated sidebar links.
    markdown = markdown.split('## Posts pagination').first;
    final links = RegExp(
      r'^(?:## +\[(.+)\]|\[!\[.*\]\(.*\)\])\((https?://(?:www\.)?japaneseasmr\.com/(\d+)/?)\)[ \t\r]*$',
      caseSensitive: false,
      multiLine: true,
    ).allMatches(markdown);
    final headings = <RegExpMatch>[];
    for (final link in links) {
      if (headings.isEmpty || headings.last[3] != link[3]) headings.add(link);
    }
    final results = <SourceWorkCandidate>[];
    final seen = <String>{};

    for (var index = 0; index < headings.length; index++) {
      final match = headings[index];
      final detailUrl = match.group(2)!;

      final end = index + 1 < headings.length
          ? headings[index + 1].start
          : markdown.length;
      final context = markdown.substring(match.start, end);
      final credits = RegExp(r'^\*\*(.+)\*\*', multiLine: true).firstMatch(context)?[1];
      // Standalone sidebar thumbnails have neither a heading nor credits.
      if (match[1] == null && credits == null) continue;
      if (!seen.add(detailUrl)) continue;
      final cover = coverUrl(context);
      final canonical = _catalogCode(credits, match[1], cover);
      final numericId = match.group(3)!;
      final localId = canonical ?? numericId;
      final title = (match.group(1) ?? canonical ?? numericId).trim();
      final normalized = normalizeDetail(context);
      final circle = JapaneseAsmrPageParser.circle(normalized);
      final release = JapaneseAsmrPageParser.releaseDate(normalized);
      final voices = JapaneseAsmrPageParser.voiceActors(normalized)
          .map(
            (name) => Va(
              id: 'japaneseasmr-va:${SourceHtmlParser.stableNegativeId(name).abs()}',
              name: name,
            ),
          )
          .toList(growable: false);

      final ref = UnifiedSourceRef(
        source: UnifiedSourceKind.japaneseAsmr,
        localId: localId,
        canonicalId: canonical,
        detailUrl: detailUrl,
        coverUrl: cover,
        title: title,
        circle: circle,
      );
      final work = Work(
        id: SourceHtmlParser.stableNegativeId('japaneseasmr:$localId'),
        title: title.isEmpty ? (canonical ?? numericId) : title,
        name: circle,
        release: release,
        vas: voices.isEmpty ? null : voices,
        images: cover == null ? null : <String>[cover],
        sourceUrl: detailUrl,
        sourceId: canonical,
      );
      results.add(SourceWorkCandidate(work: work, ref: ref));
      if (results.length >= pageSize) break;
    }
    return results;
  }

  static String _escapeHtml(String value) => value
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;');
}

class JapaneseAsmrLastKnownGood {
  const JapaneseAsmrLastKnownGood._();

  static List<JapaneseAsmrVerifiedCatalogEntry> get entries =>
      japaneseAsmrVerifiedCatalog;

  static List<SourceWorkCandidate> candidates() {
    return entries.map((entry) {
      final voices = entry.voice
          .split(RegExp(r'[,、/]'))
          .map((value) => value.trim())
          .where((value) => value.isNotEmpty)
          .map(
            (name) => Va(
              id: 'japaneseasmr-va:${SourceHtmlParser.stableNegativeId(name).abs()}',
              name: name,
            ),
          )
          .toList(growable: false);
      final circle = entry.circle.trim().isEmpty ? null : entry.circle.trim();
      final ref = UnifiedSourceRef(
        source: UnifiedSourceKind.japaneseAsmr,
        localId: entry.rj,
        canonicalId: entry.rj,
        detailUrl: entry.detailUrl,
        coverUrl: entry.coverUrl,
        title: entry.title,
        circle: circle,
      );
      final work = Work(
        id: SourceHtmlParser.stableNegativeId('japaneseasmr:${entry.rj}'),
        title: entry.title,
        name: circle,
        release: _releaseFromCode(entry.releaseCode),
        vas: voices.isEmpty ? null : voices,
        images: <String>[entry.coverUrl],
        sourceUrl: entry.detailUrl,
        sourceId: entry.rj,
      );
      return SourceWorkCandidate(work: work, ref: ref);
    }).toList(growable: false);
  }

  static String? _releaseFromCode(String value) {
    if (value.length != 6) return null;
    final yearPart = int.tryParse(value.substring(0, 2));
    final month = int.tryParse(value.substring(2, 4));
    final day = int.tryParse(value.substring(4, 6));
    if (yearPart == null || month == null || day == null) return null;
    if (month < 1 || month > 12 || day < 1 || day > 31) return null;
    final year = 2000 + yearPart;
    if (DateTime.utc(year, month, day).month != month) return null;
    return '${year.toString().padLeft(4, '0')}-'
        '${month.toString().padLeft(2, '0')}-'
        '${day.toString().padLeft(2, '0')}';
  }
  static String get catalogMarkdown => entries.map((entry) {
        final metadata = <String>[
          if (entry.releaseCode.isNotEmpty) entry.releaseCode,
          if (entry.circle.isNotEmpty) entry.circle,
        ];
        final metadataLine = metadata.isEmpty
            ? '[${entry.rj}]'
            : '[${metadata.join('][')}] ${entry.title} [${entry.rj}]';
        return '''
## [${entry.title}](${entry.detailUrl})

[![Image](${entry.coverUrl})](${entry.detailUrl})

**$metadataLine**

CV: ${entry.voice}
''';
      }).join('\n');

  static String? detailMarkdown(String sourceUrl) {
    final uri = Uri.tryParse(sourceUrl);
    if (uri == null) return null;
    final segments =
        uri.path.split('/').where((segment) => segment.isNotEmpty).toList();
    if (segments.isEmpty) return null;
    final numericId = segments.last;

    JapaneseAsmrVerifiedCatalogEntry? selected;
    for (final entry in entries) {
      if (entry.numericId == numericId) {
        selected = entry;
        break;
      }
    }
    if (selected == null) return null;

    final entry = selected;
    final metadata = <String>[
      if (entry.releaseCode.isNotEmpty) entry.releaseCode,
      if (entry.circle.isNotEmpty) entry.circle,
    ];
    final metadataLine = metadata.isEmpty
        ? '[${entry.rj}]'
        : '[${metadata.join('][')}] ${entry.title} [${entry.rj}]';
    return '''
Title: ${entry.title} – Japanese ASMR

![Image](${entry.coverUrl})

**$metadataLine**

CV: ${entry.voice}

[Audio](${entry.mediaUrl})
''';
  }
}

class JapaneseAsmrSourceAdapter extends HtmlAudioSiteSourceAdapter with PagedCatalog {
  static const String baseUrl = 'https://japaneseasmr.com';
  static const String _userAgent = 'Hiraukan/3.8 UnifiedSources';

  final Dio _client;

  factory JapaneseAsmrSourceAdapter({Dio? dio}) {
    final client = dio ?? Dio();
    return JapaneseAsmrSourceAdapter._(client);
  }

  JapaneseAsmrSourceAdapter._(Dio client)
      : _client = client,
        super(
          kind: UnifiedSourceKind.japaneseAsmr,
          baseUrl: baseUrl,
          cacheNamespace: 'japaneseasmr',
          catalogUrlBuilder: _catalogUrl,
          detailUrlMatcher: _isDetailUrl,
          dio: client,
        );

  @override
  Future<SourceSearchPage> search({
    required String keyword,
    required int page,
    required int pageSize,
  }) async {
    final logicalPage = page < 1 ? 1 : page;
    final trimmedKeyword = keyword.trim();

    if (trimmedKeyword.isEmpty) {
      final size = pageSize < 1 ? 1 : pageSize;
      return browse(page: logicalPage, pageSize: size, feed: 'single');
    }

    try {
      var live = await _liveCatalog(trimmedKeyword, logicalPage);
      final alternate = SourceHtmlParser.canonicalMatchKey(trimmedKeyword);
      if (logicalPage == 1 && live.items.isEmpty && !live.hasMore &&
          alternate != null && alternate != trimmedKeyword &&
          SourceHtmlParser.rjQuery(trimmedKeyword) != null) {
        live = await _liveCatalog(alternate, logicalPage);
      }
      final items = live.items.take(pageSize).toList();
      return SourceSearchPage(
        items: items,
        totalCount: (logicalPage - 1) * pageSize + items.length + (live.hasMore ? pageSize : 0),
        hasMore: live.hasMore,
      );
    } catch (_) {
      final cached = _searchLastKnownGood(keyword: trimmedKeyword, page: logicalPage, pageSize: pageSize);
      if (cached.items.isEmpty) rethrow;
      return cached;
    }
  }

  @override
  Future<SourceSearchPage> browse({
    required int page,
    required int pageSize,
    required String feed,
    CatalogFilter filter = CatalogFilter.all,
  }) {
    return pagerFor(feed).read(
      filter: filter,
      page: page,
      pageSize: pageSize,
      maxRounds: (pageSize / 14).ceil() * 2 + 2,
      load: (sitePage) async {
        try {
          return await _liveCatalog('', sitePage);
        } catch (_) {
          // Never splice the bundled archive into a live traversal.
          if (sitePage != 1 || JapaneseAsmrLastKnownGood.entries.isEmpty) rethrow;
          return _searchLastKnownGood(
            keyword: '',
            page: 1,
            pageSize: JapaneseAsmrLastKnownGood.entries.length,
          );
        }
      },
    );
  }

  Future<SourceSearchPage> _liveCatalog(String keyword, int page) async {
    final url = _catalogUrl(keyword, page);
    try {
      final direct = _directCatalog(await _getHtml(url), Uri.parse(url), page);
      if (direct.items.isNotEmpty || keyword.isNotEmpty) return direct;
    } catch (error) {
      if (keyword.isEmpty) reportCatalogFailure(kind, page, error);
    }
    return _readGateway(url, (text) {
      // A reader can return a verification page with HTTP 200. Validate
      // inside the attempt so it cannot mask the other public variant.
      final items = JapaneseAsmrGatewayParser.catalog(text, pageSize: 100);
      if (items.isEmpty) throw const FormatException('Empty JapaneseASMR archive');
      return SourceSearchPage(
        items: items,
        totalCount: items.length,
        hasMore: text.contains('/page/${page + 1}/'),
      );
    }, catalogPage: keyword.isEmpty ? page : null);
  }

  String? _rating(dom.Element card, Uri base) {
    final ratings = <String>{};
    for (final link in card.querySelectorAll('a[rel~="category"][href]')) {
      final uri = base.resolve(link.attributes['href']!);
      if (playerSourceFor(uri) != kind) continue;
      switch (uri.path) {
        case '/category/rating/sfw/':
          ratings.add('general');
        case '/category/rating/r-15/':
          ratings.add('R15');
        case '/category/rating/maniax/' || '/category/rating/extreme/':
          ratings.add('R18');
      }
    }
    return ratings.length == 1 ? ratings.single : null;
  }

  SourceSearchPage _directCatalog(String html, Uri base, int page) {
    final document = parser.parse(html);
    if (base.hasQuery && document.body?.classes.contains('search-no-results') == true) {
      return const SourceSearchPage(items: [], totalCount: 0, hasMore: false);
    }
    final items = <SourceWorkCandidate>[];
    final archive = document.querySelectorAll('.site-archive-post');
    for (final card in archive.isEmpty ? document.querySelectorAll('article') : archive) {
      final link = card.querySelector('.entry-title a[href], h2 a[href]');
      if (link == null) continue;
      final uri = base.resolve(link.attributes['href']!);
      if (playerSourceFor(uri) != kind || !_isDetailUrl(uri)) {
        continue;
      }
      // Numeric permalinks do not identify the RJ. Never search a window of
      // surrounding HTML: neighboring cards and sidebar images carry other IDs.
      final cover = SourceHtmlParser.extractFirstImage(card.outerHtml, base: uri);
      final canonical = _catalogCode(card.querySelector('strong')?.text, link.text, cover);
      final localId = canonical ?? uri.pathSegments.first;
      final detail = '${uri.origin}${uri.path}';
      final metadata = JapaneseAsmrPageParser._(card.outerHtml);
      final title = link.text.trim();
      final circle = metadata._code?[2]?.trim();
      items.add(
        SourceWorkCandidate(
          ref: UnifiedSourceRef(
            source: kind,
            localId: localId,
            canonicalId: canonical,
            detailUrl: detail,
            title: title,
            coverUrl: cover,
            circle: circle,
          ),
          work: Work(
            id: SourceHtmlParser.stableNegativeId('japaneseasmr:$localId'),
            title: title.isEmpty ? localId : title,
            name: circle,
            age: _rating(card, base),
            release: metadata._release,
            vas: metadata._metadata('').vas,
            images: cover == null ? null : [cover],
            sourceUrl: detail,
            sourceId: canonical,
          ),
        ),
      );
    }
    if (items.isEmpty) throw const FormatException('Unrecognized JapaneseASMR page');
    return SourceSearchPage(
      items: items,
      totalCount: items.length,
      hasMore: document.querySelector('a[rel="next"], a[href*="/page/${page + 1}/"]') != null,
    );
  }

  SourceSearchPage _searchLastKnownGood({
    required String keyword,
    required int page,
    required int pageSize,
  }) {
    final normalizedKeyword = keyword.trim().toLowerCase();
    var items = JapaneseAsmrLastKnownGood.candidates();
    final code = SourceHtmlParser.rjQuery(keyword);
    if (normalizedKeyword.isNotEmpty) {
      items = items.where((candidate) {
        if (code != null) {
          return SourceHtmlParser.canonicalMatchKey(candidate.ref.canonicalId) ==
              SourceHtmlParser.canonicalMatchKey(code);
        }
        final haystack = <String>[
          candidate.work.title,
          candidate.work.name ?? '',
          candidate.ref.canonicalId ?? '',
          candidate.ref.localId,
        ].join(' ').toLowerCase();
        return haystack.contains(normalizedKeyword);
      }).toList(growable: false);
    }

    final safePageSize = pageSize < 1 ? 1 : pageSize;
    final start = (page - 1) * safePageSize;
    if (start >= items.length) {
      return SourceSearchPage(
        items: const [],
        totalCount: items.length,
        hasMore: false,
        isSnapshot: true,
      );
    }
    final selected =
        items.skip(start).take(safePageSize).toList(growable: false);
    return SourceSearchPage(
      items: selected,
      totalCount: items.length,
      hasMore: start + selected.length < items.length,
      isSnapshot: true,
    );
  }

  Future<JapaneseAsmrPageParser> _page(UnifiedSourceRef ref) async {
    final html = await _getSourceText(ref.detailUrl);
    SourceHtmlParser.requireMatchingWork(
      ref.canonicalId ?? ref.localId,
      SourceHtmlParser.extractTitle(html),
    );
    return JapaneseAsmrPageParser._(html);
  }

  @override
  Future<Work> loadDetail(UnifiedSourceRef ref) async {
    final page = await _page(ref);
    final pageUri = Uri.parse(ref.detailUrl);
    final canonical = ref.canonicalId ?? page._canonical;
    final parsedTitle = page._title(ref.title ?? ref.localId, canonical);
    final metadata = page._metadata(parsedTitle);
    final cover =
        SourceHtmlParser.extractFirstImage(page._page.outerHtml, base: pageUri) ?? ref.coverUrl;
    final tags = page
        ._tags(metadata)
        .map(
          (name) =>
              Tag(id: SourceHtmlParser.stableNegativeId('japaneseasmr-tag:$name'), name: name),
        )
        .toList(growable: false);

    return Work(
      id: SourceHtmlParser.stableNegativeId(
        'japaneseasmr:${canonical ?? ref.localId}',
      ),
      title: parsedTitle,
      name: page._code?[2]?.trim() ?? metadata.circle ?? ref.circle,
      vas: metadata.vas,
      tags: tags.isEmpty ? null : tags,
      age: metadata.age,
      release: page._release ?? metadata.release,
      duration: page._total ?? metadata.duration ?? ref.durationSeconds,
      images: cover == null ? null : <String>[cover],
      description: metadata.description,
      sourceUrl: ref.detailUrl,
      sourceId: canonical,
    );
  }

  @override
  Future<List<dynamic>> loadTracks(UnifiedSourceRef ref) async {
    final page = await _page(ref);
    final pageUri = Uri.parse(ref.detailUrl);
    final totalDuration = page._total ?? page._metadata('').duration ?? ref.durationSeconds;
    final chapters = page._chapters(totalDuration);
    final key = SourceHtmlParser.canonicalMatchKey(
      ref.canonicalId ?? page._canonical ?? ref.localId,
    );
    final media = await _resolveMedia(page, pageUri, key);
    if (media == null) return const [];

    final headers = <String, String>{
      'Referer': _publicPage(pageUri),
      'Origin': baseUrl,
      'User-Agent': _userAgent,
    };
    final mediaHash =
        'japanese_asmr:${ref.localId}:media:${SourceHtmlParser.stableNegativeId(media).abs()}';

    if (chapters.isEmpty) {
      return <dynamic>[
        <String, dynamic>{
          'title': _looksHls(media)
              ? page._title(ref.title ?? ref.localId, ref.canonicalId)
              : SourceHtmlParser.basenameFromUrl(media, 0),
          'type': 'audio',
          'hash': mediaHash,
          'sourceTrackId': 'full',
          'mediaStreamUrl': media,
          if (totalDuration != null) 'duration': totalDuration,
          'headers': headers,
        },
      ];
    }

    return chapters.map((chapter) {
      return <String, dynamic>{
        'title': chapter.title,
        'type': 'audio',
        'hash': mediaHash,
        'sourceTrackId': chapter.id,
        'mediaStreamUrl': media,
        'startOffset': chapter.startSeconds,
        if (chapter.endSeconds != null) 'endOffset': chapter.endSeconds!,
        if (chapter.durationSeconds != null)
          'duration': chapter.durationSeconds!,
        'headers': headers,
      };
    }).toList(growable: false);
  }

  static String _publicPage(Uri uri) => '${uri.origin}${uri.path}';

  Future<String?> _resolveMedia(JapaneseAsmrPageParser page, Uri pageUri, String? code) async {
    final candidates = SourceHtmlParser.extractPlayableUrls(page._body.innerHtml, base: pageUri);
    final direct = await _firstReachable(candidates, pageUri, code);
    if (direct != null) return direct;

    // Some players keep the work URL in a script. Accept only the catalog
    // media URL for this exact work there, never another work or an ad.
    if (code != null) {
      final urls = SourceHtmlParser.extractPlayableUrls(page._raw).where((url) {
        final path = url.split('?').first;
        return RegExp(r'^https://v\.weeab0o\.xyz/RJ\d+\.m3u8$').hasMatch(path) &&
            SourceHtmlParser.canonicalMatchKey(path) == code &&
            !candidates.contains(url);
      });
      final stream = await _firstReachable(urls, pageUri, code);
      if (stream != null) return stream;
    }

    // Player 1 / Player 2 are commonly embedded documents. Preserve DOM order
    // so the first usable player wins, and only continue when it cannot resolve.
    for (final playerUrl in JapaneseAsmrPageParser.embeddedPlayerUrls(page._raw, pageUri)) {
      if (playerSourceFor(Uri.tryParse(playerUrl)) != kind) continue;
      try {
        final playerHtml = await _getHtml(playerUrl, referer: _publicPage(pageUri));
        final candidates = SourceHtmlParser.extractPlayableUrls(
          playerHtml,
          base: Uri.parse(playerUrl),
        );
        final resolved = await _firstReachable(candidates, Uri.parse(playerUrl), code);
        if (resolved != null) return resolved;
      } catch (_) {
        continue;
      }
    }
    return null;
  }

  Future<String?> _firstReachable(Iterable<String> candidates, Uri referer, String? code) async {
    if (candidates.isEmpty) return null;
    final direct = candidates.where((url) => !_looksHls(url));
    final hls = candidates.where(_looksHls);
    for (final candidate in <String>[...direct, ...hls]) {
      final uri = Uri.tryParse(candidate);
      if (playerSourceFor(uri) != kind || SourceHtmlParser.conflictsWithWork(code, uri?.path)) {
        continue;
      }
      if (await _probe(candidate, referer)) return candidate;
    }
    return null;
  }

  Future<bool> _probe(String url, Uri referer) async {
    final headers = <String, String>{
      'Referer': _publicPage(referer),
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
      // A resolver probe is advisory. The Android native player may still
      // reach a media host that Dio cannot (different redirect/CDN/network
      // handling), so a syntactically valid media URL must still be allowed
      // through. A probe failure is not equivalent to playback failure.
      final uri = Uri.tryParse(url);
      return uri != null &&
          (uri.scheme == 'http' || uri.scheme == 'https') &&
          (_looksDirectAudio(url) || _looksHls(url));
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

  @override
  Future<UnifiedSourceHealth> checkHealth() async {
    final direct = await super.checkHealth();
    if (direct != UnifiedSourceHealth.broken) return direct;

    try {
      final markdown = await _getGatewayText('$baseUrl/');
      return markdown.contains('japaneseasmr.com')
          ? UnifiedSourceHealth.degraded
          : UnifiedSourceHealth.broken;
    } catch (_) {
      final lastKnownGood = JapaneseAsmrGatewayParser.catalog(
        JapaneseAsmrLastKnownGood.catalogMarkdown,
        pageSize: 1,
      );
      return lastKnownGood.isNotEmpty
          ? UnifiedSourceHealth.degraded
          : UnifiedSourceHealth.broken;
    }
  }

  Future<String> _getSourceText(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null || playerSourceFor(uri) != kind || !_isDetailUrl(uri)) {
      throw const FormatException('Invalid JapaneseASMR detail origin');
    }
    url = _publicPage(uri);
    try {
      final direct = await _getHtml(url);
      final canonical = SourceHtmlParser.extractCanonicalId(direct);
      final hasWorkSignals =
          canonical != null ||
          direct.contains('work_title_jp') ||
          direct.contains('plyr-chapter-playlist') ||
          SourceHtmlParser.extractPlayableUrls(direct, base: Uri.tryParse(url)).isNotEmpty;
      if (hasWorkSignals) return direct;
    } catch (_) {
      // Fall through to the read-only gateway.
    }

    try {
      final markdown = await _getGatewayText(url);
      return JapaneseAsmrGatewayParser.normalizeDetail(markdown);
    } catch (_) {
      final lastKnownGood = JapaneseAsmrLastKnownGood.detailMarkdown(url);
      if (lastKnownGood != null) {
        return JapaneseAsmrGatewayParser.normalizeDetail(lastKnownGood);
      }
      rethrow;
    }
  }

  Future<String> _getGatewayText(String sourceUrl) => _readGateway(sourceUrl, (text) => text);

  Future<T> _readGateway<T>(String sourceUrl, T Function(String) parse, {int? catalogPage}) async {
    for (final gatewayUrl
        in JapaneseAsmrGatewayParser.gatewayUrls(sourceUrl)) {
      try {
        final response = await _client.get<String>(
          gatewayUrl,
          options: Options(
            responseType: ResponseType.plain,
            headers: const <String, String>{
              'User-Agent': _userAgent,
              'Accept': 'text/plain,*/*;q=0.8',
            },
            followRedirects: false,
            sendTimeout: const Duration(seconds: 12),
            receiveTimeout: const Duration(seconds: 22),
            validateStatus: (status) =>
                status != null && status >= 200 && status < 300,
          ),
        );
        final text = response.data ?? '';
        if (text.trim().isNotEmpty) return parse(text);
      } on Exception catch (error) {
        if (catalogPage != null) reportCatalogFailure(kind, catalogPage, error, reader: true);
      }
    }
    throw StateError('JapaneseASMR gateways failed');
  }

  Future<String> _getHtml(
    String url, {
    String? referer,
  }) async {
    final response = await _client.get<String>(
      url,
      options: Options(
        responseType: ResponseType.plain,
        followRedirects: false,
        headers: <String, String>{'Referer': referer ?? '$baseUrl/', 'User-Agent': _userAgent},
        validateStatus: (status) => status != null && status >= 200 && status < 300,
      ),
    );
    return response.data ?? '';
  }
}

String _catalogUrl(String keyword, int page) {
  final path = page <= 1 ? '/' : '/page/$page/';
  final url = '${JapaneseAsmrSourceAdapter.baseUrl}$path';
  return keyword.isEmpty ? url : '$url?s=${Uri.encodeQueryComponent(keyword)}';
}

bool _isDetailUrl(Uri uri) {
  final host = uri.host.toLowerCase().replaceFirst('www.', '');
  if (host != 'japaneseasmr.com') return false;
  return RegExp(r'^/\d+/?$').hasMatch(uri.path);
}
