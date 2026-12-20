import 'dart:async';
import 'dart:io';

// ignore_for_file: experimental_member_use
import 'package:just_audio/just_audio.dart';

import '../sources/unified_source_models.dart';
import '../utils/source_request_headers.dart';
import 'cache_service.dart';
import 'log_service.dart';
import 'playback_request.dart';
import 'vpn_route.dart';

class CachingStreamAudioSource extends StreamAudioSource {
  CachingStreamAudioSource({
    required this.uri,
    required this.hash,
    this.headers = const {},
    this.contentTypeOverride,
  });

  final Uri uri;
  final String hash;
  final Map<String, String> headers;
  final String? contentTypeOverride;

  // just_audio turns request failures into a generic proxy error. Remember
  // policy rejections so the player cannot bypass them by retrying natively.
  bool _redirectRejected = false;
  bool get redirectRejected => _redirectRejected;

  // Only protected Opus overrides the media type. Its source is
  // excluded from the streaming cache and Media3 may abandon a GET to seek.
  bool get _opus => contentTypeOverride == 'audio/ogg';
  int? _lastStatus;
  int? get lastStatus => _lastStatus;
  bool get rejected => _redirectRejected || (lastStatus ?? 0) ~/ 100 == 4;
  final _pending = <HttpClient>{};
  bool _retired = false;

  // just_audio can keep a proxy handler after a source has been replaced.
  void retire() {
    _retired = true;
    for (final client in _pending.toList()) {
      client.close(force: true);
    }
    _pending.clear();
  }

  void _trace(String event) {
    LogService.instance.info(
      'ASMR Hentai Opus range $event gate=${VpnRoute.blocked ? 'closed' : 'open'}',
      tag: 'Audio',
    );
  }

  @override
  Future<StreamAudioResponse> request([int? start, int? end]) async {
    try {
      return await _request(start, end);
    } catch (error) {
      if (_opus) _trace('request failed ${error.runtimeType}');
      // The proxy prints the thrown exception, including any attached URI.
      throw HttpException('Audio stream failed (${error.runtimeType})');
    }
  }

  Future<StreamAudioResponse> _request(int? start, int? end) async {
    if (_opus && (_retired || rejected)) {
      throw const HttpException('Audio source unavailable');
    }
    final resolvedStart = start ?? 0;
    final chain = PlaybackRequest(uri.toString(), headers);
    if (_opus) {
      chain.headers
        ..clear()
        ..addAll(publicPlaybackHeaders(
          UnifiedSourceKind.asmrHentaiNet, chain.initialUrl, headers,
        ));
    }
    chain.headers.removeWhere((name, _) =>
        name.trim().isEmpty || name.toLowerCase() == HttpHeaders.rangeHeader);
    // The provider returns an empty 409 for an unbounded GET without Range.
    if (_opus || resolvedStart != 0 || end != null) {
      final endInclusive = end != null ? end - 1 : null;
      chain.headers[HttpHeaders.rangeHeader] = endInclusive != null
          ? 'bytes=$resolvedStart-$endInclusive'
          : 'bytes=$resolvedStart-';
    }

    final client = HttpClient();
    if (_opus) _pending.add(client);
    late final HttpClientResponse response;
    try {
      while (true) {
        if (_opus) VpnRoute.requireOpen();
        final request = await client.getUrl(chain.uri);
        request.followRedirects = false;
        chain.headers.forEach(request.headers.set);
        if (_opus) request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
        final result = await request.close();
        if (_opus) {
          _lastStatus = result.statusCode;
          final type = result.headers[HttpHeaders.contentTypeHeader]
              ?.firstOrNull?.split(';').first.trim().toLowerCase();
          final mime = const {
            'audio/ogg', 'audio/opus', 'application/ogg',
            'application/octet-stream', 'text/html', 'text/plain',
          }.contains(type) ? type : 'other';
          final names = chain.headers.keys.map((k) => k.toLowerCase());
          _trace('HTTP ${result.statusCode} ${resolvedStart == 0 ? 'start' : 'seek'} '
              'mime=$mime sameOrigin=${chain.uri.origin == uri.origin} '
              'ref=${names.contains('referer')} origin=${names.contains('origin')} '
              'ua=${names.contains('user-agent')}');
        }
        if (PlaybackRequest.redirects.contains(result.statusCode)) {
          try {
            chain.redirect(result.headers[HttpHeaders.locationHeader]);
          } catch (_) {
            _redirectRejected = true;
            if (_opus) _trace('redirect rejected');
            rethrow;
          }
          await result.drain<void>();
          continue;
        }
        if (result.statusCode < 200 || result.statusCode >= 300) {
          throw HttpException('Audio request failed (${result.statusCode})');
        }
        if (_opus) return _opusResponse(client, result, resolvedStart, end);
        response = result;
        break;
      }
    } catch (_) {
      client.close(force: true);
      rethrow;
    } finally {
      // After handoff the proxy owns cancellation. Closing a live stream
      // here would truncate its declared Content-Length during a seek.
      _pending.remove(client);
    }

    final totalLength = _parseSourceLength(response.headers, resolvedStart);
    final responseLength = response.contentLength >= 0
        ? response.contentLength
        : (totalLength != null ? totalLength - resolvedStart : null);
    final contentType = response.headers.contentType?.toString();

    final controller = StreamController<List<int>>();
    final tempFile = await CacheService.prepareAudioCacheTempFile(hash);
    final existingLength = await tempFile.length();

    // 非顺序请求时，仅做透传，不写入缓存
    if (resolvedStart != existingLength) {
      () async {
        try {
          await for (final chunk in response) {
            controller.add(chunk);
          }
          await controller.close();
        } catch (error, stackTrace) {
          controller.addError(
            HttpException('Audio read failed (${error.runtimeType})'),
            stackTrace,
          );
          await controller.close();
        } finally {
          client.close();
        }
      }();

      return StreamAudioResponse(
        sourceLength: totalLength,
        contentLength: responseLength,
        offset: resolvedStart,
        stream: controller.stream,
        contentType:
            contentTypeOverride ?? contentType ?? 'application/octet-stream',
      );
    }

    final raf = await tempFile.open(mode: FileMode.writeOnlyAppend);

    () async {
      try {
        await for (final chunk in response) {
          controller.add(chunk);
          await raf.writeFrom(chunk);
        }
        await raf.flush();
        await raf.close();
        await controller.close();

        if (totalLength != null) {
          final finalized = await CacheService.finalizeAudioCacheFile(
            hash,
            expectedSize: totalLength,
          );
          if (!finalized) {
            await CacheService.resetAudioCachePartial(hash);
          }
        }
      } catch (error, stackTrace) {
        await raf.close();
        await CacheService.resetAudioCachePartial(hash);
        controller.addError(
          HttpException('Audio read failed (${error.runtimeType})'),
          stackTrace,
        );
        await controller.close();
      } finally {
        client.close();
      }
    }();

    return StreamAudioResponse(
      sourceLength: totalLength,
      contentLength: responseLength,
      offset: resolvedStart,
      stream: controller.stream,
      contentType:
            contentTypeOverride ?? contentType ?? 'application/octet-stream',
    );
  }

