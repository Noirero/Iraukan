import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// A download is identified by its public resource, never its row or title.
/// Keep unknown query fields: they may select different files at one path.
class EroVoiceFile {
  static const audio = {'mp3', 'wav', 'flac', 'm4a', 'aac', 'ogg', 'opus'};
  static const archives = {'zip', 'rar', '7z'};
  static const images = {'jpg', 'jpeg', 'png', 'webp', 'gif', 'bmp'};
  static const texts = {'txt', 'md', 'lrc', 'srt', 'vtt'};

  static bool resource(String path) {
    if (path.length > 1024 || RegExp(r'[\\:\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]').hasMatch(path)) {
      return false;
    }
    final parts = path.split('/');
    if (parts.length > 32 || parts.any((s) => s.trim().isEmpty || s == '.' || s == '..')) return false;
    final ext = extension(parts.last);
    return parts.last.contains('.') && (audio.contains(ext) || images.contains(ext) || texts.contains(ext));
  }

  static bool accountHost(String host) =>
      RegExp(r'(^|\.)asmr(\.one|-[123]00\.com)$').hasMatch(host);

  static String extension(String name) => name.split('.').last.toLowerCase();

  static bool supportedName(String name) =>
      name.contains('.') &&
      !name.startsWith('.') &&
      !RegExp(r'[/\\?#&=\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]').hasMatch(name) &&
      (audio.contains(extension(name)) || archives.contains(extension(name)));

  // Only public HTTPS host names. Never treat a page link or a local
  // service as a file host, including on a subsequent Dio redirect.
  static bool fileHost(Uri uri) {
    final host = uri.host;
    return uri.scheme == 'https' && !uri.hasPort && uri.userInfo.isEmpty &&
        RegExp(r'^(?:[a-z0-9-]+\.)+[a-z][a-z0-9-]+$').hasMatch(host) &&
        !host.endsWith('.local') && !host.endsWith('.localhost') &&
        !const {'ouo.io', 'ouo.press'}.contains(host) && !accountHost(host);
  }

  static String key(Uri uri) {
    const temporary = {
      'signature',
      'sig',
      'expires',
      'expiry',
      'x-amz-signature',
      'x-amz-date',
      'x-amz-expires',
      'x-amz-credential',
      'x-amz-security-token',
    };
    final query = uri.query
        .split('&')
        .where((field) {
          return !temporary.contains(field.split('=').first.toLowerCase());
        })
        .join('&');
    final base = uri.removeFragment().toString().split('?').first;
    return sha256.convert(utf8.encode(query.isEmpty ? base : '$base?$query')).toString();
  }

