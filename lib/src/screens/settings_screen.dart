import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../l10n/app_localizations.dart';
import 'dart:io';

import '../providers/locale_provider.dart';
import '../providers/floating_lyric_provider.dart';
import '../utils/snackbar_util.dart';
import '../widgets/settings_section.dart';
import '../widgets/radio_option_group.dart';
import '../widgets/settings_option_dialog.dart';
import '../widgets/confirmation_dialog.dart';

import 'floating_lyric_style_screen.dart';
import 'kikoflu_features_settings_screen.dart';
import '../services/cache_service.dart';
import '../services/translation_service.dart';
import '../utils/string_utils.dart' show formatBytes;

class FloatingSubtitleScreen extends ConsumerWidget {
  const FloatingSubtitleScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final id = Localizations.localeOf(context).languageCode == 'id';
    return SettingsSubpageScaffold(
      title: id ? 'Subtitle Mengambang' : 'Floating subtitles',
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          SettingsSectionCard(child: _buildFloatingLyricTile(context, ref)),
          const SizedBox(height: 12),
          const FeatureControls(FeatureGroup.floating),
        ],
      ),
    );
  }

  /// 悬浮字幕开关组件
  Widget _buildFloatingLyricTile(BuildContext context, WidgetRef ref) {
    final isEnabled = ref.watch(floatingLyricEnabledProvider);
    final l10n = S.of(context);

    return Column(
      children: [
        SettingsSwitchTile(
          icon: Icons.subtitles_outlined,
          title: S.of(context).desktopFloatingLyric,
          subtitle: isEnabled ? S.of(context).floatingLyricEnabled : S.of(context).privacyModeDisabled,
          subtitleStyle: TextStyle(
            color: isEnabled ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.8) : null,
          ),
          value: isEnabled,
          onChanged: (value) async {
            try {
              await ref.read(floatingLyricEnabledProvider.notifier).toggle();
            } catch (e) {
              if (!context.mounted) return;
              SnackBarUtil.showError(context, l10n.operationFailedWithError(e.toString()));
            }
          },
        ),
        if (isEnabled) ...[
          const SettingsDivider(),
          SettingsListTile(
            leading: const SizedBox(width: 24), // 占位对齐
            title: Localizations.localeOf(context).languageCode == 'id'
                ? 'Gaya subtitle mengambang'
                : 'Floating subtitle style',
            subtitle: S.of(context).styleSettingsSubtitle,
            trailing: const Icon(Icons.arrow_forward_ios, size: 16),
            onTap: () {
              Navigator.of(
                context,
              ).push(MaterialPageRoute(builder: (context) => const FloatingLyricStyleScreen()));
            },
          ),
          if (Platform.isAndroid || Platform.isWindows || Platform.isLinux || Platform.isMacOS) ...[
            const SettingsDivider(),
            _buildFloatingLyricTouchTile(context, ref),
          ],
          if (Platform.isIOS) ...[
            const SettingsDivider(),
            _buildFloatingFPSTile(context, ref),
            const SettingsDivider(),
            _buildFloatingNetworkSpeedTile(context, ref),
          ],
        ],
      ],
    );
  }

  /// 悬浮字幕交互开关。移动端控制长按锁定，桌面端控制点击穿透。
  Widget _buildFloatingLyricTouchTile(BuildContext context, WidgetRef ref) {
    final touchEnabled = ref.watch(floatingLyricTouchEnabledProvider);
    final l10n = S.of(context);
    final isDesktop = Platform.isWindows || Platform.isLinux || Platform.isMacOS;
    return SettingsSwitchTile(
      secondary: const SizedBox(width: 24),
      title: isDesktop ? l10n.floatingLyricClickThrough : l10n.floatingLyricTouch,
      subtitle: isDesktop
          ? touchEnabled
                ? l10n.floatingLyricClickThroughDisabled
                : l10n.floatingLyricClickThroughEnabled
          : touchEnabled
          ? l10n.floatingLyricTouchEnabled
          : l10n.floatingLyricTouchDisabled,
      value: !touchEnabled,
      onChanged: (clickThroughEnabled) async {
        await ref.read(floatingLyricTouchEnabledProvider.notifier).setEnabled(!clickThroughEnabled);
      },
    );
  }

  /// 悬浮窗 FPS 显示开关（仅 iOS）
  Widget _buildFloatingFPSTile(BuildContext context, WidgetRef ref) {
    final fpsEnabled = ref.watch(floatingLyricFPSEnabledProvider);
    return SettingsSwitchTile(
      secondary: const SizedBox(width: 24),
      title: S.of(context).floatingFPS,
      subtitle: fpsEnabled ? S.of(context).floatingFPSEnabled : S.of(context).floatingFPSDisabled,
      value: fpsEnabled,
      onChanged: (value) async {
        await ref.read(floatingLyricFPSEnabledProvider.notifier).toggle();
      },
    );
  }

  /// 悬浮窗网速显示开关（仅 iOS）
  Widget _buildFloatingNetworkSpeedTile(BuildContext context, WidgetRef ref) {
    final networkSpeedEnabled = ref.watch(floatingLyricNetworkSpeedEnabledProvider);
    return SettingsSwitchTile(
      secondary: const SizedBox(width: 24),
      title: S.of(context).floatingNetworkSpeed,
      subtitle: networkSpeedEnabled
          ? S.of(context).floatingNetworkSpeedEnabled
          : S.of(context).floatingNetworkSpeedDisabled,
      value: networkSpeedEnabled,
      onChanged: (value) async {
        await ref.read(floatingLyricNetworkSpeedEnabledProvider.notifier).toggle();
      },
    );
  }
}

