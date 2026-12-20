import 'dart:io';

import '../utils/source_request_headers.dart';
import 'audio_file_url_resolver.dart';
import 'storage_service.dart';

/// One playback GET chain. Never reattach credentials after leaving
/// their origin, even when a later redirect points back to the server.
class PlaybackRequest {
  PlaybackRequest(String url, Map<String, String> providerHeaders)
    : headers = Map.of(providerHeaders) {
    final source = AudioFileUrlResolver.httpUri(url);
    if (source == null) throw const HttpException('Invalid audio URL');
    // History can bypass resolution. Preserve provider signatures verbatim.
    initialUrl = source.origin == _server?.origin
        ? url
        : AudioFileUrlResolver.withoutSessionToken(url, _token ?? '');
    uri = Uri.parse(initialUrl).removeFragment();
    _visited.add(uri);
    _checkCredentials(uri);
    final media = hentaiAsmrMediaHeaders(uri);
    if (media != null) {
      headers
        ..clear()
        ..addAll(media);
    } else if (uri.origin == _server?.origin) {
      headers.addAll(StorageService.serverCookieHeaders);
    }
  }

  late final String initialUrl;
  late Uri uri;
  final Map<String, String> headers;
  final _visited = <Uri>{};
  final _server = AudioFileUrlResolver.serverUri(
    StorageService.getString('server_host'),
  );
  final _token = StorageService.getString('auth_token');
  final _cookie = StorageService.getString('server_cookie');
  static const redirects = {301, 302, 303, 307, 308};

  void _checkCredentials(Uri target) {
    if (target.origin == _server?.origin) return;
    // Splitting the query into values loses bare keys and echoed name=value
    // cookies. Inspect the whole request without rewriting signed URLs.
    final values = [
      target.toString(),
      Uri.decodeComponent(target.path),
      Uri.decodeQueryComponent(target.query),
      ...headers.keys,
      ...headers.values,
    ];
    final cookies = _cookie?.split(';').map((part) => part.trim());
    for (final secret in [_token, ...?cookies]) {
      if (secret == null || secret.isEmpty) continue;
      final encoded = Uri.encodeQueryComponent(secret);
      if (values.any(
        (value) => value.contains(secret) || value.contains(encoded),
      )) {
        throw const HttpException('Unsafe audio destination');
      }
    }
  }

  void redirect(List<String>? locations) {
    const invalid = HttpException('Invalid audio redirect');
    if (locations == null || locations.length != 1 || _visited.length > 5) {
      throw invalid;
    }
    final location = locations.single.trim();
    if (location.isEmpty || location.contains(r'\')) throw invalid;
    try {
      final next = AudioFileUrlResolver.httpUri(
        uri.resolve(location).removeFragment().toString(),
      );
      if (next == null ||
          !_visited.add(next) ||
          (uri.scheme == 'https' && next.scheme != 'https')) {
        throw invalid;
      }
      if (hentaiAsmrMediaHeaders(uri) != null && hentaiAsmrMediaHeaders(next) == null) {
        headers.removeWhere((name, _) => name.toLowerCase() == 'referer');
      }
      if (next.origin != uri.origin) {
        final provider = playerSourceFor(uri);
        final allowed = provider != null && playerSourceFor(next) != provider
            ? const {'accept', 'range'}
            : const {'accept', 'origin', 'referer', 'user-agent', 'range'};
        headers.removeWhere((name, _) => !allowed.contains(name.toLowerCase()));
      }
      _checkCredentials(next);
      uri = next;
    } on FormatException {
      throw invalid;
    }
  }
}
