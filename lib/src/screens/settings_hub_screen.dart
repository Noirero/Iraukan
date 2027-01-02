import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import '../providers/locale_provider.dart';
import '../providers/proxy_provider.dart';
import '../providers/settings_provider.dart';
import '../services/subtitle_language_settings.dart';
import '../services/user_scripts.dart';
import '../services/vpn_controller.dart';
import '../utils/l10n_extensions.dart';
import '../utils/snackbar_util.dart';
import '../widgets/detail_appearance_menu.dart';
import '../widgets/settings_section.dart';
import 'about_screen.dart';
import 'account_management_screen.dart';
import 'ai_features_screen.dart';
import 'app_lock_settings_screen.dart';
import 'asr_benchmark_lab_screen.dart';
import 'audio_extensions_screen.dart';
import 'audio_format_settings_screen.dart';
import 'blocked_items_screen.dart';
import 'data_migration_screen.dart';
import 'download_path_settings_screen.dart';
import 'downloads_screen.dart';
import 'kikoflu_features_settings_screen.dart';
import 'llm_settings_screen.dart';
import 'log_screen.dart';
import 'my_tabs_display_settings_screen.dart';
import 'online_translation_settings_screen.dart';
import 'permissions_screen.dart';
import 'player_buttons_settings_screen.dart';
import 'player_lyric_style_screen.dart';
import 'portable_backup_screen.dart';
import 'preferences_screen.dart';
import 'privacy_mode_settings_screen.dart';
import 'settings_screen.dart';
import 'subtitle_library_screen.dart';
import 'theme_settings_screen.dart';
import 'translation_glossary_screen.dart';
import 'user_scripts_screen.dart';
import 'vpn_screen.dart';
import 'work_card_display_settings_screen.dart';
import 'work_detail_display_settings_screen.dart';

class SettingsHubScreen extends ConsumerStatefulWidget {
  const SettingsHubScreen({super.key});

  @override
  ConsumerState<SettingsHubScreen> createState() => _SettingsHubScreenState();
}

