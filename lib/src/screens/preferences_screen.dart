import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import 'llm_settings_screen.dart';
import '../models/audio_gain_settings.dart';
import '../models/audio_tap_playlist_mode.dart';
import '../models/sort_options.dart';
import '../providers/proxy_provider.dart';
import '../providers/settings_provider.dart';
import '../services/proxy_config.dart';
import '../services/vpn_controller.dart';
import 'vpn_screen.dart';
import '../utils/l10n_extensions.dart';
import '../utils/snackbar_util.dart';
import '../widgets/radio_option_group.dart';
import '../widgets/responsive_dialog.dart';
import '../widgets/settings_section.dart';
import '../widgets/settings_option_dialog.dart';
import '../widgets/sort_dialog.dart';
import '../widgets/confirmation_dialog.dart';
import '../widgets/common_input_dialog.dart';

Future<void> showAudioTapPlaylistModeDialog(
  BuildContext pageContext,
  WidgetRef ref,
) async {
  final currentMode = await ref
      .read(audioTapPlaylistModeProvider.notifier)
      .getMode();
  if (!pageContext.mounted) return;

  AudioTapPlaylistMode? selectedMode;
  await showDialog<void>(
    context: pageContext,
    builder: (dialogContext) => CommonOptionDialog<AudioTapPlaylistMode>(
      title: S.of(dialogContext).audioTapPlaylistMode,
      description: S.of(dialogContext).selectAudioTapPlaylistMode,
      icon: Icons.playlist_play,
      value: currentMode,
      options: [
        for (final mode in AudioTapPlaylistMode.values)
          RadioOption(
            value: mode,
            title: Text(mode.localizedName(dialogContext)),
            subtitle: Text(mode.localizedDescription(dialogContext)),
          ),
      ],
      onChanged: (value) async {
        selectedMode = value;
        await ref.read(audioTapPlaylistModeProvider.notifier).updateMode(value);
        return true;
      },
    ),
  );

  if (selectedMode != null && pageContext.mounted) {
    SnackBarUtil.showSuccess(
      pageContext,
      S.of(pageContext).setToValue(selectedMode!.localizedName(pageContext)),
    );
  }
}

void showSubtitleLibraryPriorityDialog(
  BuildContext pageContext,
  WidgetRef ref,
) {
  final currentPriority = ref.read(subtitleLibraryPriorityProvider);

  showDialog(
    context: pageContext,
    builder: (dialogContext) => CommonOptionDialog<SubtitleLibraryPriority>(
      title: S.of(dialogContext).subtitleLibraryPriority,
      icon: Icons.library_books,
      description: S.of(dialogContext).selectSubtitlePriority,
      value: currentPriority,
      options: [
        for (final priority in SubtitleLibraryPriority.values)
          RadioOption(
            value: priority,
            title: Text(priority.localizedName(dialogContext)),
            subtitle: Text(
              priority == SubtitleLibraryPriority.highest
                  ? S.of(dialogContext).subtitlePriorityHighestDesc
                  : S.of(dialogContext).subtitlePriorityLowestDesc,
            ),
          ),
      ],
      onChanged: (value) {
        ref
            .read(subtitleLibraryPriorityProvider.notifier)
            .updatePriority(value);
        SnackBarUtil.showSuccess(
          pageContext,
          S.of(pageContext).setToValue(value.localizedName(pageContext)),
        );
        return true;
      },
    ),
  );
}

void showDefaultSortDialog(BuildContext context, WidgetRef ref) {
  final currentSort = ref.read(defaultSortProvider);

  showDialog(
    context: context,
    builder: (context) => CommonSortDialog(
      title: S.of(context).defaultSortSettings,
      currentOption: currentSort.order,
      currentDirection: currentSort.direction,
      availableOptions: SortOrder.values
          .where((option) => option != SortOrder.updatedAt)
          .toList(),
      onSort: (option, direction) {
        ref
            .read(defaultSortProvider.notifier)
            .updateDefaultSort(option, direction);
        SnackBarUtil.showSuccess(context, S.of(context).defaultSortUpdated);
      },
      autoClose: false,
    ),
  );
}

