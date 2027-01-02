import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:kikoeru_flutter/l10n/app_localizations.dart';
import 'package:kikoeru_flutter/src/providers/proxy_provider.dart';
import 'package:kikoeru_flutter/src/screens/login_screen.dart';
import 'package:kikoeru_flutter/src/screens/preferences_screen.dart';
import 'package:kikoeru_flutter/src/screens/settings_hub_screen.dart';
import 'package:kikoeru_flutter/src/providers/settings_provider.dart';
import 'package:kikoeru_flutter/src/services/proxy_config.dart';
import 'package:kikoeru_flutter/src/services/storage_service.dart';
import 'package:kikoeru_flutter/src/services/vpn_controller.dart';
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
    expect(find.text('Network proxy'), findsOneWidget);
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
      find.text('Network proxy'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(find.text('System proxy'), findsOneWidget);
    expect(find.text('Proxy address'), findsNothing);

    await tester.tap(find.text('Network proxy').first);
    await tester.pumpAndSettle();
    expect(find.byType(ResponsiveDialog), findsOneWidget);
    expect(find.textContaining('Configures supported HTTP connections.'), findsOneWidget);
    expect(find.text('Manual proxy'), findsOneWidget);

    await tester.tap(find.text('Manual proxy'));
    await tester.pumpAndSettle();
    expect(find.text('Proxy address'), findsOneWidget);
    expect(ProxyConfig.mode, ProxyMode.manual);

    await tester.tap(find.text('Direct'));
    await tester.pumpAndSettle();
    expect(find.text('Proxy address'), findsNothing);
    expect(ProxyConfig.mode, ProxyMode.direct);

    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    expect(find.byType(ResponsiveDialog), findsNothing);
  });

  test('invalid saved manual settings block public requests until repaired', () async {
    final uri = Uri.parse('https://public.test/');
    for (final fields in [
      {'proxy_mode': 'manual', 'proxy_address': ''},
      {'proxy_mode': 'manual', 'proxy_address': 'missing-port'},
      {'proxy_enabled': true, 'proxy_address': ''},
    ]) {
      SharedPreferences.setMockInitialValues(fields);
      await ProxyConfig.init();
      expect(ProxyConfig.mode, ProxyMode.manual);
      expect(() => ProxyConfig.findProxyFor(uri), throwsA(isA<SocketException>()));
    }
    final notifier = ProxySettingsNotifier();
    addTearDown(notifier.dispose);
    expect(await notifier.setMode(ProxyMode.manual), isFalse);
    expect(await notifier.setAddress('HTTP://proxy.test:8080'), isTrue);
    for (final invalid in [' ', 'a..b:80', 'host:0x10', '[host]:80', 'user:dummy@host:80']) {
      expect(await notifier.setAddress(invalid), isFalse);
      await ProxyConfig.saveMode(ProxyMode.manual, invalid);
      expect(ProxyConfig.findProxyFor(uri), 'PROXY proxy.test:8080');
    }
    await ProxyConfig.init();
    expect(ProxyConfig.findProxyFor(uri), 'PROXY proxy.test:8080');
    expect(await notifier.setMode(ProxyMode.direct), isTrue);
    expect(ProxyConfig.findProxyFor(uri), 'DIRECT');
    expect(await notifier.setMode(ProxyMode.system), isTrue);
    expect(ProxyConfig.mode, ProxyMode.system);
  });

  test('VPN intent locks both mode and address including after failure', () async {
    final vpn = VpnController.instance;
    final before = vpn.phase;
    addTearDown(() => vpn.phase = before);
    ProxyConfig.mode = ProxyMode.direct;
    final notifier = ProxySettingsNotifier();
    addTearDown(notifier.dispose);
    for (final phase in [VpnPhase.connecting, VpnPhase.connected, VpnPhase.failed]) {
      vpn.phase = phase;
      expect(await notifier.setMode(ProxyMode.manual), isFalse);
      expect(await notifier.setMode(ProxyMode.system), isFalse);
      expect(await notifier.setAddress('new.test:80'), isFalse);
      expect(ProxyConfig.mode, ProxyMode.direct);
      expect(ProxyConfig.address, '127.0.0.1:7890');
    }
    expect((await SharedPreferences.getInstance()).containsKey('proxy_mode'), isFalse);
  });

  for (final login in [false, true]) {
    testWidgets('manual proxy draft only applies with a valid address (login: $login)', (tester) async {
      ProxyConfig.address = '';
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1400, 900);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      if (login) {
        await tester.pumpWidget(const ProviderScope(child: MaterialApp(
          locale: Locale('id'),
          localizationsDelegates: S.localizationsDelegates,
          supportedLocales: S.supportedLocales,
          home: LoginScreen(isAddingAccount: true),
        )));
      } else {
        await tester.pumpWidget(_testApp());
      }
      await tester.pumpAndSettle();
      final screen = tester.element(find.byType(login ? LoginScreen : SettingsHubScreen));
      final s = S.of(screen);
      final open = find.text(login ? s.loginAdvancedSettings : 'Network proxy');
      if (!login) {
        await tester.scrollUntilVisible(open, 250, scrollable: find.byType(Scrollable).first);
      }
      await tester.tap(open);
      await tester.pumpAndSettle();
      final manual = find.text(s.proxyModeManual);
      await tester.ensureVisible(manual);
      await tester.tap(manual);
      await tester.pumpAndSettle();
      final field = find.byWidgetPredicate((w) => w is TextField && w.decoration?.labelText == s.proxyAddress);
      final prefs = await SharedPreferences.getInstance();
      for (final input in ['', 'bad', 'user:dummy@proxy.test:80']) {
        await tester.enterText(field, input);
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        expect(find.text(incompleteProxyNotice(screen)), findsOneWidget);
        expect(ProxyConfig.mode, ProxyMode.system);
        expect(prefs.containsKey('proxy_mode'), isFalse);
        expect(prefs.containsKey('proxy_address'), isFalse);
      }
      await tester.enterText(field, 'http://proxy.test:8080');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.text(incompleteProxyNotice(screen)), findsNothing);
      expect(prefs.getString('proxy_mode'), 'manual');
      expect(prefs.getString('proxy_address'), 'proxy.test:8080');
      expect(ProxyConfig.findProxyFor(Uri.parse('https://public.test')), 'PROXY proxy.test:8080');
    });
  }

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
