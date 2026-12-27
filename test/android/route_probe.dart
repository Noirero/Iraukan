// Debug entry point for the disposable API 36 emulator only. All destinations
// are synthetic. The test observes routing before a TLS session is established.
import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:kikoeru_flutter/src/services/browser_transfer.dart';
import 'package:kikoeru_flutter/src/services/hls_transfer.dart';
import 'package:kikoeru_flutter/src/services/proxy_config.dart';
import 'package:kikoeru_flutter/src/services/user_scripts.dart';
import 'package:kikoeru_flutter/src/services/vpn_route.dart';
import 'package:kikoeru_flutter/src/sources/ero_voice_source_adapter.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_models.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = KikoFluHttpOverrides();
  ProxyConfig.mode = ProxyMode.direct;
  VpnRoute.blocked = false;
  const probe = MethodChannel('test/routes');
  probe.setMethodCallHandler((call) async {
    if (call.method == 'catalog') {
      final dio = Dio();
      dio.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
        final feed = options.uri.path.startsWith('/feeds/');
        options.path = 'https://192.0.2.${feed ? 11 : 12}/';
        handler.next(options);
      }));
      final adapter = EroVoiceSourceAdapter(dio: dio);
      final media = Dio()..interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
        options.path = options.uri.path.endsWith('.m3u8') ? 'https://192.0.2.15/' : 'https://192.0.2.16/';
        handler.next(options);
      }));
      final url = Uri.https('v.weeab0o.xyz', '/fixture.m3u8');
      final session = HlsSession(UnifiedSourceKind.japaneseAsmr, url, const {}, CancelToken(), client: media);
      unawaited(_send(session.load()));
      unawaited(_send(session.segment(HlsPlaylist([
        (url: url.resolve('fixture.ts'), ms: 1000, key: null, iv: null),
      ], 0, null, 0, null), 0)));
      unawaited(_send(adapter.search(keyword: '', page: 1, pageSize: 1)));
      unawaited(_send(adapter.loadDetail(const UnifiedSourceRef(
        source: UnifiedSourceKind.eroVoice,
        localId: 'fixture',
        detailUrl: 'https://e.erovoice.us/fixture',
      ))));
    } else if (call.method == 'package') {
      final root = await Directory.systemTemp.createTemp('hls-audio');
      try {
        final input = File('${root.path}/partial');
        // 43 silent AAC-LC frames at 44.1 kHz, stereo, with ADTS headers.
        await input.writeAsBytes([
          for (var i = 0; i < 43; i++)
            ...[0xff, 0xf1, 0x50, 0x80, 0x01, 0xbf, 0xfc, 0x21, 0x10, 0x04, 0x60, 0x8c, 0x1c],
        ]);
        await packageHls(input, File('${root.path}/audio.m4a'), 998, CancelToken());
        try {
          await packageHls(input, File('${root.path}/short.m4a'), 5000, CancelToken());
          return false;
        } on HlsFailure catch (e) {
          return e == HlsFailure.corrupt;
        }
      } finally {
        await root.delete(recursive: true);
      }
    } else {
      final file = await File('${Directory.systemTemp.path}/${call.method}.part').create(exclusive: true);
      unawaited(_send(transferBrowserFile(
        client: Dio(),
        source: Uri.https(call.method == 'outside' ? 'download.test' : '192.0.2.14', '/audio.wav'),
        file: file,
        name: 'audio.wav',
        expected: null,
        validator: null,
        allowed: (_) => false,
        saveValidator: (_) {},
        cancel: CancelToken(),
        progress: (_, _) {},
      )));
    }
  });
  unawaited(probe.invokeMethod<void>('ready', [
    for (final phase in ['start', 'end', 'idle'])
      ...(UserScript.parse('''
// ==UserScript==
// @name Test $phase
// @match *://*/*
// @exclude https://timing.test/private/*
// @exclude /^https:\\/\\/timing\\.test\\/(?!open|muted|private\\/).*/
// @run-at document-$phase
// @require https://cdn.test/phase.js
// @grant GM_setValue
// @grant GM_getValue
// @grant unsafeWindow
// ==/UserScript==
if (unsafeWindow !== window || (phase !== "start" && unsafeWindow.pageValue() !== 42)) throw Error();
GM_setValue("phase",phase);
(unsafeWindow.events ??= []).push(GM_getValue("phase") + ":" + document.readyState);
''')
        ..selected.add('timing.test')
        ..libraries['https://cdn.test/phase.js'] = ScriptLibrary('const phase="$phase";')
        ..enabled = true).rules(),
  ]));
}

Future<void> _send(Future<dynamic> request) async {
  try {
    await request;
  } catch (_) {
    // Neither the packet sink nor the ClientHello listener serves content.
    // RouteTest asserts receipt independently for every client.
  }
}