void showTranslationSourceDialog(BuildContext pageContext, WidgetRef ref) {
  final currentSource = ref.read(translationSourceProvider);

  showDialog(
    context: pageContext,
    builder: (dialogContext) => CommonOptionDialog<TranslationSource>(
      title: S.of(dialogContext).translationSourceSettings,
      icon: Icons.translate,
      description: S.of(dialogContext).selectTranslationProvider,
      value: currentSource,
      options: [
        for (final source in TranslationSource.values)
          RadioOption(
            value: source,
            title: Text(source.localizedName(dialogContext)),
            subtitle: Text(
              _getTranslationSourceDescription(dialogContext, source),
            ),
          ),
      ],
      onChanged: (value) async {
        if (value == TranslationSource.llm) {
          final llmSettings = ref.read(llmSettingsProvider);
          if (llmSettings.apiKey.isEmpty) {
            final shouldConfigure = await showCommonConfirmationDialog(
              context: dialogContext,
              title: S.of(dialogContext).needsConfiguration,
              content: Text(S.of(dialogContext).llmConfigRequiredMessage),
              confirmLabel: S.of(dialogContext).goToConfigure,
              variant: ConfirmationDialogVariant.warning,
            );

            if (shouldConfigure && dialogContext.mounted) {
              final navigator = Navigator.of(dialogContext);
              navigator.pop();
              await navigator.push(
                MaterialPageRoute(
                  builder: (context) => const LLMSettingsScreen(),
                ),
              );

              final newSettings = ref.read(llmSettingsProvider);
              if (newSettings.apiKey.isNotEmpty && pageContext.mounted) {
                ref
                    .read(translationSourceProvider.notifier)
                    .updateSource(TranslationSource.llm);
                SnackBarUtil.showSuccess(
                  pageContext,
                  S.of(pageContext).autoSwitchedToLlm,
                );
              }
            }
            return false;
          }
        }

        ref.read(translationSourceProvider.notifier).updateSource(value);
        SnackBarUtil.showSuccess(
          pageContext,
          S.of(pageContext).setToValue(value.localizedName(pageContext)),
        );
        return true;
      },
    ),
  );
}

void showTranslationTargetLanguageDialog(
  BuildContext pageContext,
  WidgetRef ref,
) {
  final translationSource = ref.read(translationSourceProvider);
  final preferences = ref.read(translationLanguagePreferencesProvider);
  final customLanguageEnabled = translationSource == TranslationSource.llm;
  final currentLanguage = preferences.targetLanguage;
  final groupValue =
      currentLanguage == TranslationTargetLanguage.custom &&
          !customLanguageEnabled
      ? TranslationTargetLanguage.followApp
      : currentLanguage;
  const options = TranslationTargetLanguage.values;

  showDialog(
    context: pageContext,
    builder: (dialogContext) => CommonOptionDialog<TranslationTargetLanguage>(
      title: S.of(dialogContext).translationTargetLanguage,
      icon: Icons.language,
      description: S.of(dialogContext).selectTranslationTargetLanguage,
      value: groupValue,
      options: [
        for (final language in options)
          RadioOption(
            value: language,
            enabled:
                customLanguageEnabled ||
                language != TranslationTargetLanguage.custom,
            title: Text(
              _languageOptionLabel(
                dialogContext,
                language.localizedName(dialogContext),
                language == TranslationTargetLanguage.custom
                    ? preferences.customTargetLanguage
                    : null,
              ),
            ),
            subtitle:
                language == TranslationTargetLanguage.custom &&
                    !customLanguageEnabled
                ? Text(S.of(dialogContext).translationCustomTargetRequiresLlm)
                : null,
          ),
      ],
      onChanged: (value) async {
        if (value == TranslationTargetLanguage.custom &&
            !customLanguageEnabled) {
          return false;
        }
        if (value == TranslationTargetLanguage.custom) {
          final customLanguage = await _showCustomLanguageDialog(
            pageContext,
            title: S.of(pageContext).translationCustomTargetLanguage,
            initialValue: preferences.customTargetLanguage,
          );
          if (customLanguage == null) return false;
          await ref
              .read(translationLanguagePreferencesProvider.notifier)
              .updateCustomTargetLanguage(customLanguage);
        }

        await ref
            .read(translationLanguagePreferencesProvider.notifier)
            .updateTargetLanguage(value);
        if (!pageContext.mounted) return false;
        SnackBarUtil.showSuccess(
          pageContext,
          S.of(pageContext).setToValue(value.localizedName(pageContext)),
        );
        return true;
      },
    ),
  );
}

