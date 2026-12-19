import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// A download is identified by its public resource, never its row or title.
/// Keep unknown query fields: they may select different files at one path.
class EroVoiceFile {
  static const audio = {'mp3', 'wav', 'flac', 'm4a', 'aac', 'ogg', 'opus'};
  static const archives = {'zip', 'rar', '7z'};

  static String extension(String name) => name.split('.').last.toLowerCase();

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
  static Future<bool> valid(File file, String name, {int? expectedBytes}) async {
    try {
      final handle = await file.open();
      try {
        final length = await handle.length();
        if (expectedBytes != null && expectedBytes > 0 && length != expectedBytes) return false;
        var bytes = await handle.read(512);
        if (bytes.length < 12) return false;
        final header = latin1.decode(bytes);
        if (extension(name) == 'mp3' && header.startsWith('ID3')) {
          // A tag alone is not an audio frame. ID3v2 encodes its length in
          // four seven-bit bytes, excluding the ten-byte header.
          if (bytes[3] < 2 || bytes[3] > 4 || bytes.sublist(6, 10).any((v) => v > 127)) {
            return false;
          }
          final size = bytes.sublist(6, 10).fold<int>(0, (n, b) => (n << 7) | b);
          await handle.setPosition(10 + size + (bytes[3] == 4 && bytes[5] & 16 != 0 ? 10 : 0));
          bytes = await handle.read(128);
        }
        return switch (extension(name)) {
          'zip' => header.startsWith('PK\x03\x04') && length >= 30,
          'rar' => header.startsWith('Rar!\x1a\x07'),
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
