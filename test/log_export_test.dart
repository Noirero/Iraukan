import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kikoeru_flutter/l10n/app_localizations.dart';
import 'package:kikoeru_flutter/src/screens/log_screen.dart';
import 'package:kikoeru_flutter/src/services/log_service.dart';

const _diagnostic = 'GET /api/media/stream 403 SocketException — 日本語 café 🎧';
const _markers = [
  'fixture-auth-730',
  'fixture-basic-731',
  'fixture-cookie-732',
  'fixture-other-cookie-733',
  'fixture-password-734',
  'fixture-query-735',
  'fixture-media-736',
  'fixture-access-737',
  'fixture-refresh-738',
  'fixture-api-739',
  'fixture-userinfo-740',
  'fixture-header-741',
  'fixture-tag-742',
  'fixture-folded-743',
  'fixture-url-tail-744',
  'fixture-escaped-745',
];

class _Picker extends FilePicker {
  _Picker(
    this.destination,
    this.documents, {
    this.cancel = false,
    this.fail = false,
    this.noStream = false,
  });

  final File destination;
  final Directory documents;
  final bool cancel;
  final bool fail;
  final bool noStream;
  Uint8List? submittedBytes;
  String? proposedName;
  int calls = 0;
  int androidCalls = 0;

  @override
  Future<String?> saveFile({
    String? dialogTitle,
    String? fileName,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Uint8List? bytes,
    bool lockParentWindow = false,
  }) async {
    calls++;
    submittedBytes = bytes;
    proposedName = fileName;
    final platform = defaultTargetPlatform;
    if (platform == TargetPlatform.android || platform == TargetPlatform.iOS) {
      if (bytes == null) throw ArgumentError('Mobile save requires bytes');
      if (platform == TargetPlatform.iOS) {
        // file_picker 8.3.7 stages a copy here even when the dialog is canceled.
        File('${documents.path}/$fileName').writeAsBytesSync(bytes);
      }
      if (!cancel && !fail && !noStream) destination.writeAsBytesSync(bytes);
    }
    if (fail) {
      throw PlatformException(code: 'write_failed', message: _markers[0]);
    }
    return cancel ? null : destination.path;
  }

  String saveAndroid(MethodCall call) {
    androidCalls++;
    expect(call.method, 'save');
    expect(call.arguments['mimeType'], 'text/plain');
    final bytes = call.arguments['bytes'] as Uint8List;
    submittedBytes = bytes;
    proposedName = call.arguments['fileName'] as String;
    if (cancel) return 'cancelled';
    if (fail || noStream) return 'failed';
    destination.writeAsBytesSync(bytes);
    return 'saved';
  }
}

void _seedLogs(LogService logs) {
  logs.info(_diagnostic, tag: '診断');
  logs.captureOutput('[legacy] Authorization: Bearer ${_markers[0]}');
  logs.debug('upstream Basic ${_markers[1]}');
  logs.error('Cookie: sid=${_markers[2]}; other=${_markers[3]}');
  logs.error('{"password": "${_markers[4]}"}');
  logs.warning('GET /search?token=${_markers[5]}&lang=ja HTTP 401');
  logs.debug(
    'GET https://example.invalid/media/${_markers[6]}.mp3?sig=link HTTP 206',
  );
  logs.debug('access_token=${_markers[7]}');
  logs.debug('refreshToken: ${_markers[8]}');
  logs.info('X-API-Key: ${_markers[9]}');
  logs.info('GET https://user:${_markers[10]}@example.invalid/work 200');
  logs.info('requestHeaders: {X-Custom-Session: ${_markers[11]}}');
  logs.debug('tag fixture', tag: 'Set-Cookie: sid=${_markers[12]}');
  logs.debug('Proxy-Authorization:\n   ${_markers[13]}');
  logs.debug('GET https://example.invalid/?token=broken value-${_markers[14]}');
  logs.debug(
    r'{\"client_secret\":\"'
    '${_markers[15]}'
    r'\"}',
  );
}

