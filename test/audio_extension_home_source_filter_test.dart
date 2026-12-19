import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kikoeru_flutter/src/extensions/audio_extension_provider.dart';
import 'package:kikoeru_flutter/src/extensions/audio_extension_registry.dart';
import 'package:kikoeru_flutter/src/providers/auth_provider.dart';
import 'package:kikoeru_flutter/src/providers/subtitle_library_provider.dart';
import 'package:kikoeru_flutter/src/providers/works_provider.dart';
import 'package:kikoeru_flutter/src/services/kikoeru_api_service.dart'
    hide kikoeruApiServiceProvider;
import 'package:kikoeru_flutter/src/sources/asmr18_source_adapter.dart';
import 'package:kikoeru_flutter/src/sources/hentai_asmr_source_adapter.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_models.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_provider.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_registry.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Subtitles extends SubtitleLibraryNotifier {
  @override
  Future<void> refresh() async {}
}

class _Api extends KikoeruApiService {
  bool fail = false;

  @override
  Future<Map<String, dynamic>> getWorks({
    int page = 1,
    int pageSize = 40,
    String? order,
    String? sort,
    int? subtitle,
    int? seed,
  }) async {
    if (fail) throw StateError('offline');
    return {
      'works': [
        {'id': 123456, 'title': 'Test'},
      ],
      'pagination': {'totalCount': 1},
    };
  }
}

void main() {
  for (final source in [HomeSourceFilter.hentaiAsmr, HomeSourceFilter.asmrOne]) {
    test('Home ${source.name} refresh replaces results and exposes failure', () async {
      SharedPreferences.setMockInitialValues({});
      final api = _Api();
      final stalled = Completer<RequestInterceptorHandler>();
      var delayNext = false;
      final codes = [
        100000,
        100009,
        100008,
        100007,
        100006,
        ...List.generate(35, (i) => 100010 + i),
      ];
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (req, handler) {
              if (delayNext) {
                delayNext = false;
                stalled.complete(handler);
                return;
              }
              if (api.fail) return handler.reject(DioException(requestOptions: req));
              handler.resolve(
                Response<String>(
                  requestOptions: req,
                  statusCode: 200,
                  data: codes.map((id) => '<a href="/RJ$id.html">Work</a>').join(),
                ),
              );
            },
          ),
        );
      final container = ProviderContainer(
        overrides: [
          currentUserProvider.overrideWithValue(null),
          kikoeruApiServiceProvider.overrideWithValue(api),
          subtitleLibraryProvider.overrideWith((_) => _Subtitles()),
          audioExtensionRegistryProvider.overrideWithValue(AudioExtensionRegistry([])),
          unifiedSourceServiceProvider.overrideWithValue(
            UnifiedSourceService(
              adapters: [HentaiAsmrSourceAdapter(dio: dio)],
              registry: UnifiedSourceRegistry.instance,
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      final notifier = container.read(worksProvider.notifier);
      await Future<void>.delayed(Duration.zero);
      final ready = Completer<void>();
      container.listen(worksProvider, (prev, next) {
        if (prev?.isLoading == true && !next.isLoading && !ready.isCompleted) ready.complete();
      });
      notifier.setSourceFilter(source);
      await ready.future;
      WorksState feed() => container.read(worksProvider);
      expect(feed().works, isNotEmpty);
      if (source == HomeSourceFilter.hentaiAsmr) {
        expect(feed().works.take(5).map((w) => w.id), codes.take(5));
        delayNext = true;
        final earlier = notifier.refresh();
        final handler = await stalled.future;
        codes.insert(0, 100099);
        await notifier.refresh();
        handler.resolve(
          Response<String>(
            requestOptions: RequestOptions(path: '/'),
            statusCode: 200,
            data: '<a href="/RJ987654.html">Late</a>',
          ),
        );
        await earlier;
        expect(feed().works.take(5).map((w) => w.id), codes.take(5));
        expect(UnifiedSourceRegistry.instance.bundleFor(987654), isNull);
      }
      api.fail = true;
      await notifier.refresh();
      expect(feed().works, isEmpty);
      expect(feed().rawWorks, isEmpty);
      expect(feed().hasLoaded, isFalse);
      expect(feed().sourceHealth[source.unifiedSource], UnifiedSourceHealth.broken);
      expect(feed().error, isNotNull);
    });
  }

  test('ASMR+18 exposes independent catalog category filters', () {
    expect(
      Asmr18CatalogCategory.values.map((value) => value.id),
      <String>['all', 'boys', 'girls', 'allages'],
    );
    expect(Asmr18CatalogCategory.boys.label, 'Boys');
    expect(Asmr18CatalogCategory.girls.label, 'Girls');
  });


  test('disabled audio extensions are removed from Home source choices', () {
    const enabled = <String>{
      'miyorare.audio.hentai_asmr',
      'miyorare.audio.ero_voice',
    };

    final choices = availableHomeSourceFilters(enabled);

    expect(choices, contains(HomeSourceFilter.all));
    expect(choices, isNot(contains(HomeSourceFilter.asmrOne)));
    expect(choices, contains(HomeSourceFilter.hentaiAsmr));
    expect(choices, contains(HomeSourceFilter.eroVoice));
  });

  test('source filters map to their audio extension ids', () {
    expect(
      HomeSourceFilter.asmrOne.extensionId,
      'miyorare.audio.asmr_one',
    );
    expect(
      HomeSourceFilter.hentaiAsmr.extensionId,
      'miyorare.audio.hentai_asmr',
    );
    expect(
      HomeSourceFilter.japaneseAsmr.extensionId,
      'miyorare.audio.japanese_asmr',
    );
    expect(
      HomeSourceFilter.asmr18.extensionId,
      'miyorare.audio.asmr18',
    );
    expect(
      HomeSourceFilter.eroVoice.extensionId,
      'miyorare.audio.ero_voice',
    );
    expect(
      HomeSourceFilter.asmrHentaiNet.extensionId,
      'miyorare.audio.asmr_hentai_net',
    );
    expect(HomeSourceFilter.all.extensionId, isNull);
  });
}
