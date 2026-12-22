import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;

import 'labeled_audio_metadata.dart';

/// Only use timestamps from the same work document as the stream. In
/// particular, a list of per-file running times is not a list of offsets.
class VirtualChapters {
  static final _row = RegExp(
    r'^(?:[-*•]\s+)?\|?\s*[\[(【]?(\d+:\d+(?::\d+)?)(?!:\d)[\])】]?(?:\s*[|｜:：–—-]\s*|\s+)(.+?)\s*\|?$',
  );
  static final _clock = RegExp(r'^(?:\d{1,2}:[0-5]\d|\d{1,3}):[0-5]\d$');
  static final _trailing = RegExp(r'^(.+?)\s+[\[(【]?(\d+:\d+(?::\d+)?)[\])】]?$');
  static final _heading = RegExp(
    r'^[#■◆【\s*]*(?:track\s*list|chapters?|トラックリスト|収録内容|daftar trek)[】:\s：*]*$',
    caseSensitive: false,
  );
  static final _total = RegExp(
    r'^(?:total\s*(?:duration|time)|総再生時間|収録時間|再生時間)\s*[:：]?\s*\d',
    caseSensitive: false,
  );
  static final _link = RegExp(r'\[([^\]]+)\]\([^)]+\)');

  static Map<int, String> read(String markup, int? total) {
    final doc = html.parse(markup);
    LabeledAudioMetadata.removeNonContent(doc.documentElement!);
    final body = doc.querySelector('article') ?? doc.body!;
    for (final nested in body.querySelectorAll('article')) {
      nested.remove();
    }
    for (final node in body.querySelectorAll('br,p,li,tr,div,h1,h2,h3,h4,section')) {
      node.nodes.add(dom.Text('\n'));
    }
    for (final cell in body.querySelectorAll('td,th,a')) {
      cell.nodes.add(dom.Text(' '));
    }
    final rows = <int, String>{};
    var closed = false;
    var labelled = false;
    bool? trailing;
    for (final raw in body.text.split('\n')) {
      final line = raw.replaceAllMapped(_link, (m) => '${m[1]} ').trim();
      if (line.isEmpty) continue;
      if (_total.hasMatch(line)) {
        if (rows.isNotEmpty) break;
        continue;
      }
      if (_heading.hasMatch(line)) {
        labelled = true;
        continue;
      }
      final leading = _row.firstMatch(line);
      final last = labelled && !closed ? _trailing.firstMatch(line) : null;
      if (leading == null && last == null) {
        if (rows.isNotEmpty) closed = true;
        continue;
      }
      trailing ??= leading == null;
      if (trailing != (leading == null)) return const {};
      final time = leading?[1] ?? last![2]!;
      final title = (leading?[2] ?? last![1]!).replaceAll(RegExp(r'\s+'), ' ').trim();
      if (!_clock.hasMatch(time) ||
          title.isEmpty ||
          title == '|' ||
          !LabeledAudioMetadata.cleanText(title) ||
          title.contains('://') ||
          RegExp(r'\d+:\d{2}').hasMatch(title)) {
        return const {};
      }
      final start = time.split(':').fold(0, (sum, part) => 60 * sum + int.parse(part));
      if (rows[start] == title) continue;
      if (closed ||
          (total != null && start >= total) ||
          (rows.isEmpty ? start != 0 : start <= rows.keys.last)) {
        return const {};
      }
      rows[start] = title;
    }
    return rows.length >= 2 ? rows : const {};
  }

  static List<dynamic> expand(List<dynamic> files, String markup, int? total) {
    if (files.length != 1 || files.single is! Map) return files;
    final file = Map<String, dynamic>.from(files.single);
    if (file['type'] == 'folder' && file['children'] is List) {
      file['children'] = expand(file['children'], markup, total);
      return [file];
    }
    if (file['type'] != 'audio') return files;
    final length = file['duration'] is int ? file['duration'] as int : total;
    final titles = read(markup, length);
    if (titles.isEmpty) return files;
    final starts = titles.keys.toList();
    return [
      for (final (i, start) in starts.indexed)
        {
          ...file,
          'title': titles[start],
          'sourceTrackId': file['sourceTrackId'] == null
              ? 'offset-$start'
              : '${file["sourceTrackId"]}#offset-$start',
          'startOffset': start,
          if ((i + 1 < starts.length ? starts[i + 1] : length) case final end?) ...{
            'endOffset': end,
            'duration': end - start,
          },
        },
    ];
  }
}
