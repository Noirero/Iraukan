import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';

import 'download_service.dart';
import 'ero_voice_file.dart';
import 'script_pattern.dart';
import 'user_scripts.dart';
import 'vpn_route.dart';

/// Untrusted UTF-8 input. Never install, follow arbitrary redirects or run
/// code while fetching a preview.
class ScriptSource {
  const ScriptSource(this.text, [this.origin]);
  final String text;
  final Uri? origin;

  static Future<String> _read(Stream<List<int>> stream, {int limit = UserScript.limit, bool preserveBom = false}) async {
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in stream) {
      if (bytes.length + chunk.length > limit) throw UserScript.tooLarge;
      bytes.add(chunk);
    }
    try {
      final raw = bytes.takeBytes();
      return (preserveBom && raw.length >= 3 && raw[0] == 239 && raw[1] == 187 && raw[2] == 191
          ? '\ufeff' : '') + utf8.decode(raw);
    } on FormatException {
      throw const ScriptProblem('Sumber bukan teks UTF-8.', 'Source is not UTF-8 text.');
    }
  }

  static Future<ScriptSource?> pick({bool bundle = false}) async {
    final file = (await FilePicker.platform.pickFiles(withReadStream: true))?.files.singleOrNull;
    if (file == null) return null;
    if (bundle && !file.name.toLowerCase().endsWith('.json')) throw const FormatException();
    if (!bundle && !file.name.toLowerCase().endsWith('.user.js')) {
      throw const ScriptProblem('Pilih file dengan akhiran .user.js.', 'Select a file ending in .user.js.');
    }
    final limit = bundle ? 8 * UserScript.limit : UserScript.limit;
    if (file.size > limit) throw UserScript.tooLarge;
    final stream = file.readStream ?? (file.path == null ? null : File(file.path!).openRead());
    if (stream == null) throw const ScriptProblem('File tidak dapat dibaca.', 'File is not readable.');
    return ScriptSource(await _read(stream, limit: limit));
  }

  static Uri publicUrl(String value, {bool library = false}) {
    final url = Uri.tryParse(value.trim());
    if (url == null || value.length > 2048 || value.contains(r'\') || !ScriptPattern.site(url.host) ||
        (url.hasQuery && !(library && RegExp(r'^(?:v|ver|version|updated)=[0-9.]{1,32}$').hasMatch(url.query))) ||
        url.hasFragment ||
        RegExp(r'(?:token|session|cookie|auth|password|signature|config|jsessionid|api[_-]?key|bearer|sig)[/=:;]',
            caseSensitive: false).hasMatch(url.pathSegments.join('/')) ||
        !EroVoiceFile.fileHost(url) || !DownloadService.instance.acceptsPublicUrl(url.toString())) {
      throw const ScriptProblem('Gunakan URL HTTPS publik tanpa akun, parameter, atau fragmen.',
          'Use a public HTTPS URL without credentials, query or fragment.');
    }
    return url;
  }

  static Future<ScriptSource> fetch(String input, Future<Dio> Function() createClient,
      {bool greasyFork = false, bool library = false}) async {
    var url = publicUrl(input, library: library);
    final page = !library && url.host == 'greasyfork.org'
        ? RegExp(r'^/(?:[a-zA-Z-]+/)?scripts/([1-9]\d{0,11})(?:-[^/]*)?/?$').firstMatch(url.path) : null;
    if (!library && page == null && (!url.path.toLowerCase().endsWith('.user.js') ||
        (greasyFork && url.host != 'update.greasyfork.org'))) {
      throw const ScriptProblem('Tempel tautan langsung .user.js atau halaman script GreasyFork.',
          'Paste a direct .user.js link or a GreasyFork script page.');
    }
    VpnRoute.requireOpen();
    final client = await createClient();
    Future<String> get(Uri uri) async {
      VpnRoute.requireOpen();
      final response = await client.getUri<ResponseBody>(uri, options: Options(
        responseType: ResponseType.stream, followRedirects: false, receiveDataWhenStatusError: false,
        validateStatus: (status) => status == 200, headers: {'Accept-Encoding': 'identity'},
      ));
      if ((int.tryParse(response.headers.value('content-length') ?? '') ?? 0) > UserScript.limit) {
        throw UserScript.tooLarge;
      }
      return _read(response.data!.stream, preserveBom: library);
    }

    try {
      if (page != null) {
        final id = page[1]!;
        final metadata = jsonDecode(await get(Uri.https('api.greasyfork.org', '/scripts/$id.json')));
        if (metadata is! Map || metadata['id'].toString() != id || metadata['code_url'] is! String) {
          throw const ScriptProblem('ID GreasyFork tidak cocok.', 'GreasyFork script ID mismatch.');
        }
        url = publicUrl(metadata['code_url']);
        if (url.host != 'update.greasyfork.org' || !url.path.startsWith('/scripts/$id/') ||
            !url.path.endsWith('.user.js')) {
          throw const ScriptProblem('Sumber GreasyFork tidak cocok.', 'Unexpected GreasyFork source.');
        }
      }
      final text = await get(url).timeout(const Duration(seconds: 30));
      if (library && (text.trim().isEmpty || text.trimLeft().startsWith('<') || text.contains('\x00'))) {
        throw const ScriptProblem('Pustaka bukan kode JavaScript.', 'Expected a JavaScript library.');
      }
      return ScriptSource(text, url);
    } on DioException catch (error) {
      final code = error.response?.statusCode;
      if (code == null) rethrow;
      throw ScriptProblem('Host menjawab $code. Gunakan tautan langsung tanpa pengalihan.',
          'Host returned $code. Use a direct link without redirects.');
    } finally {
      client.close(force: true);
    }
  }
}