void _expectSafe(String text) {
  expect(
    _markers.any(text.contains),
    isFalse,
    reason: 'synthetic credential exported',
  );
  expect(
    text.contains(_diagnostic),
    isTrue,
    reason: 'Unicode diagnostic preserved',
  );
  expect(text.contains('[I] [診断]'), isTrue, reason: 'level and tag preserved');
}

const _androidSaver = MethodChannel(
  'com.meteor.kikoeruflutter/document_export',
);

Future<void> _openLogs(
  WidgetTester tester,
  _Picker picker, {
  Future<Object?> Function(MethodCall)? androidHandler,
}) async {
  FilePicker.platform = picker;
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    _androidSaver,
    androidHandler ?? (call) async => picker.saveAndroid(call),
  );
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('plugins.flutter.io/path_provider'),
    (_) async => picker.documents.path,
  );
  addTearDown(() {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      _androidSaver,
      null,
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
  });
  await tester.pumpWidget(
    const MaterialApp(
      locale: Locale('en'),
      localizationsDelegates: S.localizationsDelegates,
      supportedLocales: S.supportedLocales,
      home: LogScreen(),
    ),
  );
}

Future<void> _invoke(WidgetTester tester, [String action = 'export']) async {
  final menu = tester.widget<PopupMenuButton<String>>(
    find.byType(PopupMenuButton<String>),
  );
  await Function.apply(menu.onSelected!, [action]);
}

Future<void> _select(WidgetTester tester, [String action = 'export']) async {
  await tester.runAsync(() async {
    await _invoke(tester, action);
  });
  await tester.pumpAndSettle();
}

Finder _feedback(String text) => find.descendant(
  of: find.byType(SnackBar),
  matching: find.textContaining(text),
);

