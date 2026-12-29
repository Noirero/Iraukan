import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kikoeru_flutter/l10n/app_localizations.dart';
import 'package:kikoeru_flutter/src/screens/about_screen.dart';
import 'package:kikoeru_flutter/src/services/hiraukan_update.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  for (final beta in [true, false]) {
    final product = beta ? 'Hiraukan Beta' : 'Hiraukan';
    final language = beta ? 'id' : 'en';
    testWidgets(
      '$product shows its identity and ignores legacy update offers',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          'last_checked_version': '99.9.9',
          'last_check_time': DateTime.now().millisecondsSinceEpoch,
        });
        final version = beta ? '3.8.2-beta' : '3.8.2';
        PackageInfo.setMockInitialValues(
          appName: product,
          packageName: beta
              ? 'com.noirero.hiraukan.beta'
              : 'com.noirero.hiraukan',
          version: version,
          buildNumber: '123',
          buildSignature: '',
        );
        const launcher = MethodChannel('plugins.flutter.io/url_launcher');
        final messenger = tester.binding.defaultBinaryMessenger;
        rootBundle.evict('LICENSE');
        messenger.setMockMessageHandler('flutter/assets', (key) async {
          if (const StringCodec().decodeMessage(key) != 'LICENSE') return null;
          return ByteData.sublistView(File('LICENSE').readAsBytesSync());
        });
        final opened = <String>[];
        messenger.setMockMethodCallHandler(launcher, (call) async {
          opened.add(call.arguments['url'] as String);
          return true;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(launcher, null));
        var checks = 0;
        await tester.pumpWidget(
          MaterialApp(
            locale: Locale(language),
            localizationsDelegates: S.localizationsDelegates,
            supportedLocales: S.supportedLocales,
            home: AboutScreen(
              check: () async {
                checks++;
                return (status: UpdateStatus.noRelease, version: null);
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text(product), findsOneWidget);
        expect(find.textContaining('$version (123)'), findsOneWidget);
        expect(find.text('https://github.com/Noirero/Iraukan'), findsOneWidget);
        expect(
          find.text('KikoFlu / Kikoeru-Flutter · Meteor-Sage'),
          findsOneWidget,
        );

        expect(checks, 0);
        await tester.tap(
          find.text(beta ? 'Periksa Pembaruan' : 'Check for Updates'),
        );
        await tester.pumpAndSettle();
        expect(checks, 1);
        expect(
          find.text(
            beta
                ? 'Belum ada rilis Hiraukan Beta.'
                : 'No Hiraukan releases yet.',
          ),
          findsOneWidget,
        );
        expect(find.textContaining('99.9.9'), findsNothing);
        expect(opened, isEmpty);
        await tester.tap(find.text('https://github.com/Noirero/Iraukan'));
        await tester.pump();
        await tester.tap(find.text('KikoFlu / Kikoeru-Flutter · Meteor-Sage'));
        await tester.pump();
        expect(opened, [
          'https://github.com/Noirero/Iraukan',
          'https://github.com/Meteor-Sage/Kikoeru-Flutter',
        ]);
      },
    );
  }
}
