import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:ffmpeg_kit_flutter_new_min/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new_min/ffprobe_kit.dart';
import 'package:ffmpeg_kit_flutter_new_min/return_code.dart';

import '../sources/unified_source_models.dart';
import '../utils/source_request_headers.dart';
import 'browser_transfer.dart' show downloadTools, storageReserve;
import 'vpn_route.dart';

enum HlsFailure {
  playlist,
  origin,
  encryption,
  expired,
  network,
  space,
  changed,
  corrupt,
  route,
  storage,
  background,
  wifi,
  busy,
  segment,
}

enum HlsSpeed {
  stable(2),
  balanced(4),
  fast(8),
  automatic(4);

  const HlsSpeed(this.initial);
  final int initial;
}

// Changes only the number of new requests. Never interrupt a good segment
// just because another request took longer than usual.
class HlsWindow {
  HlsWindow(this.mode) : size = mode.initial;
  final HlsSpeed mode;
  int size;
  int _good = 0;
  double? _latency;

  void observe(int ms, {bool failed = false}) {
    if (mode != HlsSpeed.automatic) return;
    final baseline = _latency ?? ms.toDouble();
    if (failed || ms > max(1000, baseline * 2)) {
      size = max(2, size ~/ 2);
      _good = 0;
    } else if (++_good >= size * 2) {
      size = min(8, size + 1);
      _good = 0;
    }
    if (!failed) _latency = baseline * .8 + ms * .2;
  }
}

typedef HlsPart = ({Uri url, int ms, Uri? key, String? iv});
typedef HlsVariant = ({Uri url, int rate, Uri? subtitles});
typedef HlsProgress = ({int done, int count, int bytes, int estimate, String signature, int? rate});

String hlsDigest(String value) => sha256.convert(utf8.encode(value)).toString();

class HlsPlaylist {
  HlsPlaylist(this.parts, this.sequence, this.init, this.rate, this.subtitles);
  final List<HlsPart> parts;
  final int sequence, rate;
  final Uri? init, subtitles;
  late final int duration = parts.fold<int>(0, (sum, part) => sum + part.ms);

  // Ignore rotated signatures. A changed segment order, path or timeline
  // must never be spliced into a previous attempt.
  late final String signature = hlsDigest(
    jsonEncode([
      rate,
      sequence,
      init?.origin,
      init?.path,
      for (final p in parts) [p.url.origin, p.url.path, p.ms, p.key != null],
    ]),
  );

  int estimate(int bytes, int elapsed) => max(
    bytes,
    elapsed > 0 ? (bytes * duration / elapsed).ceil() : (duration * (rate > 0 ? rate : 192000) / 8000).ceil(),
  );
}

Map<String, String> _attributes(String line) => {
  for (final m in RegExp(
    r'(?:^|,)([\w-]+)=(?:"([^"]*)"|([^,]+))',
  ).allMatches(line.substring(line.indexOf(':') + 1)))
    m[1]!: m[2] ?? m[3]!,
};

// Only finite VOD playlists with self-contained segments or a single
// fMP4 initialization section. Reject unsupported layouts before writing.
class HlsSession {
  HlsSession(
    this.source,
    this.playlist,
    Map<String, String> headers,
    this.cancel, {
    Dio? client,
    this.bytesPerSecond = 0,
    this.allowNetwork,
  }) : _client =
           client ??
           Dio(
             BaseOptions(connectTimeout: const Duration(seconds: 12), receiveTimeout: const Duration(seconds: 25)),
           ),
       _headers = publicPlaybackHeaders(source, playlist.toString(), headers),
       _sessionHeaders = {
         for (final e in headers.entries)
           if (const {'cookie', 'authorization'}.contains(e.key.toLowerCase()) &&
               !e.value.contains(RegExp(r'[\r\n]')))
             e.key: e.value,
       };

  final UnifiedSourceKind source;
  final Uri playlist;
  final CancelToken cancel;
  final Dio _client;
  final Map<String, String> _headers;
  final Map<String, String> _sessionHeaders;
  final int bytesPerSecond;
  final Future<bool> Function()? allowNetwork;
  final _keys = <Uri, Future<Uint8List>>{};
  final _clock = Stopwatch()..start();
  int _nextMicros = 0;
  final _route = VpnRoute.generation;