class _SettingsHubScreenState extends ConsumerState<SettingsHubScreen> {
  final _search = TextEditingController();
  bool _editingScripts = false;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _open(Widget screen) async {
    FocusScope.of(context).unfocus();
    await Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => screen));
  }

  Future<void> _scripts() async {
    if (_editingScripts) return;
    _editingScripts = true;
    final id = Localizations.localeOf(context).languageCode == 'id';
    try {
      final scripts = await UserScript.load();
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      final before = jsonEncode(scripts);
      await _open(UserScriptsScreen(scripts: scripts));
      if (jsonEncode(scripts) != before) await UserScript.save(scripts);
    } catch (_) {
      if (mounted) {
        SnackBarUtil.showError(
          context,
          id
              ? 'Script gagal dibaca atau disimpan. Buka kembali untuk memeriksa.'
              : 'Could not read or save scripts. Reopen to check.',
        );
      }
    } finally {
      _editingScripts = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final id = Localizations.localeOf(context).languageCode == 'id';
    String t(String indonesian, String english) => id ? indonesian : english;
    final android = Theme.of(context).platform == TargetPlatform.android;
    final query = _search.text.trim().toLowerCase().split(RegExp(r'\s+'));
    final groups = <Widget>[];
    String heading = '';
    final rows = <Widget>[];

    // Filter the actual controls so search and browsing share every guard and action.
    void group(String title) {
      if (rows.isNotEmpty) {
        groups.add(
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 20, 4, 8),
                child: Semantics(
                  header: true,
                  child: Text(
                    heading,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
                  ),
                ),
              ),
              SettingsSectionList(children: List.of(rows)),
            ],
          ),
        );
        rows.clear();
      }
      heading = title;
    }

    void item(String title, String keywords, Widget control) {
      final text = '$heading $title $keywords'.toLowerCase();
      if (query.every(text.contains)) rows.add(control);
    }

    void link(IconData icon, String title, VoidCallback action, {String? hint, String keywords = ''}) {
      item(
        title,
        '$keywords ${hint ?? ''}',
        SettingsNavigationTile(icon: icon, title: title, subtitle: hint, onTap: action),
      );
    }

    group(t('Sumber & Akun', 'Sources & Accounts'));
    link(
      Icons.extension_outlined,
      t('Sumber Audio', 'Audio Sources'),
      () => _open(const AudioExtensionsScreen()),
      keywords: 'katalog extensions asmr.one erovoice',
    );
    link(
      Icons.manage_accounts_outlined,
      s.accountManagement,
      () => _open(const AccountManagementScreen()),
      keywords: 'server login masuk daftar cookie',
    );

    group(t('Jaringan & VPN', 'Network & VPN'));
    if (android) {
      item(t('VPN Hiraukan', 'Hiraukan VPN'), 'wireguard config profil ip', const VpnTile());
    }
    final proxy = ref.watch(proxySettingsProvider);
    item(
      networkProxyTitle(context),
      'proxy proksi manual system langsung direct',
      ListenableBuilder(
        listenable: VpnController.instance,
        builder: (context, _) {
          final locked = android && VpnController.instance.wanted;
          return SettingsListTile(
            icon: Icons.vpn_lock_outlined,
            title: networkProxyTitle(context),
            subtitle: locked ? vpnProxyNotice(context)
                : proxy.incomplete ? incompleteProxyNotice(context) : proxy.mode.localizedName(context),
            enabled: !locked,
            onTap: locked ? null : () => showProxySettingsDialog(context),
          );
        },
      ),
    );

    group(t('Katalog & Pencarian', 'Catalog & Search'));
    final sort = ref.watch(defaultSortProvider);
    link(
      Icons.sort,
      t('Urutan bawaan Beranda', 'Default home sort'),
      () => showDefaultSortDialog(context, ref),
      hint: '${sort.order.localizedLabel(context)} · ${sort.direction.localizedLabel(context)}',
    );
    final size = ref.watch(pageSizeProvider);
    link(
      Icons.format_list_numbered,
      s.pageSizeSettings,
      () => showPageSizeDialog(context, ref, size),
      hint: s.pageSizeCurrent(size),
    );
    link(
      Icons.block,
      t('Konten yang diblokir', 'Blocked content'),
      () => _open(const BlockedItemsScreen()),
      keywords: 'blokir tag pengisi suara voice actor circle',
    );

    group(t('Pemutaran', 'Playback'));
    link(
      Icons.playlist_play,
      s.audioTapPlaylistMode,
      () => showAudioTapPlaylistModeDialog(context, ref),
      hint: s.currentSettingLabel(ref.watch(audioTapPlaylistModeProvider).localizedName(context)),
      keywords: 'antrean playlist queue daftar putar',
    );
    link(
      Icons.audio_file,
      s.audioFormatPreference,
      () => _open(const AudioFormatSettingsScreen()),
      keywords: 'mp3 wav flac opus m4a aac',
    );
    link(
      Icons.fast_forward,
      s.preloadNextTitle,
      () => showPreloadThresholdDialog(context),
      hint: s.currentSettingLabel(preloadValueLabel(context, ref.watch(preloadNextSettingsProvider))),
      keywords: 'preload muat',
    );
    item(
      s.keepScreenAwake,
      s.keepScreenAwakeDesc,
      SettingsSwitchTile(
        icon: Icons.screen_lock_portrait,
        title: s.keepScreenAwake,
        subtitle: s.keepScreenAwakeDesc,
        value: ref.watch(keepScreenAwakeProvider),
        onChanged: ref.read(keepScreenAwakeProvider.notifier).setEnabled,
      ),
    );
    link(
      Icons.graphic_eq,
      t('Audio lanjutan', 'Advanced audio'),
      () => _open(const AdvancedAudioScreen()),
      hint: [
        s.audioGain,
        if (android || Theme.of(context).platform == TargetPlatform.iOS) s.audioHaptics,
        if ([
          TargetPlatform.android,
          TargetPlatform.windows,
          TargetPlatform.macOS,
        ].contains(Theme.of(context).platform))
          s.audioPassthrough,
      ].join(' · '),
      keywords: 'gain db haptics passthrough',
    );

    group(t('Subtitle & Terjemahan', 'Subtitles & Translation'));
    link(
      Icons.library_books_outlined,
      s.subtitleLibrary,
      () => _open(const SubtitleLibraryScreen()),
      keywords: 'impor import lrc srt',
    );
    link(
      Icons.low_priority,
      s.subtitleLibraryPriority,
      () => showSubtitleLibraryPriorityDialog(context, ref),
      hint: ref.watch(subtitleLibraryPriorityProvider).localizedName(context),
    );
    link(
      Icons.format_size,
      t('Tampilan Subtitle Pemutar', 'Player Subtitle Style'),
      () => _open(const PlayerLyricStyleScreen()),
      keywords: 'font ukuran huruf lyrics player',
    );
    link(
      Icons.picture_in_picture_alt,
      t('Subtitle Mengambang', 'Floating subtitles'),
      () => _open(const FloatingSubtitleScreen()),
      keywords: 'floating lyric gaya style kunci lock bayangan shadow',
    );
    final source = ref.watch(translationSourceProvider);
    link(
      Icons.translate,
      s.translationSource,
      () => showTranslationSourceDialog(context, ref),
      hint: source.localizedName(context),
      keywords: 'google youdao microsoft llm gratis online',
    );
    if (source != TranslationSource.freeOnline) {
      link(
        Icons.language,
        s.translationTargetLanguage,
        () => showTranslationTargetLanguageDialog(context, ref),
        hint: targetLanguageLabel(
          context,
          ref.watch(translationLanguagePreferencesProvider),
          source == TranslationSource.llm,
        ),
      );
      item(
        s.autoSaveTranslatedLyrics,
        s.autoSaveTranslatedLyricsDesc,
        SettingsSwitchTile(
          icon: Icons.save_alt,
          title: s.autoSaveTranslatedLyrics,
          subtitle: s.autoSaveTranslatedLyricsDesc,
          value: ref.watch(autoSaveTranslatedLyricsProvider),
          onChanged: ref.read(autoSaveTranslatedLyricsProvider.notifier).setEnabled,
        ),
      );
    }
    final languages = SubtitleLanguageSettings.instance;
    link(
      Icons.cloud_outlined,
      t('Bahasa & Terjemahan Online', 'Online Language & Translation'),
      () async {
        await _open(const OnlineTranslationSettingsScreen());
        if (mounted) setState(() {});
      },
      hint:
          '${SubtitleLanguageSettings.labelFor(languages.sourceLanguage)} → ${SubtitleLanguageSettings.labelFor(languages.targetLanguage)}',
      keywords: 'gratis online free offline asr konteks playback bahasa tujuan target language',
    );
    link(
      Icons.menu_book_outlined,
      t('Glossary Terjemahan', 'Translation Glossary'),
      () => _open(const TranslationGlossaryScreen()),
      keywords: 'kamus istilah',
    );
    link(
      Icons.hub_outlined,
      t('Penyedia LLM', 'LLM Provider'),
      () => _open(const LLMSettingsScreen()),
      keywords: 'provider model api prompt',
    );
    link(
      Icons.mic_none,
      t('Transkripsi Lokal (Whisper)', 'Local Transcription (Whisper)'),
      () async {
        await _open(const AiFeaturesScreen());
        if (mounted) setState(() {});
      },
      keywords: 'ai model otomatis auto asr cpu threads q5 q8',
    );

    group(t('Bahasa Aplikasi', 'App Language'));
    final locale = ref.watch(localeProvider);
    link(
      Icons.language,
      s.settingsLanguage,
      () => showLanguagePicker(context, ref),
      hint: languageOptions(context).where((e) => e.$2 == locale).firstOrNull?.$1 ?? locale?.toLanguageTag(),
      keywords: 'bahasa indonesia english language sistem system 简体中文 繁體中文 日本語 русский',
    );

    group(t('Unduhan & Penyimpanan', 'Downloads & Storage'));
    link(
      Icons.folder_outlined,
      s.downloadPath,
      () => _open(const DownloadPathSettingsScreen()),
      keywords: 'lokasi folder migrasi path',
    );
    link(
      Icons.speed,
      t('Kecepatan unduhan HLS', 'HLS download speed'),
      () => showHlsSettings(context),
      hint: t('Hanya Wi-Fi · Hanya malam · Batas kecepatan', 'Wi-Fi only · Overnight only · Speed limit'),
      keywords:
          'kecepatan unduhan download speed wifi jadwal malam kuota bandwidth limit stabil seimbang cepat otomatis stable balanced fast automatic',
    );
    link(
      Icons.storage,
      s.cacheManagement,
      () => showCacheManagement(context),
      hint: t(
        'Batas ukuran, bersihkan cache dan cache terjemahan',
        'Size limit, clear cache and translation cache',
      ),
      keywords: 'hapus penyimpanan storage',
    );
    link(Icons.downloading, s.downloadTasks, () => _open(const DownloadsScreen()), keywords: 'antrean queue');

    group(t('Koleksi & Data', 'Library & Data'));
    link(
      Icons.backup_outlined,
      'Backup & Restore',
      () => _open(const PortableBackupScreen()),
      hint: t(
        'Cadangkan atau pulihkan data koleksi dan riwayat, tanpa audio.',
        'Back up or restore library data and history, excluding audio.',
      ),
      keywords: 'cadangan impor ekspor favorit mark rating moments',
    );
    if (android) {
      link(Icons.drive_file_move_outline, t('Migrasi data Hiraukan', 'Hiraukan data migration'),
        () => _open(const DataMigrationScreen()),
        hint: t('Salin unduhan, koleksi, riwayat dan pengaturan antarversi.',
            'Copy downloads, library, history and settings between versions.'),
        keywords: 'beta produksi production transfer export import ekspor impor pindah');
    }
    link(
      Icons.tab,
      s.myTabsDisplaySettings,
      () => _open(const MyTabsDisplaySettingsScreen()),
      keywords: 'my tab riwayat playlist tanda online subtitle',
    );

    group(t('Privasi & Keamanan', 'Privacy & Security'));
    link(
      Icons.privacy_tip_outlined,
      s.privacyMode,
      () => _open(const PrivacyModeSettingsScreen()),
      keywords: 'samarkan judul cover blur title',
    );
    link(
      Icons.lock_outline,
      t('Kunci Aplikasi', 'App Lock'),
      () => _open(const AppLockSettingsScreen()),
      keywords: 'pin biometrik biometric otomatis',
    );
    if (android) {
      link(
        Icons.security,
        s.permissionManagement,
        () => _open(const PermissionsScreen()),
        keywords: 'baterai latar belakang battery background',
      );
    }

    group(t('Tampilan', 'Appearance'));
    link(
      Icons.palette_outlined,
      s.themeSettings,
      () => _open(const ThemeSettingsScreen()),
      keywords: 'gelap terang warna dark light color liquid glass',
    );
    for (final choice in appearanceChoices(context, ref, includeTags: true)) {
      link(choice.icon, choice.title, choice.open, hint: choice.value);
    }
    link(
      Icons.visibility,
      s.workDetailDisplaySettings,
      () => _open(const WorkDetailDisplaySettingsScreen()),
      keywords: 'tanggal harga rating durasi tautan',
    );
    link(
      Icons.grid_view,
      s.workCardDisplaySettings,
      () => _open(const WorkCardDisplaySettingsScreen()),
      keywords: 'ukuran teks font harga rating',
    );
    link(
      Icons.tune,
      s.playerButtonSettings,
      () => _open(const PlayerButtonsSettingsScreen()),
      keywords: 'urutan tombol player order timer',
    );

    void notifications() => _open(
      FeatureScreen(
        FeatureGroup.notifications,
        t('Notifikasi tugas dan push', 'Task and push notifications'),
      ),
    );
    group(t('Notifikasi', 'Notifications'));
    if (android) {
      link(
        Icons.notifications_outlined,
        t('Izin notifikasi', 'Notification permission'),
        () => _open(const PermissionsScreen()),
        hint: t(
          'Izinkan Android menampilkan pemberitahuan aplikasi.',
          'Allow Android to show app notifications.',
        ),
      );
    }
    link(
      Icons.notifications_active_outlined,
      t('Notifikasi tugas dan push', 'Task and push notifications'),
      notifications,
      hint: t(
        'Progres tugas di perangkat dan pesan dari server.',
        'On-device progress and messages from the server.',
      ),
      keywords: 'firebase fcm',
    );
    if (android) {
      final title = t('Unduhan di latar belakang', 'Background downloads');
      item(
        title,
        'hls wajib required',
        ListTile(
          leading: const Icon(Icons.info_outline),
          title: Text(title),
          subtitle: Text(
            t(
              'Android mewajibkan notifikasi selama unduhan HLS berjalan. Sakelar tugas tidak mematikannya.',
              'Android requires a notification while HLS downloads run. The task switch does not turn it off.',
            ),
          ),
        ),
      );
    }

    group(t('Lanjutan & Diagnostik', 'Advanced & Diagnostics'));
    final labs = t('Labs: audio dan transkripsi', 'Audio and transcription labs');
    link(
      Icons.science_outlined,
      labs,
      () => _open(FeatureScreen(FeatureGroup.labs, labs)),
      hint: t(
        'Konversi WAV otomatis, transkripsi folder, pemeriksaan Hi-Res / DAC',
        'Automatic WAV conversion, batch transcription, Hi-Res / DAC check',
      ),
      keywords: 'batch flac alac aac',
    );
    link(
      Icons.timer_outlined,
      t('Uji kinerja transkripsi', 'ASR Benchmark Lab'),
      () => _open(const AsrBenchmarkLabScreen()),
      keywords: 'benchmark asr whisper',
    );
    link(
      Icons.article_outlined,
      s.logTitle,
      () => _open(const LogScreen()),
      keywords: 'app logs debug error',
    );
    link(Icons.notifications_active_outlined, t('Notifikasi tugas', 'Task notifications'), notifications);
    if (android) {
      link(
        Icons.code,
        t('Script pengguna browser tautan', 'Link browser user scripts'),
        _scripts,
        keywords: 'erovoice skrip userscript greasyfork',
      );
    }

    group(t('Tentang', 'About'));
    link(
      Icons.info_outline,
      'Hiraukan',
      () => _open(const AboutScreen()),
      hint: t(
        'Versi, Periksa Pembaruan, repositori, kredit dan lisensi',
        'Version, check for updates, repositories, credits and licenses',
      ),
      keywords: 'github',
    );
    group('');

    return Scaffold(
      appBar: AppBar(title: Text(s.settingsTitle), scrolledUnderElevation: 0),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 120),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        children: [
          TextField(
            controller: _search,
            onChanged: (_) => setState(() {}),
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              labelText: t('Cari pengaturan', 'Search settings'),
              prefixIcon: const Icon(Icons.search),
              suffixIcon: _search.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: t('Hapus pencarian', 'Clear search'),
                      onPressed: () => setState(_search.clear),
                      icon: const Icon(Icons.clear),
                    ),
              border: const OutlineInputBorder(),
            ),
          ),
          if (groups.isEmpty)
            Padding(
              padding: const EdgeInsets.all(24),
              child: Text(t('Tidak ada pengaturan yang cocok.', 'No matching settings.')),
            ),
          ...groups,
        ],
      ),
    );
  }
}