void main() {
  final logs = LogService.instance;
  late Directory root;
  late Directory documents;
  late File destination;
  setUp(() {
    logs.clear();
    _seedLogs(logs);
    root = Directory.systemTemp.createTempSync('log-export-test-');
    documents = Directory('${root.path}/documents')..createSync();
    destination = File('${root.path}/語彙 🎧 café.txt');
  });
  tearDown(() {
    logs.clear();
    root.deleteSync(recursive: true);
  });

  test(
    'log text export is always redacted, including legacy tags and URLs',
    () {
      _expectSafe(logs.exportAsText());
    },
  );

  test('direct file export reads back redacted Unicode as UTF-8', () async {
    expect(await logs.exportToFile(destination.path), destination.path);
    _expectSafe(utf8.decode(destination.readAsBytesSync()));
    expect(destination.existsSync(), isTrue);
  });

  test('direct file failure does not surface the attempted path', () async {
    final path = '${root.path}/missing/${_markers[0]}.txt';
    await expectLater(logs.exportToFile(path), throwsStateError);
    expect(File(path).existsSync(), isFalse);
  });

  testWidgets('bulk and single-entry clipboard transfers are both redacted', (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final copied = <String>[];
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add(call.arguments['text'] as String);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await _openLogs(tester, _Picker(destination, documents));
    await _select(tester, 'copy');
    await tester.longPress(
      find.textContaining('Authorization: Bearer', findRichText: true),
    );
    await tester.pumpAndSettle();
    expect(copied, hasLength(2));
    _expectSafe(copied.first);
    expect(copied.last.contains(_markers[0]), isFalse);
    expect(copied.last.contains('[legacy]'), isTrue);
  });

  for (final target in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets(
      '$target sends exactly the safe UTF-8 bytes to the picker',
      (tester) async {
        final picker = _Picker(destination, documents);
        await _openLogs(tester, picker);
        await _select(tester);
        expect(picker.androidCalls, target == TargetPlatform.android ? 1 : 0);
        expect(picker.calls, target == TargetPlatform.iOS ? 1 : 0);
        expect(
          picker.submittedBytes,
          isNotNull,
          reason: 'required mobile byte payload',
        );
        expect(_markers.any(picker.proposedName!.contains), isFalse);
        expect(picker.proposedName!.endsWith('.txt'), isTrue);
        expect(destination.existsSync(), isTrue);
        final written = destination.readAsBytesSync();
        expect(listEquals(written, picker.submittedBytes), isTrue);
        _expectSafe(utf8.decode(written));
        expect(_feedback('Saved successfully'), findsOneWidget);
        expect(_feedback(destination.path), findsNothing);
      },
      variant: TargetPlatformVariant({target}),
    );

    testWidgets(
      '$target cancellation leaves no export or staging file',
      (tester) async {
        final picker = _Picker(destination, documents, cancel: true);
        await _openLogs(tester, picker);
        await _select(tester);
        expect(picker.androidCalls, target == TargetPlatform.android ? 1 : 0);
        expect(
          picker.submittedBytes,
          isNotNull,
          reason: 'picker must be able to open',
        );
        expect(destination.existsSync(), isFalse);
        expect(documents.listSync().isEmpty, isTrue);
        expect(find.byType(SnackBar), findsNothing);
      },
      variant: TargetPlatformVariant({target}),
    );
  }

  testWidgets(
    'Android provider with no stream reports failure, never success',
    (tester) async {
      final picker = _Picker(destination, documents, noStream: true);
      await _openLogs(tester, picker);
      await _select(tester);
      expect(_feedback('Export failed'), findsOneWidget);
      expect(_feedback('Saved successfully'), findsNothing);
      expect(destination.existsSync(), isFalse);
      expect(picker.calls, 0);
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'Android result after leaving logs is ignored by the screen',
    (tester) async {
      final result = Completer<String>();
      final picker = _Picker(destination, documents);
      var requested = 0;
      await _openLogs(
        tester,
        picker,
        androidHandler: (_) {
          requested++;
          return result.future;
        },
      );
      final pending = _invoke(tester);
      await _invoke(tester);
      expect(requested, 1);
      await tester.pumpWidget(const SizedBox());
      result.complete('saved');
      await pending;
      expect(tester.takeException(), isNull);
      expect(find.byType(SnackBar), findsNothing);
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'desktop writes UTF-8 to the selected Unicode filename',
    (tester) async {
      final picker = _Picker(destination, documents);
      await _openLogs(tester, picker);
      await _select(tester);
      expect(
        picker.submittedBytes,
        isNull,
        reason: 'desktop picker returns a path',
      );
      expect(destination.existsSync(), isTrue);
      _expectSafe(utf8.decode(destination.readAsBytesSync()));
      expect(_feedback('Saved successfully'), findsOneWidget);
      expect(_feedback(destination.path), findsNothing);
    },
    variant: const TargetPlatformVariant({TargetPlatform.linux}),
  );

  testWidgets(
    'desktop cancellation never writes and shows no success',
    (tester) async {
      await _openLogs(tester, _Picker(destination, documents, cancel: true));
      await _select(tester);
      expect(destination.existsSync(), isFalse);
      expect(find.byType(SnackBar), findsNothing);
    },
    variant: const TargetPlatformVariant({TargetPlatform.linux}),
  );

  testWidgets(
    'native write failure stays generic and cleans staged export',
    (tester) async {
      await _openLogs(tester, _Picker(destination, documents, fail: true));
      await _select(tester);
      expect(_feedback('Export failed'), findsOneWidget);
      expect(_feedback(_markers[0]), findsNothing);
      expect(destination.existsSync(), isFalse);
      expect(documents.listSync().isEmpty, isTrue);
    },
    variant: const TargetPlatformVariant({TargetPlatform.iOS}),
  );

  testWidgets(
    'desktop write failure does not show the path or fall back',
    (tester) async {
      final unwritable = File('${root.path}/no-directory/${_markers[0]}.txt');
      await _openLogs(tester, _Picker(unwritable, documents));
      await _select(tester);
      expect(_feedback('Export failed'), findsOneWidget);
      expect(_feedback(_markers[0]), findsNothing);
      expect(unwritable.existsSync(), isFalse);
      expect(documents.listSync().isEmpty, isTrue);
    },
    variant: const TargetPlatformVariant({TargetPlatform.linux}),
  );
}
