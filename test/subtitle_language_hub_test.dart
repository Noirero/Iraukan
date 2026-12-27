import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:kikoeru_flutter/l10n/app_localizations.dart';
import 'package:kikoeru_flutter/src/providers/locale_provider.dart';
import 'package:kikoeru_flutter/src/screens/about_screen.dart';
import 'package:kikoeru_flutter/src/screens/account_management_screen.dart';
import 'package:kikoeru_flutter/src/screens/ai_features_screen.dart';
import 'package:kikoeru_flutter/src/screens/audio_format_settings_screen.dart';
import 'package:kikoeru_flutter/src/screens/downloads_screen.dart';
import 'package:kikoeru_flutter/src/screens/kikoflu_features_settings_screen.dart';
import 'package:kikoeru_flutter/src/screens/log_screen.dart';
import 'package:kikoeru_flutter/src/screens/my_tabs_display_settings_screen.dart';
import 'package:kikoeru_flutter/src/screens/permissions_screen.dart';
import 'package:kikoeru_flutter/src/screens/player_lyric_style_screen.dart';
import 'package:kikoeru_flutter/src/screens/portable_backup_screen.dart';
import 'package:kikoeru_flutter/src/screens/privacy_mode_settings_screen.dart';
import 'package:kikoeru_flutter/src/screens/settings_hub_screen.dart';
import 'package:kikoeru_flutter/src/screens/theme_settings_screen.dart';
import 'package:kikoeru_flutter/src/screens/user_scripts_screen.dart';
import 'package:kikoeru_flutter/src/screens/vpn_screen.dart';
import 'package:kikoeru_flutter/src/services/ai_transcription_service.dart';
import 'package:kikoeru_flutter/src/services/hls_transfer.dart';
import 'package:kikoeru_flutter/src/services/log_service.dart';
import 'package:kikoeru_flutter/src/services/storage_service.dart';
import 'package:kikoeru_flutter/src/widgets/hls_action.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('settings-hub-');
    Hive.init(root.path);
  });
  tearDownAll(() async {
    await Hive.close();
    await root.delete(recursive: true);
  });
  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'locale_language': 'id',
      'translation_source': 'free_online',
      'auto_save_translated_lyrics': false,
      'page_size_preference': 60,
      'hls_parallelism': 'fast',
      'hiraukan_kikoflu_whisper_model': 'base_q8_0',
    });
    await StorageService.init();
  });

  Future<void> show(
    WidgetTester t, {
    String? locale,
    double height = 850,
    bool large = false,
    Widget home = const SettingsHubScreen(),
  }) async {
    t.view.physicalSize = Size(large ? 320 : 390, height);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      ProviderScope(
        child: Consumer(
          builder: (context, ref, _) => MaterialApp(
            locale: locale == null ? ref.watch(localeProvider) : Locale(locale),
            localizationsDelegates: S.localizationsDelegates,
            supportedLocales: S.supportedLocales,
            theme: ThemeData(
              platform: TargetPlatform.android,
              brightness: large ? Brightness.dark : Brightness.light,
            ),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(large ? 2 : 1)),
              child: child!,
            ),
            home: home,
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> search(WidgetTester t, String term) async {
    await t.enterText(find.byType(TextField), term);
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, String label, {bool routeOnly = false}) async {
    final found = find.text(label);
    await t.scrollUntilVisible(found, 260, scrollable: find.byType(Scrollable).first);
    await t.pumpAndSettle();
    await t.tap(found);
    if (routeOnly) {
      // Account and About load platform data with an indeterminate indicator.
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
    } else {
      await t.pumpAndSettle();
    }
  }

  testWidgets('13 ordered groups, Indonesian labels and large text in dark mode', (t) async {
    await show(t, large: true, height: 24000);
    var previous = -1.0;
    for (final title in [
      'Sumber & Akun',
      'Jaringan & VPN',
      'Katalog & Pencarian',
      'Pemutaran',
      'Subtitle & Terjemahan',
      'Bahasa Aplikasi',
      'Unduhan & Penyimpanan',
      'Koleksi & Data',
      'Privasi & Keamanan',
      'Tampilan',
      'Notifikasi',
      'Lanjutan & Diagnostik',
      'Tentang',
    ]) {
      final y = t.getTopLeft(find.text(title)).dy;
      expect(y, greaterThan(previous));
      previous = y;
    }
    for (final label in [
      'Perpustakaan Subtitle',
      'Bahasa & Terjemahan Online',
      'Tab Koleksi ASMR.one',
      'Script pengguna browser tautan',
      '60 karya per halaman',
    ]) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.text('Preferensi'), findsNothing);
    expect(find.text('Semua Pengaturan Lanjutan'), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('English subtitle workflow precedes AI; diagnostics are separate', (t) async {
    await show(t, locale: 'en', height: 8000);
    var previous = 0.0;
    for (final title in [
      'Subtitles & Translation',
      'Subtitle Library',
      'Player Subtitle Style',
      'Floating subtitles',
      'Online Language & Translation',
      'Translation Glossary',
      'LLM Provider',
      'Local Transcription (Whisper)',
      'Advanced & Diagnostics',
      'ASR Benchmark Lab',
    ]) {
      final y = t.getTopLeft(find.text(title)).dy;
      expect(y, greaterThan(previous));
      previous = y;
    }
    expect(find.text('ASMR.one Library Tabs'), findsOneWidget);
  });

  testWidgets('kecepatan and Download Tasks open the same HLS controls without resetting a saved mode', (
    t,
  ) async {
    await show(t, height: 2100);
    await search(t, 'KeCePaTaN');
    await tap(t, 'Kecepatan unduhan HLS');
    expect(t.widget<HlsSpeedOptions>(find.byType(HlsSpeedOptions)).value, HlsSpeed.fast);
    for (final label in [
      'Stabil',
      'Seimbang',
      'Cepat',
      'Otomatis',
      'Hanya Wi-Fi',
      'Hanya malam · 00.00–06.00',
      'Batas kecepatan',
    ]) {
      expect(find.text(label), findsOneWidget);
    }
    await t.tap(find.text('Stabil'));
    Navigator.pop(t.element(find.byType(HlsSpeedOptions)));
    await t.pumpAndSettle();
    await search(t, 'antrean');
    await tap(t, 'Tugas Unduhan');
    expect(find.byType(DownloadsScreen), findsOneWidget);
    await t.tap(find.text('Unduhan HLS'));
    await t.pumpAndSettle();
    expect(t.widget<HlsSpeedOptions>(find.byType(HlsSpeedOptions)).value, HlsSpeed.fast);
    expect(StorageService.getString('hls_parallelism'), 'fast');
  });

  testWidgets('language can switch back to Indonesian without following the system', (t) async {
    await show(t);
    await tap(t, 'Bahasa');
    await t.tap(find.text('English').last);
    await t.pumpAndSettle();
    await tap(t, 'Language');
    expect(find.text('Follow System'), findsOneWidget);
    await t.tap(find.text('Bahasa Indonesia').last);
    await t.pumpAndSettle();
    expect(find.text('Pengaturan'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('locale_language'), 'id');
    expect(prefs.getBool('locale_follow_system'), isFalse);
  });

  testWidgets('cache opens directly and preserves the stored size limit', (t) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('cache_size_limit_mb', 3000);
    await show(t);
    await tap(t, 'Kelola Cache');
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text('Bersihkan cache terjemahan'), findsOneWidget);
    expect(find.text('Batas ukuran cache: 3000 MB'), findsOneWidget);
    expect(prefs.getInt('cache_size_limit_mb'), 3000);
  });

  for (final (term, label, destination) in <(String, String, Type)>[
    ('server', 'Kelola Akun', AccountManagementScreen),
    ('vpn', 'VPN Hiraukan', VpnScreen),
    ('mp3', 'Prioritas format audio', AudioFormatSettingsScreen),
    ('font', 'Tampilan Subtitle Pemutar', PlayerLyricStyleScreen),
    ('cadangan', 'Backup & Restore', PortableBackupScreen),
    ('my', 'Tab Koleksi ASMR.one', MyTabsDisplaySettingsScreen),
    ('izin notifikasi', 'Izin notifikasi', PermissionsScreen),
    ('greasyfork', 'Script pengguna browser tautan', UserScriptsScreen),
    ('privasi', 'Mode Privasi', PrivacyModeSettingsScreen),
    ('gelap', 'Pengaturan Tema', ThemeSettingsScreen),
    ('push', 'Notifikasi tugas dan push', FeatureScreen),
    ('debug', 'Log Aplikasi', LogScreen),
    ('lisensi', 'Hiraukan', AboutScreen),
  ]) {
    testWidgets('$term opens $destination', (t) async {
      await show(t);
      await search(t, term);
      await tap(t, label, routeOnly: true);
      expect(find.byType(destination), findsOneWidget);
      if (destination == UserScriptsScreen) {
        expect(t.widget<UserScriptsScreen>(find.byType(destination)).site, isNull);
      }
      if (term == 'push') {
        expect(find.text('Notifikasi tugas'), findsOneWidget);
        expect(find.text('Notifikasi push (FCM)'), findsOneWidget);
      }
    });
  }

  testWidgets('catalog opens stored page size; an empty search can be cleared', (t) async {
    await show(t);
    await search(t, 'not-a-setting');
    expect(find.text('Tidak ada pengaturan yang cocok.'), findsOneWidget);
    await t.tap(find.byTooltip('Hapus pencarian'));
    await t.pumpAndSettle();
    await tap(t, 'Jumlah karya per halaman');
    expect(find.text('60'), findsOneWidget);
    expect(StorageService.getInt('page_size_preference'), 60);
  });

  testWidgets('Free Online hides the ineffective switch without changing the saved preference', (t) async {
    await show(t, locale: 'en', height: 8000);
    expect(find.text('Free Online'), findsOneWidget);
    expect(find.text('Automatically save translated lyrics'), findsNothing);
    await tap(t, 'Translation Source');
    await t.tap(find.text('Google Translate'));
    await t.pumpAndSettle();
    final tile = find.widgetWithText(SwitchListTile, 'Automatically save translated lyrics');
    expect(t.widget<SwitchListTile>(tile).value, isFalse);
    await tap(t, 'Translation Source');
    await t.tap(find.text('Free Online'));
    await t.pumpAndSettle();
    expect(tile, findsNothing);
    expect(StorageService.getBool('auto_save_translated_lyrics'), isFalse);
  });

  testWidgets('Labs follows the same ten-model Whisper picker including Q8', (t) async {
    await show(t);
    await search(t, 'batch');
    await tap(t, 'Labs: audio dan transkripsi');
    expect(find.text('Base Q8_0'), findsOneWidget);
    await tap(t, 'Model untuk transkripsi folder');
    expect(find.byType(AiFeaturesScreen), findsOneWidget);
    final picker = t.widget<DropdownButton<String>>(find.byType(DropdownButton<String>));
    expect(picker.value, 'base_q8_0');
    expect(picker.items, hasLength(10));
    expect(picker.items!.map((e) => e.value), localAiModelConfigs.map((e) => e.id));
    picker.onChanged!('small_q5_1');
    await t.pumpAndSettle();
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('Small Q5_1'), findsOneWidget);
    expect(StorageService.getString('hiraukan_kikoflu_whisper_model'), 'small_q5_1');
  });

  testWidgets('All clears Error filter while dismissing the popup keeps it', (t) async {
    LogService.instance
      ..clear()
      ..info('info fixture')
      ..error('error fixture');
    await show(t, locale: 'en', home: const LogScreen());
    Future<void> filter(String label) async {
      await t.tap(find.byIcon(Icons.filter_list));
      await t.pumpAndSettle();
      await t.tap(find.text(label));
      await t.pumpAndSettle();
    }

    await filter('Error');
    expect(find.textContaining('info fixture'), findsNothing);
    expect(find.textContaining('error fixture'), findsOneWidget);
    await t.tap(find.byIcon(Icons.filter_list));
    await t.pumpAndSettle();
    await t.tapAt(const Offset(5, 500));
    await t.pumpAndSettle();
    expect(find.textContaining('info fixture'), findsNothing);
    await filter('All');
    expect(find.textContaining('info fixture'), findsOneWidget);
    expect(find.textContaining('error fixture'), findsOneWidget);
  });
}