Future<String?> _showCustomLanguageDialog(
  BuildContext context, {
  required String title,
  required String initialValue,
}) async {
  final result = await showCommonTextInputDialog(
    context,
    title: title,
    labelText: S.of(context).translationCustomLanguageHint,
    hintText: S.of(context).translationCustomLanguageHint,
    confirmLabel: S.of(context).confirm,
    initialValue: initialValue,
    icon: Icons.language,
    validator: (value) =>
        value.isEmpty ? S.of(context).translationCustomLanguageHint : null,
  );
  return result?.trim().isEmpty == true ? null : result?.trim();
}

String _languageOptionLabel(
  BuildContext context,
  String label,
  String? customValue,
) {
  final trimmedValue = customValue?.trim();
  if (trimmedValue == null || trimmedValue.isEmpty) {
    return label;
  }
  return S.of(context).translationCustomLanguageLabel(trimmedValue);
}

/// 预加载阈值的当前展示文案
String preloadValueLabel(BuildContext context, PreloadNextSettings settings) {
  final s = S.of(context);
  switch (settings.mode) {
    case PreloadThresholdMode.off:
      return s.preloadOptionOff;
    case PreloadThresholdMode.seconds10:
      return s.preloadOptionSeconds(10);
    case PreloadThresholdMode.seconds20:
      return s.preloadOptionSeconds(20);
    case PreloadThresholdMode.seconds30:
      return s.preloadOptionSeconds(30);
    case PreloadThresholdMode.custom:
      return s.preloadCustomValueLabel(settings.customSeconds);
  }
}

void showPreloadThresholdDialog(BuildContext pageContext) {
  showDialog<void>(
    context: pageContext,
    builder: (_) => _PreloadThresholdDialog(pageContext: pageContext),
  );
}

String targetLanguageLabel(
  BuildContext context,
  TranslationLanguagePreferences preferences,
  bool customLanguageEnabled,
) {
  if (preferences.targetLanguage == TranslationTargetLanguage.custom &&
      !customLanguageEnabled) {
    return TranslationTargetLanguage.followApp.localizedName(context);
  }
  if (preferences.targetLanguage == TranslationTargetLanguage.custom &&
      preferences.customTargetLanguage.isNotEmpty) {
    return S
        .of(context)
        .translationCustomLanguageLabel(preferences.customTargetLanguage);
  }
  return preferences.targetLanguage.localizedName(context);
}

String _getTranslationSourceDescription(
  BuildContext context,
  TranslationSource source,
) {
  final s = S.of(context);
  switch (source) {
    case TranslationSource.freeOnline:
      return Localizations.localeOf(context).languageCode == 'id'
          ? 'Gratis dan online, tanpa kunci API.'
          : 'Free online translation without an API key.';
    case TranslationSource.google:
      return s.translationDescGoogle;
    case TranslationSource.youdao:
      return s.translationDescYoudao;
    case TranslationSource.microsoft:
      return s.translationDescMicrosoft;
    case TranslationSource.llm:
      return s.translationDescLlm;
  }
}

String networkProxyTitle(BuildContext context) => switch (Localizations.localeOf(context).languageCode) {
  'id' => 'Proksi jaringan',
  'en' => 'Network proxy',
  _ => S.of(context).proxySettingsOptional,
};

String incompleteProxyNotice(BuildContext context) =>
    Localizations.localeOf(context).languageCode == 'id'
        ? 'Konfigurasi belum lengkap. Masukkan alamat dan port proksi HTTP yang valid.'
        : 'Configuration incomplete. Enter a valid HTTP proxy address and port.';