  void check() {
    if (cancel.isCancelled || VpnRoute.blocked || _route != VpnRoute.generation) throw HlsFailure.route;
  }

  Uri _allowed(Uri uri) {
    if (playerSourceFor(uri) != source || uri.hasFragment) throw HlsFailure.origin;
    return uri;
  }

  Future<Uint8List> _read(Uri url, {int limit = 16 * 1024 * 1024}) async {
    check();
    _allowed(url);
    if (allowNetwork != null && !await allowNetwork!()) throw HlsFailure.wifi;
    check();
    try {
      final response = await _client.getUri<ResponseBody>(
        url,
        cancelToken: cancel,
        options: Options(
          responseType: ResponseType.stream,
          followRedirects: false,
          headers: {..._headers, if (url.origin == playlist.origin) ..._sessionHeaders},
          validateStatus: (s) => s == 200,
        ),
      );
      final body = response.data!;
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in body.stream.timeout(const Duration(seconds: 25))) {
        check();
        if (bytes.length + chunk.length > limit) throw HlsFailure.playlist;
        bytes.add(chunk);
        if (bytesPerSecond > 0) {
          // Reserve time on one clock shared by every parallel response.
          final now = _clock.elapsedMicroseconds;
          _nextMicros = max(_nextMicros, now) + (chunk.length * 1000000 / bytesPerSecond).ceil();
          await Future.any([Future<void>.delayed(Duration(microseconds: _nextMicros - now)), cancel.whenCancel]);
        }
      }
      check();
      if (bytes.isEmpty) throw HlsFailure.network;
      return bytes.takeBytes();
    } on DioException catch (e) {
      check();
      if (e.response?.statusCode == 429 || e.response?.headers.value('retry-after') != null) {
        throw HlsFailure.busy;
      }
      if (const {401, 403, 404, 410}.contains(e.response?.statusCode)) throw HlsFailure.expired;
      throw HlsFailure.network;
    } on TimeoutException {
      throw HlsFailure.network;
    }
  }

  Future<List<String>> _lines(Uri uri) async {
    final text = utf8.decode(await _read(uri, limit: 2 * 1024 * 1024));
    final lines = const LineSplitter().convert(text).map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
    if (lines.firstOrNull != '#EXTM3U') throw HlsFailure.playlist;
    return lines;
  }

  Future<List<HlsPlaylist>> load({int? rate, bool probe = false}) async {
    final root = await _lines(playlist);
    final groups = <String, Uri>{};
    for (final line in root.where((l) => l.startsWith('#EXT-X-MEDIA:'))) {
      final a = _attributes(line);
      if (a['TYPE'] == 'SUBTITLES' && a['URI'] != null) {
        groups.putIfAbsent(a['GROUP-ID']!, () => playlist.resolve(a['URI']!));
      }
    }
    final variants = <HlsVariant>[];
    for (final (i, line) in root.indexed) {
      if (!line.startsWith('#EXT-X-STREAM-INF:')) continue;
      final a = _attributes(line);
      final bps = int.tryParse(a['BANDWIDTH'] ?? '');
      if (bps == null || bps <= 0 || i + 1 == root.length || root[i + 1].startsWith('#') || variants.length >= 8) {
        throw HlsFailure.playlist;
      }
      variants.add((url: playlist.resolve(root[i + 1]), rate: bps, subtitles: groups[a['SUBTITLES']]));
    }
    if (variants.isEmpty) variants.add((url: playlist, rate: 0, subtitles: groups.values.firstOrNull));
    final result = <HlsPlaylist>[];
    HlsFailure failure = HlsFailure.changed;
    for (final v in variants) {
      if (rate != null && rate != v.rate || result.any((p) => p.rate == v.rate)) continue;
      try {
        final media = _parse(v, v.url == playlist ? root : await _lines(v.url));
        if (probe) {
          if (media.init != null) await initBytes(media);
          await segment(media, 0);
        }
        result.add(media);
      } on HlsFailure catch (e) {
        check();
        failure = e;
      }
    }
    if (result.isEmpty) throw failure;
    return result;
  }

  HlsPlaylist _parse(HlsVariant variant, List<String> lines) {
    if (lines.last != '#EXT-X-ENDLIST') throw HlsFailure.playlist;
    final parts = <HlsPart>[];
    Uri? key, init;
    String? iv;
    int? ms;
    var sequence = 0;
    Uri resolve(String value) => _allowed(variant.url.resolve(value));
    for (final line in lines) {
      if (line.startsWith('#EXT-X-MEDIA-SEQUENCE:')) {
        sequence = int.parse(line.split(':').last);
        if (sequence < 0 || parts.isNotEmpty) throw HlsFailure.playlist;
      } else if (line.startsWith('#EXT-X-KEY:')) {
        final a = _attributes(line);
        if (a['METHOD'] == 'NONE') {
          key = null;
          iv = null;
        } else {
          if (a['METHOD'] != 'AES-128' || (a['KEYFORMAT'] ?? 'identity') != 'identity' || a['URI'] == null) {
            throw HlsFailure.encryption;
          }
          key = resolve(a['URI']!);
          iv = a['IV'];
          if (iv != null && !RegExp(r'^0[xX][\da-fA-F]{1,32}$').hasMatch(iv)) throw HlsFailure.encryption;
        }
      } else if (line.startsWith('#EXT-X-MAP:')) {
        final a = _attributes(line);
        if (key != null || init != null || parts.isNotEmpty || a.containsKey('BYTERANGE')) {
          throw HlsFailure.playlist;
        }
        init = resolve(a['URI']!);
      } else if (line.startsWith('#EXTINF:')) {
        if (ms != null) throw HlsFailure.playlist;
        ms = (double.parse(line.substring(8).split(',').first) * 1000).round();
        if (ms <= 0 || ms > 600000) throw HlsFailure.playlist;
      } else if (line.startsWith('#EXT-X-BYTERANGE') ||
          line == '#EXT-X-DISCONTINUITY' ||
          line == '#EXT-X-GAP' ||
          line == '#EXT-X-I-FRAMES-ONLY') {
        throw HlsFailure.playlist;
      } else if (!line.startsWith('#')) {
        if (ms == null || parts.length >= 20000) throw HlsFailure.playlist;
        parts.add((url: resolve(line), ms: ms, key: key, iv: iv));
        ms = null;
      }
    }
    if (parts.isEmpty || ms != null) throw HlsFailure.playlist;
    return HlsPlaylist(parts, sequence, init, variant.rate, variant.subtitles);
  }

  Future<Uint8List> initBytes(HlsPlaylist p) async {
    final data = await _read(p.init!, limit: 1024 * 1024);
    if (data.length < 12 || ascii.decode(data.sublist(4, 8), allowInvalid: true) != 'ftyp') {
      throw HlsFailure.corrupt;
    }
    return data;
  }

  Future<Uint8List> segment(HlsPlaylist p, int index) async {
    final part = p.parts[index];
    var bytes = await _read(part.url);
    if (part.key case final key?) {
      final pendingKey = _keys.putIfAbsent(key, () => _read(key, limit: 16));
      final Uint8List secret;
      try {
        secret = await pendingKey;
      } catch (_) {
        if (identical(_keys[key], pendingKey)) _keys.remove(key);
        rethrow;
      }
      if (secret.length != 16 || bytes.length % 16 != 0) throw HlsFailure.encryption;
      final hex = (part.iv?.substring(2) ?? (p.sequence + index).toRadixString(16)).padLeft(32, '0');
      final iv = Uint8List.fromList([
        for (var i = 0; i < 32; i += 2) int.parse(hex.substring(i, i + 2), radix: 16),
      ]);
      try {
        bytes = (await downloadTools.invokeMethod<Uint8List>('hlsDecrypt', {
          'key': secret,
          'iv': iv,
          'bytes': bytes,
        }))!;
      } catch (_) {
        throw HlsFailure.encryption;
      }
    }
    if (p.init == null) {
      hlsFormat(bytes);
    } else if (bytes.length < 12 ||
        !const {
          'styp',
          'sidx',
          'moof',
          'emsg',
          'prft',
        }.contains(ascii.decode(bytes.sublist(4, 8), allowInvalid: true))) {
      throw HlsFailure.corrupt;
    }
    return bytes;
  }

  Future<String> subtitles(Uri url) async {
    final data = utf8.decode(await _read(url, limit: 2 * 1024 * 1024));
    if (data.trimLeft().startsWith('WEBVTT') || data.contains('-->') || data.contains(RegExp(r'\[\d+:\d+'))) {
      return data;
    }
    final list = _parse((
      url: url,
      rate: 0,
      subtitles: null,
    ), const LineSplitter().convert(data).map((l) => l.trim()).where((l) => l.isNotEmpty).toList());
    final result = StringBuffer('WEBVTT\n\n');
    for (final part in list.parts) {
      if (part.key != null || result.length > 4 * 1024 * 1024) throw HlsFailure.playlist;
      final text = utf8.decode(await _read(part.url, limit: 512 * 1024));
      if (!text.startsWith('WEBVTT')) throw HlsFailure.playlist;
      result.writeln(text.replaceFirst(RegExp(r'^WEBVTT[^\n]*\n(?:X-TIMESTAMP-MAP[^\n]*\n)?'), '').trim());
      result.writeln();
    }
    return result.toString();
  }

  void close() {
    _client.close(force: true);
    _sessionHeaders.clear();
    for (final key in _keys.values) {
      key.then((data) => data.fillRange(0, data.length, 0)).ignore();
    }
    _keys.clear();
  }
}