  StreamAudioResponse _opusResponse(
    HttpClient client,
    HttpClientResponse response,
    int start,
    int? end,
  ) {
    final partial = response.statusCode == HttpStatus.partialContent;
    int? length = response.contentLength < 0 ? null : response.contentLength;
    int? total = length;
    if (partial) {
      final range = RegExp(r'^bytes (\d+)-(\d+)/(\d+)$', caseSensitive: false)
          .firstMatch(response.headers.value(HttpHeaders.contentRangeHeader) ?? '');
      final first = int.tryParse(range?[1] ?? '');
      final last = int.tryParse(range?[2] ?? '');
      total = int.tryParse(range?[3] ?? '');
      if (first != start || last == null || total == null ||
          last < start || last >= total || (end != null && last >= end) ||
          (length != null && length != last - start + 1)) {
        _trace('invalid content range');
        throw const HttpException('Invalid audio range');
      }
      length = last - start + 1;
    } else if (response.statusCode != HttpStatus.ok) {
      throw const HttpException('Invalid audio response');
    }

    // just_audio emits 206 for ANY non-null offset on a range request.
    // When a server ignores Range, pass through a real 200 so Media3 skips
    // from byte zero rather than reading the Ogg header as the final page.
    return StreamAudioResponse(
      sourceLength: total,
      contentLength: length,
      offset: partial ? start : null,
      stream: _opusBytes(client, response, !partial || start == 0),
      contentType: 'audio/ogg',
    );
  }

  Stream<List<int>> _opusBytes(
    HttpClient client,
    HttpClientResponse response,
    bool fromStart,
  ) async* {
    final prefix = <int>[];
    try {
      await for (final chunk in response) {
        if (fromStart && prefix.length < 36) {
          prefix.addAll(chunk.take(36 - prefix.length));
          if (prefix.length == 36) {
            final opus = String.fromCharCodes(prefix, 0, 4) == 'OggS' &&
                String.fromCharCodes(prefix, 28) == 'OpusHead';
            _trace('OggOpusHeader=$opus');
          }
        }
        yield chunk;
      }
    } catch (error) {
      if (_retired) return;
      _trace('read failed ${error.runtimeType}');
      throw const HttpException('Audio read failed');
    } finally {
      client.close(force: true);
    }
  }

  int? _parseSourceLength(HttpHeaders headers, int start) {
    final contentRange = headers.value(HttpHeaders.contentRangeHeader);
    if (contentRange != null) {
      final match = RegExp(r'bytes \d+-\d+/(\d+)').firstMatch(contentRange);
      if (match != null) {
        return int.tryParse(match.group(1)!);
      }
    }

    final length = headers.contentLength;
    if (length != -1 && start == 0) {
      return length;
    }
    return null;
  }
}
