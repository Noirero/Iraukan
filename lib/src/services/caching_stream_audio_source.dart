import 'dart:async';
import 'dart:io';

// ignore_for_file: experimental_member_use
import 'package:just_audio/just_audio.dart';

import 'cache_service.dart';
import 'playback_request.dart';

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

  @override
  Future<StreamAudioResponse> request([int? start, int? end]) async {
    try {
      return await _request(start, end);
    } catch (error) {
      // The proxy prints the thrown exception, including any attached URI.
      throw HttpException('Audio stream failed (${error.runtimeType})');
    }
  }

  Future<StreamAudioResponse> _request(int? start, int? end) async {
    final resolvedStart = start ?? 0;
    final chain = PlaybackRequest(uri.toString(), headers);
    chain.headers.removeWhere((name, _) =>
        name.trim().isEmpty || name.toLowerCase() == HttpHeaders.rangeHeader);
    if (resolvedStart != 0 || end != null) {
      final endInclusive = end != null ? end - 1 : null;
      chain.headers[HttpHeaders.rangeHeader] = endInclusive != null
          ? 'bytes=$resolvedStart-$endInclusive'
          : 'bytes=$resolvedStart-';
    }

    final client = HttpClient();
    late final HttpClientResponse response;
    try {
      while (true) {
        final request = await client.getUrl(chain.uri);
        request.followRedirects = false;
        chain.headers.forEach(request.headers.set);
        final result = await request.close();
        if (PlaybackRequest.redirects.contains(result.statusCode)) {
          try {
            chain.redirect(result.headers[HttpHeaders.locationHeader]);
          } catch (_) {
            _redirectRejected = true;
            rethrow;
          }
          await result.drain<void>();
          continue;
        }
        if (result.statusCode < 200 || result.statusCode >= 300) {
          throw HttpException('Audio request failed (${result.statusCode})');
        }
        response = result;
        break;
      }
    } catch (_) {
      client.close(force: true);
      rethrow;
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