String hlsFormat(List<int> bytes) {
  if (bytes.length >= 12) {
    if (bytes[0] == 0x47 && bytes.length > 188 && bytes[188] == 0x47) return 'mpegts';
    if (ascii.decode(bytes.sublist(4, 8), allowInvalid: true) == 'ftyp') return 'mov';
    var i = 0;
    if (bytes[0] == 73 && bytes[1] == 68 && bytes[2] == 51) {
      i = 10 + (bytes[6] << 21) + (bytes[7] << 14) + (bytes[8] << 7) + bytes[9];
    }
    if (i + 4 < bytes.length && bytes[i] == 255 && bytes[i + 1] & 0xe0 == 0xe0) {
      return bytes[i + 1] & 6 == 0 ? 'aac' : 'mp3';
    }
  }
  throw HlsFailure.corrupt;
}

/// Only local, explicitly demuxed bytes reach FFmpeg. Never pass it a
/// playlist, network authority, HTTP options or keys.
Future<void> packageHls(File input, File output, int durationMs, CancelToken cancel) async {
  final prefix = await input.open();
  final String format;
  try {
    format = hlsFormat(await prefix.read(65536));
  } finally {
    await prefix.close();
  }
  Future<void> run(List<String> args) async {
    if (cancel.isCancelled) throw HlsFailure.route;
    final done = Completer<bool>();
    final session = await FFmpegKit.executeWithArgumentsAsync([
      '-nostdin',
      '-v',
      'error',
      '-xerror',
      '-protocol_whitelist',
      'file',
      ...args,
    ], (s) async => done.complete(ReturnCode.isSuccess(await s.getReturnCode())));
    final ok = await Future.any([done.future, cancel.whenCancel.then((_) => false)]);
    if (!done.isCompleted) {
      await session.cancel();
      await done.future;
    }
    if (!ok) throw HlsFailure.corrupt;
  }

  await run([
    '-f',
    format,
    '-i',
    input.path,
    '-map',
    '0:a:0',
    '-map_metadata',
    '-1',
    '-c:a',
    'copy',
    '-f',
    'mp4',
    '-n',
    output.path,
  ]);
  final probe = await FFprobeKit.getMediaInformation(output.path);
  final seconds = double.tryParse(probe.getMediaInformation()?.getDuration() ?? '');
  checkHlsDuration(seconds, durationMs);
  await run(['-f', 'mov', '-i', output.path, '-map', '0:a:0', '-f', 'null', '-']);
}