Future<void> showProxySettingsDialog(BuildContext context, {TextEditingController? loginCookie}) {
  return showDialog<void>(
    context: context,
    builder: (_) => _ProxySettingsDialog(loginCookie: loginCookie),
  );
}

void showPageSizeDialog(BuildContext context, WidgetRef ref, int pageSize) {
  showDialog<void>(
    context: context,
    builder: (dialogContext) => CommonOptionDialog<int>(
      title: S.of(dialogContext).pageSizeSettings,
      icon: Icons.format_list_numbered,
      value: pageSize,
      options: [
        for (final value in [20, 40, 60, 100])
          RadioOption(value: value, title: Text(value.toString())),
      ],
      onChanged: (value) {
        ref.read(pageSizeProvider.notifier).updatePageSize(value);
        return true;
      },
    ),
  );
}

class AdvancedAudioScreen extends ConsumerWidget {
  const AdvancedAudioScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SettingsSubpageScaffold(
      title: Localizations.localeOf(context).languageCode == 'id'
          ? 'Audio lanjutan'
          : 'Advanced audio',
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          SettingsSectionList(
            children: [
              if (_supportsAudioGain(Theme.of(context).platform))
                const _AudioGainSettingsTile(),
              if (Theme.of(context).platform == TargetPlatform.android ||
                  Theme.of(context).platform == TargetPlatform.iOS)
                const _AudioHapticsSettingsTile(),
              // 仅在 Android, Windows 和 macOS 平台上显示音频直通设置
              if (Theme.of(context).platform == TargetPlatform.android ||
                  Theme.of(context).platform == TargetPlatform.windows ||
                  Theme.of(context).platform == TargetPlatform.macOS)
                SettingsSwitchTile(
                  icon: Icons.surround_sound,
                  title: S.of(context).audioPassthrough,
                  subtitle: Theme.of(context).platform == TargetPlatform.windows
                      ? S.of(context).audioPassthroughDescWindows
                      : Theme.of(context).platform == TargetPlatform.macOS
                      ? S.of(context).audioPassthroughDescMac
                      : S.of(context).audioPassthroughDescAndroid,
                  subtitleStyle: const TextStyle(fontSize: 12),
                  value: ref.watch(audioPassthroughProvider),
                  onChanged: (value) async {
                    if (value) {
                      final confirmed = await showCommonConfirmationDialog(
                        context: context,
                        title: S.of(context).warning,
                        content: Text(S.of(context).audioPassthroughWarning),
                        confirmLabel: S.of(context).confirm,
                        variant: ConfirmationDialogVariant.warning,
                      );

                      if (confirmed != true) return;
                    }

                    ref.read(audioPassthroughProvider.notifier).toggle(value);
                    if (context.mounted) {
                      SnackBarUtil.showSuccess(
                        context,
                        value
                            ? ((Theme.of(context).platform ==
                                          TargetPlatform.windows ||
                                      Theme.of(context).platform ==
                                          TargetPlatform.macOS)
                                  ? S.of(context).exclusiveModeEnabled
                                  : S.of(context).audioPassthroughEnabled)
                            : S.of(context).audioPassthroughDisabled,
                      );
                    }
                  },
                ),
            ],
          ),
        ],
      ),
    );
  }

  bool _supportsAudioGain(TargetPlatform platform) {
    return platform == TargetPlatform.android ||
        platform == TargetPlatform.iOS ||
        platform == TargetPlatform.windows ||
        platform == TargetPlatform.linux ||
        platform == TargetPlatform.macOS;
  }
}

class _AudioGainSettingsTile extends ConsumerWidget {
  const _AudioGainSettingsTile();

