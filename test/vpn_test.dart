import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:kikoeru_flutter/l10n/app_localizations.dart';
import 'package:kikoeru_flutter/src/screens/vpn_screen.dart';
import 'package:kikoeru_flutter/src/services/app_lock_service.dart';
import 'package:kikoeru_flutter/src/services/log_service.dart';
import 'package:kikoeru_flutter/src/services/portable_backup_sanitizer.dart';
import 'package:kikoeru_flutter/src/services/proxy_config.dart';
import 'package:kikoeru_flutter/src/services/storage_service.dart';
import 'package:kikoeru_flutter/src/services/vpn_controller.dart';
import 'package:kikoeru_flutter/src/services/vpn_route.dart';
import 'package:kikoeru_flutter/src/widgets/app_lock_gate.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Real extends HttpOverrides {}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  const channel = VpnController.channel;
  final vpn = VpnController.instance;
  late Map<String, String> labels;
  late List<String> calls;
  late String phase, selected;
  Completer<void>? permission;

  Map<String, Object> state() => {
    'state': phase,
    'selected': selected,
    'profiles': labels,
    if (phase == 'failed') 'reason': 'permission',
    if (phase == 'connected') ...{
      'ip': '192.0.2.44',
      'country': 'JP',
      'checked': DateTime.now().millisecondsSinceEpoch,
    },
  };

  setUp(() async {
    labels = {'a': 'Tokyo', 'b': 'Paris'};
    calls = [];
    phase = 'off';
    selected = 'a';
    permission = null;
    ProxyConfig.mode = ProxyMode.direct;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'connect':
          expect(VpnRoute.blocked, isTrue);
          selected = call.arguments['id'];
          await permission?.future;
        case 'off':
          expect(VpnRoute.blocked, isTrue);
          phase = 'off';
        case 'rename':
          labels[call.arguments['id']] = call.arguments['name'];
        case 'delete':
          labels.remove(call.arguments['id']);
          selected = labels.keys.firstOrNull ?? '';
        case 'file':
        case 'paste':
          expect((call.arguments as Map).keys, ['name']);
          throw PlatformException(code: 'format', message: 'dummy-sensitive-data');
      }
      return state();
    });
    await vpn.initialize();
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    ProxyConfig.mode = ProxyMode.system;
    VpnRoute.blocked = false;
  });

  test('permission denial and interrupted startup remain blocked until explicit off', () async {
    phase = 'failed';
    await vpn.run('connect', id: 'a');
    expect(vpn.reason, 'permission');
    expect(VpnRoute.blocked, isTrue);
    await vpn.initialize();
    expect(vpn.phase, VpnPhase.failed);
    phase = 'off';
    await vpn.refresh();
    expect(VpnRoute.blocked, isTrue);
    await vpn.run('off');
    expect(VpnRoute.blocked, isFalse);
  });

  test('Android revocation clears the switch, IP and old route without a settings visit', () async {
    phase = 'connected';
    await vpn.run('connect', id: 'a');
    expect(vpn.wanted, isTrue);
    phase = 'off';
    await messenger.handlePlatformMessage(channel.name, channel.codec.encodeMethodCall(
      MethodCall('changed', {...state(), 'revoked': true}),
    ), null);
    expect(vpn.phase, VpnPhase.off);
    expect(vpn.wanted, isFalse);
    expect(vpn.ip, isNull);
    expect(VpnRoute.blocked, isFalse);
    expect(calls, isNot(contains('off')));
    await messenger.handlePlatformMessage(channel.name, channel.codec.encodeMethodCall(
      MethodCall('changed', {...state(), 'revoked': true}),
    ), null);
    expect(vpn.phase, VpnPhase.off);
  });

  test('no connection before IP proof, no stale IP on loss, one switch at a time', () async {
    phase = 'connected';
    permission = Completer<void>();
    final connect = vpn.run('connect', id: 'a');
    expect(vpn.phase, VpnPhase.connecting);
    expect(VpnRoute.blocked, isTrue);
    await vpn.run('connect', id: 'b');
    permission!.complete();
    await connect;
    expect(vpn.phase, VpnPhase.connected);
    expect(vpn.selected, 'a');
    expect(vpn.country, 'JP');
    await vpn.run('connect', id: 'b');
    expect(vpn.selected, 'b');
    await vpn.run('delete', id: 'b');
    expect(vpn.problem, 'active');
    expect(calls, isNot(contains('delete')));
    phase = 'failed';
    await vpn.run('check');
    expect(vpn.ip, isNull);
    expect(vpn.checked, isNull);
    expect(VpnRoute.blocked, isTrue);
  });

  test('a late check cannot restore the old tunnel after Android revocation', () async {
    phase = 'connected';
    await vpn.run('connect', id: 'a');
    final old = state();
    final probe = Completer<Map<String, Object>>();
    messenger.setMockMethodCallHandler(channel, (call) => probe.future);
    final checking = vpn.run('check');
    phase = 'off';
    await messenger.handlePlatformMessage(channel.name, channel.codec.encodeMethodCall(
      MethodCall('changed', {...state(), 'revoked': true}),
    ), null);
    expect(vpn.checking, isFalse);
    probe.complete(old);
    await checking;
    expect(vpn.phase, VpnPhase.off);
    expect(vpn.ip, isNull);
    expect(VpnRoute.blocked, isFalse);
  });

  test('notification shutdown during connection supersedes late proof and survives restart', () async {
    final proof = Completer<Map<String, Object>>();
    final started = Completer<void>();
    phase = 'connected';
    final old = state();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'connect') {
        started.complete();
        return proof.future;
      }
      return state();
    });
    final connect = vpn.run('connect', id: selected);
    await started.future;
    phase = 'off';
    await messenger.handlePlatformMessage(channel.name, channel.codec.encodeMethodCall(
      MethodCall('changed', {...state(), 'notificationOff': true}),
    ), null);
    proof.complete(old);
    await connect;
    expect(vpn.phase, VpnPhase.off);
    expect(vpn.country, isNull);
    expect(vpn.ip, isNull);
    expect(VpnRoute.blocked, isFalse);
    await vpn.initialize();
    expect(vpn.phase, VpnPhase.off);
    expect(vpn.profiles, labels);
    expect(vpn.selected, 'a');
    expect(calls, ['status', 'require', 'connect', 'status']);
  });

  testWidgets('cold and repeated notification taps leave one VPN screen above home', (t) async {
    await t.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('vpn-lock-');
      addTearDown(() async {
        await Hive.close();
        await dir.delete(recursive: true);
      });
      Hive.init(dir.path);
      SharedPreferences.setMockInitialValues({});
      await StorageService.init();
      await AppLockService.instance.enable(pin: '1234');
    });
    final key = GlobalKey<NavigatorState>();
    VpnScreen.openFromNotification(key);
    await t.pumpWidget(ProviderScope(child: MaterialApp(
      navigatorKey: key,
      localizationsDelegates: S.localizationsDelegates,
      supportedLocales: S.supportedLocales,
      locale: const Locale('id'),
      builder: (_, child) => Overlay.wrap(child: AppLockGate(child: child!)),
      home: const Text('Home'),
    )));
    await t.pumpAndSettle();
    expect(find.text('Hiraukan terkunci'), findsOneWidget);
    expect(find.byType(Switch).hitTestable(), findsNothing);
    await t.enterText(find.byType(TextField), '1234');
    await t.tap(find.text('Buka kunci'));
    await t.pumpAndSettle();
    expect(find.text('VPN Mati'), findsOneWidget);
    key.currentState!.push(MaterialPageRoute<void>(builder: (_) => const Text('Browser')));
    await t.pumpAndSettle();
    expect(find.text('Browser'), findsOneWidget);
    VpnScreen.openFromNotification(key);
    await t.pumpAndSettle();
    VpnScreen.openFromNotification(key);
    await t.pumpAndSettle();
    expect(find.byType(VpnScreen, skipOffstage: false), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('Home'), findsOneWidget);
    expect(key.currentState!.canPop(), isFalse);
    expect(calls, ['status']);
  });

  test('a claimed connection without a fresh check is rejected', () async {
    phase = 'connected';
    for (final timestamp in [null, 1]) {
      messenger.setMockMethodCallHandler(channel, (_) async => {...state(), 'checked': timestamp});
      await vpn.run('connect', id: 'a');
      expect(vpn.phase, VpnPhase.failed);
      expect(VpnRoute.blocked, isTrue);
      expect(vpn.ip, isNull);
    }
  });

  testWidgets('missing heartbeats expire a previously valid connection', (t) async {
    phase = 'connected';
    await vpn.run('connect', id: 'a');
    expect(VpnRoute.blocked, isFalse);
    await t.pump(const Duration(seconds: 91));
    expect(VpnRoute.blocked, isTrue);
    expect(vpn.phase, VpnPhase.failed);
    expect(vpn.ip, isNull);
    await vpn.refresh();
    expect(VpnRoute.blocked, isTrue);
  });

  test('a switch cannot use proof from the previous profile', () async {
    phase = 'connected';
    await vpn.run('connect', id: 'a');
    messenger.setMockMethodCallHandler(channel, (_) async => state());
    await vpn.run('connect', id: 'b');
    expect(VpnRoute.blocked, isTrue);
    expect(vpn.phase, VpnPhase.failed);
    expect(vpn.ip, isNull);
  });

  test('failure to persist VPN intent blocks the permission flow', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'require') throw PlatformException(code: 'storage');
      return state();
    });
    await vpn.run('connect', id: 'a');
    expect(calls, ['status', 'require']);
    expect(vpn.reason, 'storage');
    expect(VpnRoute.blocked, isTrue);
  });

  test('manual and system proxy modes are preserved and cannot be stacked', () async {
    for (final mode in [ProxyMode.system, ProxyMode.manual]) {
      ProxyConfig.mode = mode;
      await vpn.run('connect', id: 'a');
      await vpn.run('check');
      expect(ProxyConfig.mode, mode);
      expect(calls, ['status']);
    }
  });

  test('import errors, logs, diagnostics and portable backup exclude secrets', () async {
    const marker = 'dummy-sensitive-data';
    for (final action in ['file', 'paste']) {
      await vpn.run(action, name: 'Test');
      expect(vpn.problem, 'format');
    }
    for (final field in ['PrivateKey', 'PresharedKey', 'wireguardConfig', 'vpn_config']) {
      LogService.instance.error('$field = $marker');
      final exported = LogEntry(
        timestamp: DateTime.now(),
        level: LogLevel.info,
        message: '$field = $marker',
      ).formatForExport();
      expect(exported, isNot(contains(marker)));
      expect(
        const PortableBackupSanitizer().sanitizeMap({
          'nested': {field: marker},
        }).toString(),
        isNot(contains(marker)),
      );
    }
    expect(LogService.instance.logs.any((e) => e.message.contains(marker)), isFalse);
    const nested = {
      'notes': ['[Interface]\nPresharedKey = $marker'],
      'wg_preshared_key': marker,
    };
    expect(const PortableBackupSanitizer().sanitizeMap(nested).toString(), isNot(contains(marker)));
    LogService.instance.captureOutput('Pre-shared_key: $marker');
    expect(LogService.instance.logs.any((e) => e.message.contains(marker)), isFalse);
  });

  test('closing a route retires live HTTP pools, then reuses the adapter only on explicit off', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final ports = <int>[];
    server.listen((request) {
      ports.add(request.connectionInfo!.remotePort);
      request.response.close();
    });
    final client = VpnHttpClient(() => _Real().createHttpClient(null));
    addTearDown(() => client.close(force: true));
    final uri = Uri.parse('http://127.0.0.1:${server.port}/');
    Future<void> fetch() async => (await (await client.getUrl(uri)).close()).drain<void>();
    await fetch();
    phase = 'failed';
    await vpn.run('connect', id: 'a');
    await expectLater(fetch(), throwsA(isA<SocketException>()));
    expect(ports, hasLength(1));
    await vpn.run('off');
    await fetch();
    expect(ports.toSet(), hasLength(2));
  });

  Widget screen(String lang, {double scale = 1}) => ProviderScope(
    child: MaterialApp(
      localizationsDelegates: S.localizationsDelegates,
      supportedLocales: S.supportedLocales,
      locale: Locale(lang),
      theme: lang == 'id' ? ThemeData.light() : ThemeData.dark(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: const VpnScreen(),
    ),
  );

  testWidgets('empty list disables the switch and shows Proton instructions', (t) async {
    labels.clear();
    await vpn.refresh();
    await t.pumpWidget(screen('id'));
    await t.pumpAndSettle();
    expect(t.widget<Switch>(find.byType(Switch)).onChanged, isNull);
    final guide = find.text('Panduan ambil config Proton gratis');
    await t.ensureVisible(guide);
    await t.tap(guide);
    await t.pumpAndSettle();
    expect(find.textContaining('account.protonvpn.com'), findsOneWidget);
  });

  testWidgets('interrupted startup shows a failed, off switch and retains the guard', (t) async {
    phase = 'failed';
    await vpn.initialize();
    await t.pumpWidget(screen('id'));
    expect(find.text('VPN Gagal'), findsOneWidget);
    expect(t.widget<Switch>(find.byType(Switch)).value, isFalse);
    expect(VpnRoute.blocked, isTrue);
    await t.ensureVisible(find.text('Matikan VPN'));
    await t.tap(find.text('Matikan VPN'));
    await t.pumpAndSettle();
    expect(find.text('VPN Mati'), findsOneWidget);
    expect(VpnRoute.blocked, isFalse);
  });

  testWidgets('large text, rename and confirmed active deletion stop before removing', (t) async {
    t.view.physicalSize = const Size(320, 760);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    labels['a'] = 'Long country name with a long server label for a small display';
    phase = 'connected';
    await vpn.run('connect', id: 'a');
    await t.pumpWidget(screen('en', scale: 2));
    await t.pumpAndSettle();
    Future<void> tap(Finder f) async {
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await tap(find.text('Rename').first);
    await t.enterText(find.byType(TextField), 'Tokyo 2');
    await tap(find.text('Save'));
    expect(vpn.profiles['a'], 'Tokyo 2');
    await tap(find.text('Delete').first);
    expect(calls, isNot(contains('delete')));
    await tap(find.text('Turn off VPN and delete'));
    expect(calls, containsAllInOrder(['rename', 'off', 'delete']));
    expect(vpn.profiles.keys, ['b']);
    expect(t.takeException(), isNull);
  });
}
