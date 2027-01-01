import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/proxy_config.dart';
import '../services/vpn_controller.dart';

/// 代理设置（UI 层状态）
class ProxySettings {
  final ProxyMode mode;
  final bool enabled;
  final String address;

  const ProxySettings({this.mode = ProxyMode.system, this.address = ''})
    : enabled = mode != ProxyMode.direct;

  bool get incomplete => mode == ProxyMode.manual && address.isEmpty;

  ProxySettings copyWith({ProxyMode? mode, String? address}) {
    return ProxySettings(
      mode: mode ?? this.mode,
      address: address ?? this.address,
    );
  }
}

/// 代理设置 Notifier：修改后同步持久化到 [ProxyConfig]
class ProxySettingsNotifier extends StateNotifier<ProxySettings> {
  ProxySettingsNotifier()
    : super(
        ProxySettings(mode: ProxyConfig.mode, address: ProxyConfig.address),
      );

  Future<bool> setMode(ProxyMode value, {String? address}) async {
    if (VpnController.instance.wanted) return false;
    final input = address ?? state.address;
    final normalized = ProxyConfig.normalizeAddress(input);
    if (normalized == null && (value == ProxyMode.manual || input.trim().isNotEmpty)) return false;
    final saving = ProxyConfig.saveMode(value, normalized ?? '');
    state = state.copyWith(mode: value, address: ProxyConfig.address);
    await saving;
    if (value == ProxyMode.system) {
      await ProxyConfig.refreshSystemProxy();
    }
    return true;
  }

  /// Compatibility API for the old two-state settings UI.
  @Deprecated('Use setMode instead')
  Future<void> setEnabled(bool value) async {
    await setMode(value ? ProxyMode.manual : ProxyMode.direct);
  }

  Future<bool> setAddress(String value) => setMode(state.mode, address: value);
}

final proxySettingsProvider =
    StateNotifierProvider<ProxySettingsNotifier, ProxySettings>(
  (ref) => ProxySettingsNotifier(),
);