void checkHlsDuration(double? seconds, int durationMs) {
  if (seconds == null ||
      !seconds.isFinite ||
      seconds <= 0 ||
      (seconds * 1000 - durationMs).abs() > min(2000, durationMs * .03 + 200)) {
    throw HlsFailure.corrupt;
  }
}

// Only interrupted windows need extra files. Bind each saved segment to
// its exact playlist and position, including when signed queries rotate.
File hlsSlot(File partial, int index) => File('${partial.path}.${index % 8}.downloading');

Future<Uint8List?> _savedPart(File slot, String identity) async {
  if (await FileSystemEntity.type(slot.path, followLinks: false) != FileSystemEntityType.file) return null;
  final size = await slot.length();
  if (size < 65 || size > 16 * 1024 * 1024 + 64) return null;
  final raw = await slot.readAsBytes();
  final data = Uint8List.sublistView(raw, 64);
  final expected = hlsDigest('$identity:${sha256.convert(data)}');
  return String.fromCharCodes(raw.take(64)) == expected ? data : null;
}

// A flushed checkpoint is the only committed prefix. On process death
// truncate any uncommitted tail before appending the next complete segment.
Future<void> transferHls({
  required HlsSession session,
  required HlsPlaylist media,
  required File partial,
  required int done,
  required int bytes,
  required String? signature,
  required Future<int?> Function() free,
  required Future<void> Function(HlsProgress) checkpoint,
  HlsSpeed mode = HlsSpeed.balanced,
}) async {
  session.check();
  if (done < 0 ||
      done > media.parts.length ||
      bytes < 0 ||
      (done > 0 && (media.signature != signature || bytes == 0))) {
    throw HlsFailure.changed;
  }
  var elapsed = media.parts.take(done).fold<int>(0, (sum, p) => sum + p.ms);
  Future<void> space() async {
    final available = await free();
    if (available == null || available < storageReserve + 2 * media.estimate(bytes, elapsed) - bytes) {
      throw HlsFailure.space;
    }
  }

  await space();
  final out = await partial.open(mode: FileMode.append);
  final window = HlsWindow(mode);
  final watch = Stopwatch()..start();
  var measuredBytes = 0, samples = 0, next = done;
  var stopped = false;
  final pending = <int, Future<({Uint8List? data, Object? error})>>{};
  String identity(int i) => '${media.signature}:$i';

  Future<({Uint8List? data, Object? error})> fetch(int i) async {
    try {
      // At most eight requests could have been ahead of this checkpoint.
      final cached = i - done < 8 ? await _savedPart(hlsSlot(partial, i), identity(i)) : null;
      if (cached != null) return (data: cached, error: null);
      for (var attempt = 0; ; attempt++) {
        session.check();
        final timer = Stopwatch()..start();
        try {
          final data = await session.segment(media, i);
          window.observe(timer.elapsedMilliseconds);
          measuredBytes += data.length;
          samples++;
          return (data: data, error: null);
        } on HlsFailure catch (e) {
          if (e == HlsFailure.corrupt) throw HlsFailure.segment;
          if (e != HlsFailure.network || attempt != 0 || stopped) rethrow;
          window.observe(timer.elapsedMilliseconds, failed: true);
          await Future.any([Future<void>.delayed(const Duration(milliseconds: 500)), session.cancel.whenCancel]);
          if (stopped) rethrow;
        }
      }
    } catch (e) {
      stopped = true;
      return (data: null, error: e);
    }
  }

  try {
    if (await out.length() < bytes) throw HlsFailure.corrupt;
    await out.truncate(bytes);
    await out.setPosition(bytes);
    if (done == 0 && media.init != null) await out.writeFrom(await session.initBytes(media));
    for (var i = done; i < media.parts.length; i++) {
      session.check();
      while (!stopped && next < media.parts.length && pending.length < window.size) {
        final index = next++;
        pending[index] = fetch(index);
      }
      final result = await pending[i]!;
      if (result.error case final error?) throw error;
      session.check();
      await out.writeFrom(result.data!);
      await out.flush();
      bytes = await out.position();
      elapsed += media.parts[i].ms;
      session.check();
      await checkpoint((
        done: i + 1,
        count: media.parts.length,
        bytes: bytes,
        estimate: media.estimate(bytes, elapsed),
        signature: media.signature,
        rate: samples >= 2 && watch.elapsedMilliseconds >= 1500
            ? (measuredBytes * 1000 / watch.elapsedMilliseconds).round()
            : null,
      ));
      pending.remove(i);
      if (i == done || i % 8 == 0 || i + 1 == media.parts.length) await space();
    }
  } finally {
    stopped = true;
    try {
      // Drain before the queue can rotate credentials, resume or delete.
      final results = await Future.wait(pending.values);
      for (final (offset, index) in pending.keys.indexed) {
        final data = results[offset].data;
        if (data == null) continue;
        final slot = hlsSlot(partial, index);
        if (await FileSystemEntity.isLink(slot.path)) throw HlsFailure.storage;
        final digest = hlsDigest('${identity(index)}:${sha256.convert(data)}');
        await slot.writeAsBytes(digest.codeUnits, flush: true);
        await slot.writeAsBytes(data, mode: FileMode.append, flush: true);
      }
    } finally {
      await out.close();
    }
  }
}