  String _valueLabel(double decibels) {
    if (decibels == 0) return '0 dB';
    final digits = decibels == decibels.roundToDouble() ? 0 : 1;
    final prefix = decibels > 0 ? '+' : '';
    return '$prefix${decibels.toStringAsFixed(digits)} dB';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(audioGainSettingsProvider);
    final notifier = ref.read(audioGainSettingsProvider.notifier);
    final passthroughEnabled = ref.watch(audioPassthroughProvider);
    final colorScheme = Theme.of(context).colorScheme;
    final platform = Theme.of(context).platform;
    final supportsPositiveGain = platform != TargetPlatform.iOS;
    final maxDecibels = supportsPositiveGain
        ? AudioGainSettings.maxDecibels
        : AudioGainSettings.defaultDecibels;
    final displayedDecibels = settings.decibels
        .clamp(AudioGainSettings.minDecibels, maxDecibels)
        .toDouble();

    return Column(
      children: [
        ListTile(
          leading: Icon(Icons.graphic_eq, color: colorScheme.primary),
          title: Text(S.of(context).audioGain),
          subtitle: Text(
            passthroughEnabled
                ? S.of(context).audioGainPassthroughDesc
                : supportsPositiveGain
                ? S.of(context).audioGainDesc
                : S.of(context).audioGainAttenuationDesc,
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(72, 0, 16, 12),
          child: Row(
            children: [
              Expanded(
                child: Slider(
                  value: displayedDecibels,
                  min: AudioGainSettings.minDecibels,
                  max: maxDecibels,
                  divisions:
                      ((maxDecibels - AudioGainSettings.minDecibels) /
                              AudioGainSettings.stepDecibels)
                          .round(),
                  label: _valueLabel(displayedDecibels),
                  onChanged: passthroughEnabled ? null : notifier.setDecibels,
                ),
              ),
              SizedBox(
                width: 58,
                child: Text(
                  _valueLabel(displayedDecibels),
                  textAlign: TextAlign.end,
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _AudioHapticsSettingsTile extends ConsumerWidget {
  const _AudioHapticsSettingsTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(audioHapticsSettingsProvider);
    final notifier = ref.read(audioHapticsSettingsProvider.notifier);
    final colorScheme = Theme.of(context).colorScheme;

    return Column(
      children: [
        ListTile(
          leading: Icon(Icons.vibration, color: colorScheme.primary),
          title: Text(S.of(context).audioHaptics),
          subtitle: Text(S.of(context).audioHapticsDesc),
          onTap: () => notifier.setEnabled(!settings.enabled),
          trailing: Switch(
            value: settings.enabled,
            onChanged: notifier.setEnabled,
          ),
        ),
        if (settings.enabled)
          Padding(
            padding: const EdgeInsets.fromLTRB(72, 0, 16, 12),
            child: Row(
              children: [
                Text(
                  S.of(context).audioHapticsIntensity,
                  style: const TextStyle(fontSize: 12),
                ),
                Expanded(
                  child: Slider(
                    value: settings.intensity,
                    min: AudioHapticsSettings.minIntensity,
                    max: AudioHapticsSettings.maxIntensity,
                    divisions: 8,
                    label: '${(settings.intensity * 100).round()}%',
                    onChanged: notifier.setIntensity,
                  ),
                ),
                SizedBox(
                  width: 44,
                  child: Text(
                    '${(settings.intensity * 100).round()}%',
                    textAlign: TextAlign.end,
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _PreloadThresholdDialog extends ConsumerStatefulWidget {
  const _PreloadThresholdDialog({required this.pageContext});

  final BuildContext pageContext;

  @override
  ConsumerState<_PreloadThresholdDialog> createState() =>
      _PreloadThresholdDialogState();
}

class _PreloadThresholdDialogState
    extends ConsumerState<_PreloadThresholdDialog> {
  late final TextEditingController _controller;
  late PreloadThresholdMode _selectedMode;
  late int _customSeconds;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    final settings = ref.read(preloadNextSettingsProvider);
    _controller = TextEditingController(
      text: settings.customSeconds.toString(),
    );
    _selectedMode = settings.mode;
    _customSeconds = settings.customSeconds;
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  int? _validatedSeconds(BuildContext context) {
    final value = int.tryParse(_controller.text.trim());
    if (value == null ||
        value < PreloadNextSettings.minSeconds ||
        value > PreloadNextSettings.maxSeconds) {
      _errorText = S.of(context).preloadCustomInputRangeError;
      return null;
    }
    _errorText = null;
    return value;
  }

  Future<bool> _saveCustomSeconds(BuildContext context) async {
    final value = _validatedSeconds(context);
    if (value == null) return false;

    _customSeconds = value;
    final notifier = ref.read(preloadNextSettingsProvider.notifier);
    await notifier.updateCustomSeconds(value);
    await notifier.updateMode(PreloadThresholdMode.custom);
    return mounted;
  }

  Future<void> _closeDialog() async {
    final accepted = _selectedMode == PreloadThresholdMode.custom
        ? await _saveCustomSeconds(context)
        : true;
    if (!accepted) {
      if (mounted) setState(() {});
      return;
    }
    if (!mounted) return;

    Navigator.of(context).pop();
    final pageContext = widget.pageContext;
    if (!pageContext.mounted) return;
    final updated = ref.read(preloadNextSettingsProvider);
    SnackBarUtil.showSuccess(
      pageContext,
      S.of(pageContext).setToValue(preloadValueLabel(pageContext, updated)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return ResponsiveDialog(
      maxWidth: 520,
      titlePadding: const EdgeInsets.fromLTRB(20, 14, 8, 0),
      contentPadding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      title: Row(
        children: [
          Icon(Icons.fast_forward, size: 22, color: colorScheme.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              S.of(context).preloadNextTitle,
              style: Theme.of(
                context,
              ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600),
            ),
          ),
          IconButton(
            onPressed: _closeDialog,
            icon: const Icon(Icons.close),
            tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
          ),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
            child: Text(
              S.of(context).selectPreloadThreshold,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          CompactRadioOptionGroup<PreloadThresholdMode>(
            groupValue: _selectedMode,
            options: [
              RadioOption(
                value: PreloadThresholdMode.off,
                title: Text(PreloadThresholdMode.off.localizedName(context)),
              ),
              RadioOption(
                value: PreloadThresholdMode.seconds10,
                title: Text(
                  PreloadThresholdMode.seconds10.localizedName(context),
                ),
              ),
              RadioOption(
                value: PreloadThresholdMode.seconds20,
                title: Text(
                  PreloadThresholdMode.seconds20.localizedName(context),
                ),
              ),
              RadioOption(
                value: PreloadThresholdMode.seconds30,
                title: Text(
                  PreloadThresholdMode.seconds30.localizedName(context),
                ),
              ),
              RadioOption(
                value: PreloadThresholdMode.custom,
                title: Text(PreloadThresholdMode.custom.localizedName(context)),
                subtitle: _selectedMode == PreloadThresholdMode.custom
                    ? Text(
                        S.of(context).preloadCustomValueLabel(_customSeconds),
                      )
                    : null,
              ),
            ],
            onChanged: (value) async {
              setState(() => _selectedMode = value);
              if (value != PreloadThresholdMode.custom) {
                await ref
                    .read(preloadNextSettingsProvider.notifier)
                    .updateMode(value);
              }
            },
          ),
          if (_selectedMode == PreloadThresholdMode.custom) ...[
            const SizedBox(height: 8),
            TextField(
              controller: _controller,
              autofocus: true,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: settingsDialogInputDecoration(
                context,
                labelText: S.of(context).preloadCustomInputTitle,
                helperText: S.of(context).preloadCustomInputHint,
                errorText: _errorText,
                prefixIcon: const Icon(Icons.timer_outlined),
              ),
              textInputAction: TextInputAction.done,
              onChanged: (_) {
                if (_errorText != null) {
                  setState(() => _errorText = null);
                }
              },
              onSubmitted: (_) async {
                await _saveCustomSeconds(context);
                if (mounted) setState(() {});
              },
            ),
          ],
        ],
      ),
    );
  }
}

class _ProxySettingsDialog extends ConsumerStatefulWidget {
  const _ProxySettingsDialog({this.loginCookie});
  final TextEditingController? loginCookie;

  @override
  ConsumerState<_ProxySettingsDialog> createState() =>
      _ProxySettingsDialogState();
}

class _ProxySettingsDialogState extends ConsumerState<_ProxySettingsDialog> {
  late final TextEditingController _controller;
  late final FocusNode _focusNode;
  late ProxyMode _proxyMode;

  @override
  void initState() {
    super.initState();
    final settings = ref.read(proxySettingsProvider);
    _controller = TextEditingController(text: settings.address);
    _focusNode = FocusNode();
    _proxyMode = settings.mode;
    VpnController.instance.addListener(_vpnChanged);
  }

  void _vpnChanged() {
    if (VpnController.instance.wanted) _resetDraft();
    setState(() {});
  }

  void _resetDraft() {
    final settings = ref.read(proxySettingsProvider);
    _proxyMode = settings.mode;
    _controller.text = settings.address;
  }

  @override
  void dispose() {
    VpnController.instance.removeListener(_vpnChanged);
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  Future<bool> _applyMode() async {
    if (VpnController.instance.wanted) return false;
    final manual = _proxyMode == ProxyMode.manual;
    final address = manual ? ProxyConfig.normalizeAddress(_controller.text) : null;
    if (manual && address == null) return false;
    if (address != null && !_focusNode.hasFocus && _controller.text != address) {
      _controller.text = address;
    }
    final active = ref.read(proxySettingsProvider);
    if (active.mode == _proxyMode && (!manual || active.address == address)) return true;
    return ref.read(proxySettingsProvider.notifier).setMode(_proxyMode, address: address);
  }

  Future<void> _closeDialog() async {
    _focusNode.unfocus();
    final accepted = VpnController.instance.wanted || await _applyMode();
    if (mounted && accepted && ModalRoute.of(context)?.isCurrent == true) {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final login = widget.loginCookie != null;
    final locked = VpnController.instance.wanted;
    final id = Localizations.localeOf(context).languageCode == 'id';
    return ResponsiveDialog(
      maxWidth: 520,
      titlePadding: const EdgeInsets.fromLTRB(20, 14, 8, 0),
      contentPadding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      title: Row(
        children: [
          Icon(login ? Icons.tune : Icons.vpn_lock_outlined, size: 22, color: colorScheme.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              login ? S.of(context).loginAdvancedSettings : networkProxyTitle(context),
              style: Theme.of(
                context,
              ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600),
            ),
          ),
          IconButton(
            onPressed: _closeDialog,
            icon: const Icon(Icons.close),
            tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
          ),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (login && Platform.isAndroid)
            VpnTile(onReturn: () {
              if (mounted) setState(_resetDraft);
            }),
          Text(id
              ? 'Mengatur koneksi HTTP yang didukung. Beberapa pemutar dan browser menggunakan jalur tersendiri.'
              : 'Configures supported HTTP connections. Some players and browsers use separate network routes.'),
          if (locked)
            Text(vpnProxyNotice(context))
          else
          CompactRadioOptionGroup<ProxyMode>(
            groupValue: _proxyMode,
            options: [
              for (final mode in ProxyMode.values)
                RadioOption(
                  value: mode,
                  title: Text(mode.localizedName(context)),
                  subtitle: Text(mode.localizedDescription(context)),
                ),
            ],
            onChanged: (value) async {
              setState(() {
                _proxyMode = value;
                _controller.text = ref.read(proxySettingsProvider).address;
              });
              await _applyMode();
            },
          ),
          if (!locked && _proxyMode == ProxyMode.manual) ...[
            const SizedBox(height: 8),
            TextField(
              controller: _controller,
              focusNode: _focusNode,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.done,
              decoration: settingsDialogInputDecoration(
                context,
                labelText: S.of(context).proxyAddress,
                hintText: '127.0.0.1:7890',
                helperText: S.of(context).proxyAddressFormat,
                errorText: ProxyConfig.normalizeAddress(_controller.text) == null
                    ? incompleteProxyNotice(context) : null,
                prefixIcon: const Icon(Icons.dns_outlined),
              ).copyWith(errorMaxLines: 4),
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _applyMode(),
              onTapOutside: (_) async {
                _focusNode.unfocus();
                await _applyMode();
              },
            ),
          ],
          if (login) ...[
            const SizedBox(height: 16),
            TextField(
              controller: widget.loginCookie,
              decoration: settingsDialogInputDecoration(
                context,
                labelText: 'Cookie',
                prefixIcon: const Icon(Icons.security_outlined),
              ),
              textInputAction: TextInputAction.done,
            ),
          ],
        ],
      ),
    );
  }
}
