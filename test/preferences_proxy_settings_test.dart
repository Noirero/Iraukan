import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:kikoeru_flutter/l10n/app_localizations.dart';
import 'package:kikoeru_flutter/src/screens/preferences_screen.dart';
import 'package:kikoeru_flutter/src/screens/settings_hub_screen.dart';
import 'package:kikoeru_flutter/src/providers/settings_provider.dart';
import 'package:kikoeru_flutter/src/services/proxy_config.dart';
import 'package:kikoeru_flutter/src/services/storage_service.dart';
import 'package:kikoeru_flutter/src/widgets/responsive_dialog.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _testApp({TargetPlatform platform = TargetPlatform.android, bool audio = false}) {
  return ProviderScope(
    child: MaterialApp(
      locale: const Locale('en'),
      theme: ThemeData(platform: platform),
      localizationsDelegates: S.localizationsDelegates,
      supportedLocales: S.supportedLocales,
      home: audio ? const AdvancedAudioScreen() : const SettingsHubScreen(),
    ),
  );
}

void main() {
  late Directory root;
  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('preferences-');
    Hive.init(root.path);
  });
  tearDownAll(() async {
    await Hive.close();
    await root.delete(recursive: true);
  });
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await StorageService.init();
    ProxyConfig.mode = ProxyMode.system;
    ProxyConfig.address = '127.0.0.1:7890';
  });

  testWidgets('Android network preferences open Hiraukan VPN next to Proxy', (tester) async {
    await tester.pumpWidget(_testApp());
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Hiraukan VPN'), 300, scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Proxy'), findsOneWidget);
    await tester.tap(find.text('Hiraukan VPN'));
    await tester.pumpAndSettle();
    expect(find.text('Import config file (.conf)'), findsOneWidget);
    expect(find.text('Switch proxy to Direct'), findsOneWidget);
  });

  testWidgets('proxy settings open as one dialog with manual address field', (
    tester,
  ) async {
    await tester.pumpWidget(_testApp());
    await tester.pump();

    await tester.scrollUntilVisible(
      find.text('Proxy'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(find.text('System proxy'), findsOneWidget);
    expect(find.text('Proxy address'), findsNothing);

    await tester.tap(find.text('Proxy').first);
    await tester.pumpAndSettle();
    expect(find.byType(ResponsiveDialog), findsOneWidget);
    expect(find.text('Manual proxy'), findsOneWidget);

    await tester.tap(find.text('Manual proxy'));
    await tester.pumpAndSettle();
    expect(find.text('Proxy address'), findsOneWidget);

    await tester.tap(find.text('Direct'));
    await tester.pumpAndSettle();
    expect(find.text('Proxy address'), findsNothing);

    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    expect(find.byType(ResponsiveDialog), findsNothing);
  });

  testWidgets('preload custom threshold uses an inline editor', (tester) async {
    SharedPreferences.setMockInitialValues({
      'preload_next_mode': 'seconds10',
      'preload_next_custom_seconds': 45,
    });

    await tester.pumpWidget(_testApp());
    await tester.pumpAndSettle();
    final preloadTile = find.text('Preload Next Track');
    await tester.scrollUntilVisible(preloadTile, 250, scrollable: find.byType(Scrollable).first);
    await tester.pump();
    await tester.tap(preloadTile);
    await tester.pumpAndSettle();

    expect(find.byType(ResponsiveDialog), findsOneWidget);
    await tester.tap(find.text('Custom'));
    await tester.pumpAndSettle();
    expect(find.text('Custom Preload Threshold'), findsOneWidget);
    final input = find.descendant(of: find.byType(ResponsiveDialog), matching: find.byType(TextField));
    expect(input, findsOneWidget);

    await tester.enterText(input, '60');
    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('preload_next_mode'), 'custom');
    expect(prefs.getInt('preload_next_custom_seconds'), 60);
  });

  testWidgets('translated lyrics auto-save switch toggles and persists', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'translation_source': 'google'});
    await tester.pumpWidget(_testApp());
    await tester.pumpAndSettle();

    final tile = find.widgetWithText(
      SwitchListTile,
      'Automatically save translated lyrics',
    );
    await tester.scrollUntilVisible(tile, 250, scrollable: find.byType(Scrollable).first);
    await tester.pump();

    expect(tester.widget<SwitchListTile>(tile).value, isTrue);
    await tester.tap(tile);
    await tester.pump();

    expect(tester.widget<SwitchListTile>(tile).value, isFalse);
    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getBool(AutoSaveTranslatedLyricsNotifier.preferenceKey),
      isFalse,
    );
  });

  testWidgets('audio gain and haptics omit restore defaults actions', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({
      'audio_haptics_enabled': true,
      'audio_haptics_intensity': 0.4,
    });

    await tester.pumpWidget(_testApp(audio: true));
    await tester.pump();
    await tester.scrollUntilVisible(
      find.text('Audio Haptics (Beta)'),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump();

    expect(find.text('Global Audio Gain'), findsOneWidget);
    expect(find.byTooltip('Restore Default Settings'), findsNothing);
    expect(
      find.descendant(
        of: find.ancestor(
          of: find.text('Audio Haptics (Beta)'),
          matching: find.byType(ListTile),
        ),
        matching: find.byType(Switch),
      ),
      findsOneWidget,
    );
  });

  testWidgets('global audio gain updates immediately and persists', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(_testApp(audio: true));
    await tester.pump();
    await tester.scrollUntilVisible(
      find.text('Global Audio Gain'),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump();

    final gainSlider = tester.widget<Slider>(find.byType(Slider).first);
    gainSlider.onChanged!(6);
    await tester.pump();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(AdvancedAudioScreen)),
    );
    expect(container.read(audioGainSettingsProvider).decibels, 6);
    expect(find.text('+6 dB'), findsOneWidget);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getDouble(AudioGainSettingsNotifier.preferenceKey), 6);
  });

  testWidgets('audio passthrough disables global gain adjustment', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({'audio_passthrough_enabled': true});

    await tester.pumpWidget(_testApp(audio: true));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Global Audio Gain'),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump();

    expect(
      find.text('Unavailable while audio passthrough is on'),
      findsOneWidget,
    );
    expect(tester.widget<Slider>(find.byType(Slider).first).onChanged, isNull);
  });

  testWidgets('iOS exposes attenuation without unsupported positive gain', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(_testApp(platform: TargetPlatform.iOS, audio: true));
    await tester.pump();
    await tester.scrollUntilVisible(
      find.text('Global Audio Gain'),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump();

    expect(
      find.text('Reduce all audio; 0 dB keeps the original level'),
      findsOneWidget,
    );
    final gainSlider = tester.widget<Slider>(find.byType(Slider).first);
    expect(gainSlider.min, -12);
    expect(gainSlider.max, 0);

    gainSlider.onChanged!(-6);
    await tester.pump();
    expect(find.text('-6 dB'), findsOneWidget);
  });
}
