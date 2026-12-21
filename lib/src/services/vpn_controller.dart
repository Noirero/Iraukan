import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'audio_player_service.dart';
import 'download_service.dart';
import 'proxy_config.dart';
import 'vpn_route.dart';

enum VpnPhase { off, connecting, connected, failed }

/// One controller per application, independent of account and settings routes.
class VpnController extends ChangeNotifier {
  static final instance = VpnController();
  static const channel = MethodChannel('com.meteor.kikoeruflutter/vpn');

  VpnPhase phase = Platform.isAndroid ? VpnPhase.failed : VpnPhase.off;
  Map<String, String> profiles = {};
  String selected = '';
  String? ip, country, reason, problem;
  DateTime? checked;
  bool busy = false, checking = false;
  // Failed keeps the user's network guard, but is not a live tunnel.
  bool get wanted => phase != VpnPhase.off;
  bool get direct => ProxyConfig.mode == ProxyMode.direct;
  int _revision = 0;
  static const _proofLifetime = Duration(seconds: 90);
  Timer? _expiry;
  Future<void>? _notificationClose;

  bool _externalOff(Map state) =>
      state['state'] == 'off' && (state['revoked'] == true || state['notificationOff'] == true);

  Future<void> initialize() async {
    channel.setMethodCallHandler((call) async {
      if (call.method == 'changed' && (phase != VpnPhase.connecting ||
          call.arguments['state'] == 'failed' || _externalOff(call.arguments as Map))) {
        _revision++;
        await _apply(call.arguments as Map);
      }
    });
    await refresh(initial: true);
  }

  Future<void> refresh({bool initial = false}) async {
    if (busy) return;
    final revision = ++_revision;
    try {
      final state = await channel.invokeMapMethod('status');
      if (_revision == revision) await _apply(state!, allowOff: initial || !wanted, connecting: initial);
    } catch (_) {
      if (_revision == revision) await _fail('interrupted');
    }
  }

  void _clearIp() {
    ip = country = null;
    checked = null;
  }

  Future<void> _close({bool requireVpn = false}) async {
    _expiry?.cancel();
    VpnRoute.close();
    _clearIp();
    final downloads = DownloadService.instance;
    await Future.wait([
      // Record intent before waiting for media and download shutdown. Do not
      // request permission or unbind the old route until all three succeed.
      if (requireVpn) channel.invokeMethod<void>('require'),
      downloads.pauseTasks(downloads.tasks.map((t) => t.id)),
      AudioPlayerService.stopForRouteChange(),
    ]);
  }

  Future<void> _fail(String code) async {
    phase = VpnPhase.failed;
    reason = code;
    _clearIp();
    if (!VpnRoute.blocked) {
      try {
        await _close();
      } catch (_) {
        reason = 'service';
      }
    }
    notifyListeners();
  }

  Future<void> _apply(Map state, {bool allowOff = false, bool connecting = false, String? requested}) async {
    if (state['state'] == 'disconnecting') {
      phase = VpnPhase.connecting;
      checking = false;
      // A probe can finish during native teardown. Pause only once and
      // consume the result when Android confirms the route has gone away.
      _notificationClose ??= _close();
      _notificationClose!.ignore();
      notifyListeners();
      return;
    }
    final pendingClose = _notificationClose;
    _notificationClose = null;
    if (_externalOff(state)) {
      if (wanted) {
        final revision = _revision;
        final closing = pendingClose ?? _close();
        phase = VpnPhase.off;
        checking = false;
        reason = null;
        notifyListeners();
        try {
          await closing;
        } catch (_) {
          problem = 'service';
          notifyListeners();
          return;
        }
        if (_revision != revision) return;
      }
      allowOff = true;
    }
    final expected = requested ?? (connecting ? null : selected);
    if (state['profiles'] is Map) {
      profiles = Map<String, String>.from(state['profiles'] as Map);
      selected = state['selected'] as String;
    }
    problem = state['problem'] as String?;
    reason = state['reason'] as String?;
    _clearIp();
    final on = state['state'] == 'connected';
    if (state['ip'] is String && state['country'] is String && state['checked'] is int) {
      ip = state['ip'];
      country = state['country'];
      checked = DateTime.fromMillisecondsSinceEpoch(state['checked']);
    }
    final age = checked == null ? _proofLifetime : DateTime.now().difference(checked!).abs();
    if (on &&
        (connecting || phase == VpnPhase.connected) &&
        direct &&
        (expected == null || selected == expected) &&
        profiles.containsKey(selected) &&
        ip != null &&
        InternetAddress.tryParse(ip!) != null &&
        RegExp(r'^[A-Z]{2}$').hasMatch(country!) &&
        age < _proofLifetime) {
      phase = VpnPhase.connected;
      // A lost platform callback or stalled probe must not leave the previous
      // result on screen or keep the gate open indefinitely.
      _expiry?.cancel();
      _expiry = Timer(_proofLifetime - age, () => unawaited(_fail('interrupted')));
    } else if (state['state'] == 'off' && allowOff) {
      _expiry?.cancel();
      phase = VpnPhase.off;
    } else {
      await _fail(reason ?? 'interrupted');
      return;
    }
    VpnRoute.blocked = false;
    notifyListeners();
  }

  Future<void> run(String action, {String? id, String? name}) async {
    if (busy || _notificationClose != null) return;
    final change = action == 'connect' || action == 'off';
    if (action == 'connect' && (!direct || !profiles.containsKey(id))) return;
    if (action == 'check' && (!direct || VpnRoute.blocked)) return;
    if (wanted && id == selected && action == 'delete') {
      problem = 'active';
      notifyListeners();
      return;
    }
    final revision = ++_revision;
    busy = true;
    problem = null;
    checking = action == 'check' || action == 'connect';
    if (checking) _clearIp();
    if (change) {
      phase = VpnPhase.connecting;
      reason = null;
    }
    try {
      final closing = change ? _close(requireVpn: action == 'connect') : null;
      notifyListeners();
      if (closing != null) await closing;
      if (action == 'connect' && _revision != revision) return;
      final state = await channel.invokeMapMethod(action, {
        if (id != null) 'id': id,
        if (name != null) 'name': name,
      });
      // External shutdown also supersedes stale profile-operation snapshots.
      if (_revision != revision && (change || action == 'check' || !wanted || _notificationClose != null)) return;
      await _apply(
        state!,
        allowOff: action == 'off' || !wanted,
        connecting: action == 'connect',
        requested: action == 'connect' ? id : null,
      );
    } catch (error) {
      if (_revision != revision && (change || action == 'check')) return;
      final code = error is PlatformException ? error.code : 'service';
      if (change || (checking && wanted)) {
        await _fail(code);
      } else {
        problem = code;
      }
    } finally {
      checking = busy = false;
      notifyListeners();
    }
  }
}
