import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/services.dart';

import 'ero_voice_file.dart';
import 'vpn_route.dart';

const downloadTools = MethodChannel('hiraukan/download-tools');
const storageReserve = 256 * 1024 * 1024;

Future<int?> freeSpace(String path) async =>
    Platform.isAndroid ? downloadTools.invokeMethod<int>('space', path) : null;

enum TransferFailure { restart, space, invalid, route, expired }

/// A fresh Android pool per transfer. No account interceptor, browser cookies,
/// system proxy overrides from the app, or live connection from the last route.
Future<Dio> _browserClient() async {
  final port = await downloadTools.invokeMethod<int>('port');
  if (port == null || port < 0 || port > 65535) throw TransferFailure.route;
  return Dio(BaseOptions(connectTimeout: const Duration(seconds: 30), receiveTimeout: const Duration(seconds: 90)))
    ..httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () {
        final client = HttpClient();
        client.findProxy = (_) => port == 0 ? 'DIRECT' : 'PROXY 127.0.0.1:$port';
        return client;
      },
    );
}

String _validator(Uri uri, Headers headers, int total) {
  final tag = headers.value('etag');
  // A date alone can be shared by two same-sized objects. An ETag is
  // scoped to the final resource, including redirects, not its whole origin.
  if (tag == null || !RegExp(r'^"[^"]+"$').hasMatch(tag) || total < 1) return 'none';
  return sha256.convert(utf8.encode('${EroVoiceFile.key(uri)}\n$total\n$tag')).toString();
}

Future<void> transferBrowserFile({
  required Dio client,
  required Uri source,
  required File file,
  required String name,
  required int? expected,
  required String? validator,
  required bool Function(String) allowed,
  required void Function(String) saveValidator,
  required CancelToken cancel,
  required ProgressCallback progress,
}) async {
  final offset = file.lengthSync();
  if (offset > 0 && (validator == null || validator == 'none')) throw TransferFailure.restart;
  var uri = source;
  final pool = Platform.isAndroid ? await _browserClient() : client;
  try {
    for (var hops = 0; ; hops++) {
      VpnRoute.requireOpen();
      if (cancel.isCancelled) return;
      Response<ResponseBody> response;
      try {
        response = await pool.getUri<ResponseBody>(
          uri,
          cancelToken: cancel,
          options: Options(
            responseType: ResponseType.stream,
            followRedirects: false,
            receiveDataWhenStatusError: false,
            headers: {'Accept-Encoding': 'identity', if (offset > 0) 'Range': 'bytes=$offset-'},
          ),
        );
      } on DioException catch (e) {
        final status = e.response?.statusCode;
        if (const {401, 403, 404, 410}.contains(status)) throw TransferFailure.expired;
        if (offset > 0 && status == 416) throw TransferFailure.restart;
        final location = e.response?.headers.value('location');
        if (hops >= 5 ||
            !const {301, 302, 303, 307, 308}.contains(status) ||
            location == null ||
            location.isEmpty ||
            location.contains(r'\')) {
          rethrow;
        }
        final next = uri.resolve(location);
        if (!EroVoiceFile.fileHost(next) || !allowed(next.toString())) rethrow;
        uri = next;
        continue;
      }
      final headers = response.headers;
      final length = int.tryParse(headers.value('content-length') ?? '');
      final total = length == null ? expected ?? -1 : offset + length;
      final tag = _validator(uri, headers, total);
      final range = headers.value('content-range');
      if (offset > 0 &&
          (response.statusCode != 206 ||
              tag != validator ||
              (expected != null && expected != total) ||
              length == null ||
              length <= 0 ||
              range != 'bytes $offset-${total - 1}/$total')) {
        throw TransferFailure.restart;
      }
      final type = headers.value('content-type')?.split(';').first.trim().toLowerCase();
      if ((offset == 0 && (response.statusCode != 200 || range != null)) ||
          (expected != null && expected != total) ||
          (headers.value('content-encoding') ?? 'identity') != 'identity' ||
          type?.startsWith('text/') == true ||
          const {
            'application/json',
            'application/xhtml+xml',
            'application/vnd.apple.mpegurl',
          }.contains(type)) {
        throw TransferFailure.invalid;
      }
      var available = await freeSpace(file.parent.path);
      if (available != null && available - storageReserve < total - offset) throw TransferFailure.space;
      if (cancel.isCancelled) return;
      saveValidator(tag);
      final sink = await file.open(mode: FileMode.append);
      var received = offset;
      var checkpoint = received;
      try {
        await for (final bytes in response.data!.stream) {
          if (cancel.isCancelled) return;
          if (received - checkpoint >= 8 * 1024 * 1024) {
            available = await freeSpace(file.parent.path);
            checkpoint = received;
          }
          received += bytes.length;
          if (available != null && received - checkpoint + storageReserve > available) {
            throw TransferFailure.space;
          }
          if (total >= 0 && received > total) throw TransferFailure.invalid;
          await sink.writeFrom(bytes);
          progress(received, total);
        }
      } finally {
        await sink.close();
      }
      if (cancel.isCancelled) return;
      if (total > 0 && received < total) throw const SocketException('Interrupted');
      if (!await EroVoiceFile.valid(file, name, expectedBytes: total, incoming: true)) {
        throw TransferFailure.invalid;
      }
      return;
    }
  } finally {
    if (!identical(pool, client)) pool.close(force: true);
  }
}
