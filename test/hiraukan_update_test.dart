import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kikoeru_flutter/src/services/hiraukan_update.dart';
import 'package:package_info_plus/package_info_plus.dart';

void main() {
  final digest = 'a' * 64;
  for (final channel in Distribution.values) {
    final beta = channel == Distribution.beta;
    final suffix = beta ? '-beta' : '';
    final package = beta ? 'com.noirero.hiraukan.beta' : 'com.noirero.hiraukan';
    final installedCode = beta ? 1800000000 : 3010002;
    final nextCode = beta ? installedCode + 1 : 3012000;
    final installed = PackageInfo(
      appName: beta ? 'Hiraukan Beta' : 'Hiraukan',
      packageName: package,
      version: '3.8.2$suffix',
      buildNumber: '$installedCode',
    );
    Map<String, dynamic> release({
      int? code,
      String version = '3.10.0',
      String abi = 'arm64-v8a',
      String? id,
      bool draft = false,
    }) => {
      'draft': draft,
      'prerelease': beta,
      'tag_name': 'v$version$suffix',
      'assets': [
        {
          'name':
              'Hiraukan${beta ? '-Beta' : ''}-android-arm64-v8a_${version.replaceAll('.', '')}.apk',
          'state': 'uploaded',
          'size': 123,
          'label': '${id ?? package}:$abi:${code ?? nextCode}:$digest',
          'digest': 'sha256:$digest',
        },
      ],
    };
    Future<UpdateResult> check(
      List<dynamic> releases, {
      int status = 200,
    }) => HiraukanUpdate.lookup(
      MockClient((request) async {
        expect(request.method, 'GET');
        expect(
          request.url.toString(),
          'https://api.github.com/repos/Noirero/Iraukan/releases?per_page=100&page=1',
        );
        expect(request.followRedirects, isFalse);
        expect(request.headers.containsKey('authorization'), isFalse);
        return http.Response(jsonEncode(releases), status);
      }),
      installed,
      channel,
    );

    group(channel.name, () {
      test('empty, draft and opposite channel have no release', () async {
        expect((await check([])).status, UpdateStatus.noRelease);
        expect(
          (await check([
            release(draft: true),
            {...release(), 'prerelease': !beta},
          ])).status,
          UpdateStatus.noRelease,
        );
      });
      test('checks later pages and fails on incomplete results', () async {
        for (final status in [200, 403]) {
          final pages = <String?>[];
          final result = await HiraukanUpdate.lookup(
            MockClient((request) async {
              pages.add(request.url.queryParameters['page']);
              if (pages.length == 1) {
                return http.Response(
                  jsonEncode(
                    List.filled(100, {'draft': false, 'prerelease': !beta}),
                  ),
                  200,
                );
              }
              return http.Response(jsonEncode([release()]), status);
            }),
            installed,
            channel,
          );
          expect(pages, ['1', '2']);
          expect(
            result.status,
            status == 200 ? UpdateStatus.available : UpdateStatus.failed,
          );
        }
      });
      test(
        'offers only a newer compatible build, even with unordered releases',
        () async {
          expect(
            await check([
              release(code: installedCode - 1, version: '3.8.1'),
              release(),
              release(code: installedCode, version: '3.8.2'),
            ]),
            (status: UpdateStatus.available, version: '3.10.0$suffix'),
          );
          for (final code in [installedCode - 1, installedCode]) {
            expect(
              (await check([
                release(
                  code: code,
                  version: code == installedCode ? '3.8.2' : '3.8.1',
                ),
              ])).status,
              UpdateStatus.current,
            );
          }
          expect(
            (await check([release(version: '3.8.1')])).status,
            UpdateStatus.failed,
          );
        },
      );
      test(
        'rejects wrong package, ABI, tag, digest and ambiguous APKs',
        () async {
          final asset = release()['assets'].single as Map;
          for (final invalid in [
            release(id: 'com.meteor.kikoeruflutter'),
            release(
              id: beta ? 'com.noirero.hiraukan' : 'com.noirero.hiraukan.beta',
            ),
            release(abi: 'x86_64'),
            release(code: 0),
            release(code: installedCode),
            release(code: beta ? 3012000 : 1800000001),
            release(version: '3.010.0'),
            release(version: '3.1000.0'),
            release(code: 2100000001),
            {...release(), 'tag_name': beta ? 'v3.10.0' : 'v3.10.0-beta'},
            {
              ...release(),
              'assets': [asset, asset],
            },
            {
              ...release(),
              'assets': [
                {...asset, 'size': 95 * 1024 * 1024 + 1},
              ],
            },
            {
              ...release(),
              'assets': [
                {...asset, 'digest': 'sha256:bad'},
              ],
            },
            {
              ...release(),
              'assets': [
                {...asset, 'name': 'foreign.apk'},
              ],
            },
            {
              ...release(),
              'assets': [
                {...asset, 'label': null},
              ],
            },
          ]) {
            expect((await check([invalid])).status, UpdateStatus.failed);
          }
        },
      );
      test('does not interpret errors as absence', () async {
        for (final status in [302, 403, 404, 429, 500]) {
          expect((await check([], status: status)).status, UpdateStatus.failed);
        }
        expect((await check([{}])).status, UpdateStatus.failed);
        expect(
          (await HiraukanUpdate.lookup(
            MockClient((_) async => throw http.ClientException('offline')),
            installed,
            channel,
          )).status,
          UpdateStatus.failed,
        );
      });
    });
  }
}
