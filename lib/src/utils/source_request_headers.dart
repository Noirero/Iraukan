import '../sources/unified_source_models.dart';

// Probes, resolved playback and restored History must agree on media origins.
bool isPlayerOrigin(UnifiedSourceKind? source, String url) {
  final uri = Uri.tryParse(url);
  if (uri == null || uri.scheme != 'https' || uri.hasPort || uri.userInfo.isNotEmpty) return false;
  return switch (source) {
    UnifiedSourceKind.japaneseAsmr =>
      const {'japaneseasmr.com', 'www.japaneseasmr.com', 'v.weeab0o.xyz'}.contains(uri.host),
    UnifiedSourceKind.asmr18 =>
      const {'asmr18.fans', 'www.asmr18.fans', 'cdn3.cloudintech.net'}.contains(uri.host),
    UnifiedSourceKind.asmrHentaiNet => uri.host == 'newapi.asmrhentai.net',
    _ => false,
  };
}

Map<String, String> publicPlaybackHeaders(
  UnifiedSourceKind? source,
  String url,
  Map<String, String> headers,
) {
  if (headers.isEmpty || !isPlayerOrigin(source, url)) return const {};
  final result = <String, String>{};
  for (final entry in headers.entries) {
    final name = entry.key.toLowerCase();
    if (name == 'user-agent' && entry.value == 'Hiraukan/3.8 UnifiedSources') {
      result[entry.key] = entry.value;
    } else if (name == 'origin' || name == 'referer') {
      final uri = Uri.tryParse(entry.value);
      if (uri == null ||
          !(isPlayerOrigin(source, entry.value) ||
              (source == UnifiedSourceKind.asmrHentaiNet && entry.value == 'https://asmrhentai.net'))) {
        continue;
      }
      result[entry.key] = name == 'origin' ? uri.origin : '${uri.origin}${uri.path}';
    }
  }
  return result;
}

Map<String, String>? sourceImageHeadersFor(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null || uri.scheme != 'https' || uri.hasPort || uri.userInfo.isNotEmpty) return null;

  final host = uri.host.toLowerCase();
  if (host == 'pic.weeabo0.xyz' ||
      host == 'img.weeabo0.xyz' ||
      host == 'pic1.weeabo0.xyz') {
    return const <String, String>{
      'Referer': 'https://japaneseasmr.com/',
      'Origin': 'https://japaneseasmr.com',
      'User-Agent': 'Hiraukan/3.8 UnifiedSources',
    };
  }
  return null;
}
