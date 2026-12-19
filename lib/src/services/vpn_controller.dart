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
  bool get wanted => phase != VpnPhase.off;
  bool get direct => ProxyConfig.mode == ProxyMode.direct;
  int _revision = 0;

  Future<void> initialize() async {
    channel.setMethodCallHandler((call) async {
      if (call.method == 'changed' && (!busy || call.arguments['state'] == 'failed')) {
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

  Future<void> _close() async {
    VpnRoute.close();
    _clearIp();
    final downloads = DownloadService.instance;
    await Future.wait([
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

  Future<void> _apply(Map state, {bool allowOff = false, bool connecting = false}) async {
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
    if (on &&
        (connecting || phase == VpnPhase.connected) &&
        direct &&
        profiles.containsKey(selected) &&
        ip != null &&
        InternetAddress.tryParse(ip!) != null &&
        RegExp(r'^[A-Z]{2}$').hasMatch(country!) &&
        DateTime.now().difference(checked!).abs() < const Duration(seconds: 90)) {
      phase = VpnPhase.connected;
    } else if (state['state'] == 'off' && allowOff) {
      phase = VpnPhase.off;
    } else {
      await _fail(reason ?? 'interrupted');
      return;
    }
    VpnRoute.blocked = false;
    notifyListeners();
  }

  Future<void> run(String action, {String? id, String? name}) async {
    if (busy) return;
    final change = action == 'connect' || action == 'off';
    if (action == 'connect' && (!direct || !profiles.containsKey(id))) return;
    if (action == 'check' && (!direct || VpnRoute.blocked)) return;
    if (wanted && id == selected && action == 'delete') {
      problem = 'active';
      notifyListeners();
      return;
    }
    _revision++;
    busy = true;
    problem = null;
    checking = action == 'check' || action == 'connect';
    if (checking) _clearIp();
    if (change) {
      phase = VpnPhase.connecting;
      reason = null;
    }
    notifyListeners();
    try {
      if (change) await _close();
      final state = await channel.invokeMapMethod(action, {
        if (id != null) 'id': id,
        if (name != null) 'name': name,
      });
      await _apply(state!, allowOff: action == 'off' || !wanted, connecting: action == 'connect');
    } catch (error) {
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
