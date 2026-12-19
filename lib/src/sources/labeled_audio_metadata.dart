import 'package:html/dom.dart' as dom;

import '../models/work.dart';
import 'source_html_parser.dart';

/// Credits embedded in audio detail pages. A time in a playlist or a number
/// in a title is not a work duration or an age rating.
class LabeledAudioMetadata {
  LabeledAudioMetadata(String html, {required String source}) {
    final body = visibleMarkup(html)
        .replaceAll(RegExp(r'</a>\s*<a\b', caseSensitive: false), '</a>、<a')
        .replaceAll(RegExp(r'\s+<a\b', caseSensitive: false), ' <a')
        .replaceAll(
          RegExp(r'<br\s*/?>|</(?:p|div|li|tr|h[1-6]|section|article)>', caseSensitive: false),
          '\n',
        );
    String? dateRow;
    for (final line in body.split('\n').map(SourceHtmlParser.stripTags)) {
      if (line.isEmpty) continue;
      if (_end.hasMatch(line)) break;
      if (source == 'asmr18' && line.contains('年')) {
        // ASMR+18 also has a standalone date row above the product code.
        dateRow ??= _date(line);
      }
      _read(line);
    }
    final summary = SourceHtmlParser.extractMetaContent(html, 'description');
    if (summary != null) {
      final remaining = _read(SourceHtmlParser.stripTags(summary));
      if (remaining.isNotEmpty) description = remaining;
    }
    release ??= dateRow;
    _finish(source);
  }

  // Unlike the short catalog blurbs, these can be long stories. Only consume
  // a complete credit row, never a mention of an actor in a sentence.
  LabeledAudioMetadata.detail({
    required String source,
    required String title,
    required String? summary,
    Iterable<String> rows = const [],
  }) {
    bool credit(String line) {
      final match = RegExp(
        r'^(?:【(CV|声優|出演)】\s*|'
        r'(CV|VA|声優|出演|Voice Actors?|Circle|サークル|Tags?|Genres?|ジャンル|'
        r'Release Date|発売日|販売日|Age Rating|Rating|対象年齢|年齢指定|Duration|総再生時間|再生時間)'
        r'\s*[:：]\s*)(.+)$',
        caseSensitive: false,
      ).firstMatch(line);
      if (match == null || !cleanText(line)) return false;
      final label = (match[1] ?? match[2])!.toLowerCase();
      final value = match[3]!.trim();
      if (value.isEmpty || value.length > 200) return false;
      if (const {'cv', 'va', '声優', '出演', 'voice actor', 'voice actors'}.contains(label)) {
        if (value.contains(RegExp(r'[。！？!?:：]|[.]($|\s)'))) return false;
        final names = value
            .split(RegExp(r'[,、，/／]'))
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty);
        if (names.isEmpty) return false;
        (_voices ??= {}).addAll(names);
        return true;
      }
      return _store(label, value);
    }