  // File hosts sometimes serve a login page or playlist as octet-stream.
  // Check the format on disk, including restored tasks, before offering Play.
  static Future<bool> valid(File file, String name, {
    int? expectedBytes, bool incoming = false, bool localResource = false,
  }) async {
    try {
      final handle = await file.open();
      try {
        final length = await handle.length();
        if (expectedBytes != null && expectedBytes > 0 && length != expectedBytes) return false;
        var bytes = await handle.read(512);
        final ext = extension(name);
        if (localResource && texts.contains(ext)) {
          if (length == 0 || length > 2 * 1024 * 1024 || bytes.contains(0)) return false;
          try {
            if (incoming) utf8.decode(await file.readAsBytes());
            return true;
          } on FormatException {
            return false;
          }
        }
        if (bytes.length < 12) return false;
        final header = latin1.decode(bytes);
        if (localResource && images.contains(ext)) {
          if (length > 16 * 1024 * 1024) return false;
          return switch (ext) {
            'png' => header.startsWith('\x89PNG\r\n\x1a\n') && header.startsWith('IHDR', 12),
            'jpg' || 'jpeg' => header.startsWith('\xff\xd8\xff'),
            'gif' => header.startsWith('GIF87a') || header.startsWith('GIF89a'),
            'bmp' => header.startsWith('BM'),
            'webp' => header.startsWith('RIFF') && header.startsWith('WEBP', 8),
            _ => false,
          };
        }
        if (incoming && extension(name) == 'zip') {
          // A local header alone also matches truncated transfers. Require
          // the central directory and its end record without inflating data.
          if (!header.startsWith('PK\x03\x04') || length < 98) return false;
          final start = length > 65557 ? length - 65557 : 0;
          await handle.setPosition(start);
          final tail = await handle.read(length - start);
          final end = latin1.decode(tail).lastIndexOf('PK\x05\x06');
          if (end < 0 || end + 22 > tail.length) return false;
          final record = ByteData.sublistView(tail, end);
          final directory = record.getUint32(16, Endian.little);
          if (end + 22 + record.getUint16(20, Endian.little) != tail.length ||
              record.getUint16(10, Endian.little) == 0 ||
              directory + record.getUint32(12, Endian.little) > start + end) {
            return false;
          }
          await handle.setPosition(directory);
          return latin1.decode(await handle.read(4)) == 'PK\x01\x02';
        }
        if (extension(name) == 'mp3' && header.startsWith('ID3')) {
          // A tag alone is not an audio frame. ID3v2 encodes its length in
          // four seven-bit bytes, excluding the ten-byte header.
          if (bytes[3] < 2 || bytes[3] > 4 || bytes.sublist(6, 10).any((v) => v > 127)) {
            return false;
          }
          final size = bytes.sublist(6, 10).fold<int>(0, (n, b) => (n << 7) | b);
          await handle.setPosition(10 + size + (bytes[3] == 4 && bytes[5] & 16 != 0 ? 10 : 0));
          // Some encoders leave zero padding *outside* the declared tag.
          // Only tolerate that after native decoding confirmed an audio track.
          bytes = await handle.read(localResource ? 65536 : 128);
          if (localResource) {
            final frame = bytes.indexWhere((b) => b != 0);
            if (frame > 0) bytes = Uint8List.sublistView(bytes, frame);
          }
        }
        return switch (extension(name)) {
          'zip' => header.startsWith('PK\x03\x04') && length >= 30,
          'rar' => (header.startsWith('Rar!\x1a\x07\x00') && length >= 20 && bytes[9] == 0x73) ||
              (header.startsWith('Rar!\x1a\x07\x01\x00') && length >= 20),
          '7z' => header.startsWith('7z\xbc\xaf\x27\x1c'),
          'mp3' =>
            bytes.length >= 24 &&
                bytes[0] == 255 &&
                bytes[1] & 0xe6 == 0xe2 &&
                bytes[1] & 0x18 != 0x08 &&
                bytes[2] & 0xf0 != 0xf0 &&
                bytes[2] & 12 != 12,
          'flac' =>
            header.startsWith('fLaC') &&
                length > 42 &&
                bytes[4] & 0x7f == 0 &&
                bytes[5] == 0 &&
                bytes[6] == 0 &&
                bytes[7] == 34,
          'wav' =>
            header.startsWith('RIFF') &&
                header.startsWith('WAVE', 8) &&
                header.contains('fmt ') &&
                length > 44,
          // The first four bytes are the big-endian length of the ftyp box.
          'm4a' =>
            header.startsWith('ftyp', 4) &&
                ByteData.sublistView(bytes).getUint32(0) >= 16 &&
                ByteData.sublistView(bytes).getUint32(0) <= length - 8,
          'aac' => bytes[0] == 255 && bytes[1] & 0xf6 == 0xf0,
          'ogg' || 'opus' =>
            header.startsWith('OggS') &&
                (header.contains('OpusHead') ||
                    header.contains('vorbis') ||
                    header.contains('FLAC')),
          _ => false,
        };
      } finally {
        await handle.close();
      }
    } on FileSystemException {
      return false;
    }
  }
}