List<(String, Locale?)> languageOptions(BuildContext context) => [
  (S.of(context).languageSystem, null),
  ('Bahasa Indonesia', const Locale('id')),
  (S.of(context).languageZh, const Locale('zh')),
  (S.of(context).languageZhTw, const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant')),
  (S.of(context).languageEn, const Locale('en')),
  (S.of(context).languageJa, const Locale('ja')),
  (S.of(context).languageRu, const Locale('ru')),
];

void showLanguagePicker(BuildContext context, WidgetRef ref) {
  final currentLocale = ref.read(localeProvider);
  final options = languageOptions(context);
  final selectedIndex = options.indexWhere(
    (option) =>
        option.$2?.languageCode == currentLocale?.languageCode &&
        option.$2?.scriptCode == currentLocale?.scriptCode,
  );

  showDialog(
    context: context,
    builder: (dialogContext) => CommonOptionDialog<int>(
      title: S.of(dialogContext).settingsLanguage,
      icon: Icons.language,
      value: selectedIndex >= 0 ? selectedIndex : null,
      options: [
        for (var index = 0; index < options.length; index++)
          RadioOption(value: index, title: Text(options[index].$1)),
      ],
      onChanged: (index) {
        ref.read(localeProvider.notifier).setLocale(options[index].$2);
        return true;
      },
    ),
  );
}

Future<void> showCacheManagement(BuildContext context) async {
  final limit = CacheService.getCacheSizeLimit();
  await showDialog<void>(
    context: context,
    builder: (_) => FutureBuilder(
      future: limit,
      builder: (dialog, snapshot) {
        final s = S.of(dialog);
        return AlertDialog(
          title: Text(s.cacheManagement),
          scrollable: true,
          content: snapshot.hasData
              ? _CacheControls(snapshot.requireData)
              : Text(snapshot.hasError ? s.fetchFailed : s.calculating),
          actions: [TextButton(onPressed: () => Navigator.pop(dialog), child: Text(s.close))],
        );
      },
    ),
  );
}

class _CacheControls extends StatefulWidget {
  const _CacheControls(this.limit);
  final int limit;

  @override
  State<_CacheControls> createState() => _CacheControlsState();
}

class _CacheControlsState extends State<_CacheControls> {
  late int _limit = widget.limit;
  final _size = CacheService.getCacheSize();
  bool _busy = false;

  // Keep the original 20 nonlinear slider steps and existing limits.
  static const _steps = [
    100,
    190,
    280,
    370,
    460,
    550,
    640,
    730,
    820,
    910,
    1000,
    1400,
    1800,
    2200,
    2600,
    3000,
    3666,
    4333,
    5000,
    7620,
    10240,
  ];

  Future<void> _clear({required bool translations}) async {
    final s = S.of(context);
    if (!translations) {
      final confirmed = await showCommonConfirmationDialog(
        context: context,
        title: s.confirmClear,
        content: Text(s.confirmClearCacheMessage),
        confirmLabel: s.confirmClear,
        variant: ConfirmationDialogVariant.danger,
      );
      if (!confirmed || !mounted) return;
    }
    setState(() => _busy = true);
    try {
      if (translations) {
        await TranslationService().clearCache();
      } else {
        await CacheService.clearAllCache();
      }
      if (!mounted) return;
      SnackBarUtil.showSuccess(context, translations ? s.translationCacheCleared : s.cacheCleared);
      Navigator.pop(context);
    } catch (error) {
      if (!mounted) return;
      setState(() => _busy = false);
      SnackBarUtil.showError(context, s.clearCacheFailedWithError('$error'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final closest = _steps.reduce((a, b) => (a - _limit).abs() < (b - _limit).abs() ? a : b);
    return SizedBox(
      width: 400,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FutureBuilder(
            future: _size,
            builder: (_, snapshot) {
              if (!snapshot.hasData) return Text(snapshot.hasError ? s.fetchFailed : s.calculating);
              final bytes = snapshot.requireData;
              final usage = _limit > 0 ? (bytes / (_limit * 1024 * 1024)).clamp(0.0, 1.0) : 0.0;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(s.currentCache(formatBytes(bytes))),
                  Text('${s.cacheUsagePercent}: ${(usage * 100).toStringAsFixed(1)}%'),
                  LinearProgressIndicator(value: usage),
                ],
              );
            },
          ),
          const SizedBox(height: 16),
          Text('${s.cacheSizeLimit}: $_limit MB'),
          Slider(
            value: _steps.indexOf(closest).toDouble(),
            max: 20,
            divisions: 20,
            label: '$_limit MB',
            semanticFormatterCallback: (v) => '${s.cacheSizeLimit}: ${_steps[v.round()]} MB',
            onChanged: _busy ? null : (v) => setState(() => _limit = _steps[v.round()]),
            onChangeEnd: (v) => CacheService.setCacheSizeLimit(_steps[v.round()]),
          ),
          Text(s.autoCleanTitle, style: Theme.of(context).textTheme.titleSmall),
          Text(s.autoCleanDescription),
          const SizedBox(height: 12),
          if (_busy) const LinearProgressIndicator(),
          TextButton(
            onPressed: _busy ? null : () => _clear(translations: false),
            child: Text(s.clearCache, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ),
          TextButton(
            onPressed: _busy ? null : () => _clear(translations: true),
            child: Text(s.clearTranslationCache),
          ),
        ],
      ),
    );
  }
}
