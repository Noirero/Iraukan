import 'package:flutter/services.dart';

enum AndroidDocumentResult { saved, cancelled, failed }

const _channel = MethodChannel('com.meteor.kikoeruflutter/document_export');

Future<AndroidDocumentResult> exportAndroidDocument({
  required String fileName,
  required String mimeType,
  required Uint8List bytes,
}) async {
  try {
    final result = await _channel.invokeMethod<String>('save', {
      'fileName': fileName,
      'mimeType': mimeType,
      'bytes': bytes,
    });
    return switch (result) {
      'saved' => AndroidDocumentResult.saved,
      'cancelled' => AndroidDocumentResult.cancelled,
      _ => AndroidDocumentResult.failed,
    };
  } catch (_) {
    return AndroidDocumentResult.failed;
  }
}
