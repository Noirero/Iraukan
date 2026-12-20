import '../sources/unified_source_models.dart';

// Public MP3 hotlink check. Never derive the referer from a detail/history URL.
Map<String, String>? hentaiAsmrMediaHeaders(Uri uri) =>
    uri.scheme == 'https' && uri.host == 'cdn.hentaiasmr.moe' &&
        !uri.hasPort && uri.userInfo.isEmpty &&
        uri.path.startsWith('/mf/') && uri.path.toLowerCase().endsWith('.mp3')
    ? const {'Referer': 'https://hentaiasmr.moe/'}
    : null;

// Probes, resolved playback and restored History must agree on media origins.
UnifiedSourceKind? playerSourceFor(Uri? uri) {
  if (uri == null || uri.scheme != 'https' || uri.hasPort || uri.userInfo.isNotEmpty) return null;
  return switch (uri.host) {
    'japaneseasmr.com' || 'www.japaneseasmr.com' || 'v.weeab0o.xyz' => UnifiedSourceKind.japaneseAsmr,
    'asmr18.fans' || 'www.asmr18.fans' || 'cdn3.cloudintech.net' => UnifiedSourceKind.asmr18,
    'newapi.asmrhentai.net' => UnifiedSourceKind.asmrHentaiNet,
    _ => null,
  };
}

Map<String, String> publicPlaybackHeaders(
  UnifiedSourceKind? source,
  String url,
  Map<String, String> headers,
) {
  if (headers.isEmpty || source == null || playerSourceFor(Uri.tryParse(url)) != source) {
    return const {};
  }
  final result = <String, String>{};
  for (final entry in headers.entries) {
    final name = entry.key.toLowerCase();
    if (name == 'user-agent' && entry.value == 'Hiraukan/3.8 UnifiedSources') {
      result[entry.key] = entry.value;
    } else if (name == 'origin' || name == 'referer') {
      final uri = Uri.tryParse(entry.value);
      if (uri == null ||
          !(playerSourceFor(uri) == source ||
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