    for (final row in rows) {
      credit(row);
    }
    if (summary != null) {
      final fragment = dom.Element.tag('div')..innerHtml = summary;
      removeNonContent(fragment);
      for (final node in fragment.querySelectorAll('br,p,div,li')) {
        node.nodes.add(dom.Text('\n'));
      }
      final remaining = <String>[];
      for (final raw in fragment.text.split(RegExp(r'\n|[|｜]'))) {
        final line = raw.trim();
        if (!cleanText(line) || line == title || credit(line)) continue;
        if (source == 'asmr_hentai_net') {
          final subtitle = RegExp(
            r'^(?:字幕|Subtitles?)\s*[:：]\s*(.+)$',
            caseSensitive: false,
          ).firstMatch(line);
          if (subtitle != null) {
            subtitleLanguage = switch (subtitle[1]!.toLowerCase()) {
              '日本語' || 'japanese' || 'ja' => 'ja',
              'indonesian' || 'bahasa indonesia' || 'id' => 'id',
              'english' || 'en' => 'en',
              _ => null,
            };
            if (subtitleLanguage != null) continue;
          }
        }
        if (source == 'japaneseasmr' &&
            (RegExp(r'^\[\d{6}\]\[[^\]]+\]').hasMatch(line) ||
                RegExp(
                  r'^(?:総再生時間|再生時間|収録時間|Total (?:time|duration))\s*[:：]',
                  caseSensitive: false,
                ).hasMatch(line))) {
          continue;
        }
        remaining.add(line);
      }
      final text = remaining.join('\n').trim();
      if (text.isNotEmpty) description = text;
    }
    _finish(source);
  }

  static void removeNonContent(dom.Element root) {
    for (final node in root.querySelectorAll(
      'script, style, template, noscript, nav, footer, aside, form, iframe, '
      '[hidden], [aria-hidden="true"], [role="navigation"], .menu, .navigation, '
      '.ad, .ads, .adsbygoogle, .advertisement, .related, .related-posts, .comments, #comments',
    )) {
      node.remove();
    }
    for (final node in root.querySelectorAll('[style]')) {
      if (_hidden.hasMatch(node.attributes['style']!)) node.remove();
    }
  }

  static final _hidden = RegExp(
    r'(?:^|;)\s*(?:display\s*:\s*none|visibility\s*:\s*hidden)\s*(?:!important\s*)?(?:;|$)',
    caseSensitive: false,
  );

  static final _nonContent = RegExp(
    r'<[/!a-z][^>]*>|[{}]|(?:window|document|location)\s*\.\w|function\s*\w*\s*\(|'
    r'javascript:|=>|^(?:var|let|const)\s+[\w$]+\s*=|'
    r'^(?:HLS|Chapter|Player [12]|Video Ads|Advertisement|Next post|Previous post)$',
    caseSensitive: false,
  );

  static bool cleanText(String value) => !_nonContent.hasMatch(value);

  void _finish(String source) {
    vas = _voices
        ?.map(
          (name) =>
              Va(id: '$source-va:${SourceHtmlParser.stableNegativeId(name).abs()}', name: name),
        )
        .toList(growable: false);
    tags = _genres
        ?.map((name) => Tag(id: SourceHtmlParser.stableNegativeId('$source-tag:$name'), name: name))
        .toList(growable: false);
  }

  String? circle, release, age, description, subtitleLanguage;
  int? duration;
  Set<String>? _voices, _genres;
  List<Va>? vas;
  List<Tag>? tags;

  static String visibleMarkup(String html) => html.replaceAll(
    RegExp(
      r'<(head|script|style|nav|aside|footer|h1)\b[^>]*>.*?</\1>|<!--.*?-->',
      caseSensitive: false,
      dotAll: true,
    ),
    ' ',
  );

  static final _end = RegExp(r'^(?:Comments|Related|コメント|関連)', caseSensitive: false);
  static final _labels = RegExp(
    r'(?:^|[\s,、])'
    r'(声優|サークル|ジャンル|発売日|販売日|年齢指定|対象年齢|総再生時間|再生時間|'
    r'シナリオ|イラスト|音楽|プレイリスト|Voice Actors?|CV|Circle|Genres?|Tags?|'
    r'Release Date|Age Rating|Rating|Duration|Description)'
    r'(\s*[:：]\s*|\s+)',
    caseSensitive: false,
  );

  String _read(String text) {
    if (!_labels.hasMatch(text)) return text;
    final remaining = <String>[];
    for (final part in text.split(RegExp(r'[|｜;；\n]|(?<=[。.!?])\s+'))) {
      final line = part.trim();
      if (line.isEmpty) continue;
      final matches = _labels.allMatches(line).toList();
      // A word in a credited name ("Blue Circle Studio") is not another
      // field. Accept unpunctuated English credits only as a group.
      final bareGroup =
          matches.length > 1 &&
          matches.first.start == 0 &&
          !line.endsWith('.') &&
          matches.every((m) => m[2]!.trim().isEmpty);
      final labels = matches.where((m) {
        if (bareGroup || m[2]!.trim().isNotEmpty) return true;
        return !RegExp(
          r'^(?:Voice Actors?|CV|Circle|Genres?|Tags?)$',
          caseSensitive: false,
        ).hasMatch(m[1]!);
      }).toList();
      if (labels.isEmpty) {
        remaining.add(line);
        continue;
      }
      if (labels.first.start > 0) remaining.add(line.substring(0, labels.first.start).trim());
      for (var i = 0; i < labels.length; i++) {
        final label = labels[i];
        final end = i + 1 < labels.length ? labels[i + 1].start : line.length;
        final value = line.substring(label.end, end).trim().replaceFirst(RegExp(r'[,、]$'), '');
        final field = label[1]!.toLowerCase();
        if (value.isEmpty || value.length > 300 || !_store(field, value)) {
          remaining.add(line.substring(label.start, end).trim());
        }
      }
    }
    return remaining.join(' ');
  }

  bool _store(String label, String value) {
    switch (label) {
      case '発売日' || '販売日' || 'release date':
        final date = _date(value);
        if (date == null) return false;
        release ??= date;
      case '年齢指定' || '対象年齢' || 'age rating' || 'rating':
        if (!RegExp(
          r'^(?:R-?(?:15|18)|全年齢(?:向け)?|All Ages|18\+)$',
          caseSensitive: false,
        ).hasMatch(value)) {
          return false;
        }
        age ??= value;
      case '総再生時間' || '再生時間' || 'duration':
        final seconds = clockDuration(value);
        if (seconds == null) return false;
        duration ??= seconds;
      case '声優' ||
          'cv' ||
          'voice actor' ||
          'voice actors' ||
          'サークル' ||
          'circle' ||
          'ジャンル' ||
          'genre' ||
          'genres' ||
          'tag' ||
          'tags':
        if (value.contains(RegExp(r'[:：。!?]'))) return false;
        final names = value
            .split(RegExp('[,、，]'))
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty)
            .toSet();
        if (names.isEmpty) return false;
        if (label == 'circle' || label == 'サークル') {
          circle ??= value;
        } else if (label == '声優' || label == 'cv' || label.startsWith('voice')) {
          _voices ??= names;
        } else {
          _genres ??= names;
        }
      default:
        return false;
    }
    return true;
  }

  static int? clockDuration(String value) {
    if (!RegExp(r'^(?:\d{1,2}:)?[0-5]?\d:[0-5]\d$').hasMatch(value)) return null;
    final seconds = SourceHtmlParser.parseDurationSeconds(value);
    return seconds == 0 ? null : seconds;
  }

  static String? _date(String value) {
    final match = RegExp(
      r'^(20\d\d)[年/-]\s*(\d{1,2})[月/-]\s*(\d{1,2})(?:日(?:\d{1,2}時)?)?$',
    ).firstMatch(value);
    if (match == null) return null;
    final year = int.parse(match[1]!);
    final month = int.parse(match[2]!);
    final day = int.parse(match[3]!);
    final date = DateTime.utc(year, month, day);
    if (date.month != month || date.day != day) return null;
    return date.toIso8601String().substring(0, 10);
  }
}
