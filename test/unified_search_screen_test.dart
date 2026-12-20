import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:kikoeru_flutter/l10n/app_localizations.dart';
import 'package:kikoeru_flutter/src/extensions/audio_extension_install_provider.dart';
import 'package:kikoeru_flutter/src/extensions/audio_extension_provider.dart';
import 'package:kikoeru_flutter/src/models/work.dart';
import 'package:kikoeru_flutter/src/providers/local_collections_provider.dart';
import 'package:kikoeru_flutter/src/screens/local_collection_add_work_screen.dart';
import 'package:kikoeru_flutter/src/screens/unified_search_screen.dart';
import 'package:kikoeru_flutter/src/services/storage_service.dart';
import 'package:kikoeru_flutter/src/sources/catalog_filter.dart';
import 'package:kikoeru_flutter/src/sources/source_adapter.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_models.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_provider.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_registry.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_service.dart';
import 'package:kikoeru_flutter/src/widgets/catalog_controls.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _first = UnifiedSourceKind.asmrOne;
const _second = UnifiedSourceKind.hentaiAsmr;

class _Adapter extends Fake implements UnifiedSourceAdapter {
  _Adapter(this.kind);

  @override
  final UnifiedSourceKind kind;
  final calls = <(String, int)>[];
  Future<SourceSearchPage> Function(String, int)? respond;

  @override
  Future<SourceSearchPage> search({
    required String keyword,
    required int page,
    required int pageSize,
  }) async {
    calls.add((keyword, page));
    return respond == null
        ? result(kind, ['$keyword $page ${kind.label}'], more: page == 1)
        : respond!(keyword, page);
  }
}

SourceSearchPage result(
  UnifiedSourceKind source,
  List<String> titles, {
  bool more = false,
  String? age,
  String? code,
}) {
  return SourceSearchPage(
    items: [
      for (final title in titles)
        SourceWorkCandidate(
          work: Work(id: 1, title: title, age: age),
          ref: UnifiedSourceRef(
            source: source,
            canonicalId: code,
            localId: title,
            detailUrl: 'https://example.invalid/${Uri.encodeComponent(title)}',
          ),
        ),
    ],
    totalCount: titles.length,
    hasMore: more,
  );
}

Future<SourceSearchPage> unavailable(String _, int __) async {
  throw StateError('fixture source unavailable');
}

Future<void> show(
  WidgetTester tester,
  List<UnifiedSourceAdapter> adapters,
) async {
  tester.view.physicalSize = const Size(900, 1200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final service = UnifiedSourceService(
    adapters: adapters,
    registry: UnifiedSourceRegistry.instance,
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        unifiedSourceServiceProvider.overrideWithValue(service),
        audioExtensionInstallProvider.overrideWith(
          (_) => AudioExtensionInstallController(
            [],
            initialInstalled: adapters.map((a) => a.kind.extensionId).toSet(),
          ),
        ),
      ],
      child: const MaterialApp(home: UnifiedSearchScreen()),
    ),
  );
}

Future<void> submit(WidgetTester tester, String text) async {
  await tester.enterText(find.byType(TextField), text);
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pump();
}

Future<void> tap(WidgetTester tester, String text) async {
  await tester.tap(find.text(text));
  await tester.pump();
}

Future<void> filter(WidgetTester tester, UnifiedSourceKind source) async {
  await tester.tap(find.widgetWithText(FilterChip, source.label));
  await tester.pump();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    UnifiedSourceRegistry.instance.clear();
  });

  group('collection search', () {
    late Directory dir;
    setUpAll(() async {
      SharedPreferences.setMockInitialValues({});
      dir = await Directory.systemTemp.createTemp('hiraukan_picker_');
      Hive.init(dir.path);
      await StorageService.init();
    });
    tearDownAll(() async {
      await Hive.close();
      await dir.delete(recursive: true);
    });

    testWidgets('filters new results without changing saved works', (tester) async {
      final adult = _Adapter(_second);
      final general = _Adapter(_first)
        ..respond = (_, __) async => result(_first, ['Rain'], age: 'general', code: 'RJ123456');
      final container = ProviderContainer(overrides: [
        unifiedSourceServiceProvider.overrideWithValue(UnifiedSourceService(
          adapters: [general, adult],
          registry: UnifiedSourceRegistry.instance,
        )),
        audioExtensionInstallProvider.overrideWith((_) => AudioExtensionInstallController(
          [], initialInstalled: {_first.extensionId, _second.extensionId},
        )),
      ]);
      addTearDown(container.dispose);
      final collections = container.read(localCollectionsProvider.notifier);
      final saved = await collections.create('Library');
      const prior = Work(id: 123457, title: 'Saved', age: 'R18');
      await collections.addWork(saved.id, prior);
      container.read(catalogFilterProvider.notifier).state = CatalogFilter.sfw;
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp(home: LocalCollectionAddWorkScreen(collectionId: saved.id)),
      ));
      await submit(tester, 'rain');
      expect(adult.calls, isEmpty);
      expect(find.text(_second.label), findsNothing);
      expect(find.text('1 SFW work loaded'), findsOneWidget);
      expect(collections.contains(saved.id, prior), isTrue);
      await tester.tap(find.byTooltip('Add to collection'));
      await tester.pumpAndSettle();
      expect(container.read(localCollectionsProvider).collections.single.works, hasLength(2));
      await tap(tester, 'NSFW');
      expect(find.text('Rain'), findsNothing);
      expect(container.read(localCollectionsProvider).collections.single.works, hasLength(2));
    });
  });

  for (final id in [true, false]) {
    testWidgets(
      'loaded count help, large text and narrow ${id ? 'Indonesian' : 'English'} layout',
      (tester) async {
        tester.view.physicalSize = const Size(320, 620);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              locale: Locale(id ? 'id' : 'en'),
              supportedLocales: S.supportedLocales,
              localizationsDelegates: S.localizationsDelegates,
              theme: id ? ThemeData.dark() : ThemeData.light(),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: const TextScaler.linear(2)),
                child: child!,
              ),
              home: const Scaffold(body: CatalogControls(count: 32)),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.text(id ? '32 karya dimuat' : '32 works loaded'),
          findsOneWidget,
        );
        await tap(tester, 'SFW');
        expect(
          find.text(id ? '32 karya SFW dimuat' : '32 SFW works loaded'),
          findsOneWidget,
        );
        await tester.tap(find.byIcon(Icons.info_outline));
        await tester.pumpAndSettle();
        expect(
          find.textContaining(
            id ? 'bukan jumlah seluruh katalog' : 'not the full catalog',
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'changing content during search cancels old rows and hides the selected adult source',
    (tester) async {
      final pending = Completer<SourceSearchPage>();
      final first = _Adapter(_first)
        ..respond = (_, __) async =>
            result(_first, ['safe work'], age: 'general');
      final adult = _Adapter(_second)..respond = (_, __) => pending.future;
      await show(tester, [first, adult]);
      await filter(tester, _second);
      await submit(tester, 'rain');
      await tap(tester, 'SFW');
      pending.complete(result(_second, ['late adult'], age: 'R18'));
      await tester.pumpAndSettle();
      expect(find.text('late adult'), findsNothing);
      expect(find.text(_second.label), findsNothing);
      expect(find.textContaining('SFW hides'), findsOneWidget);
      expect(first.calls, isEmpty);
      await tap(tester, 'All sources');
      await tester.pumpAndSettle();
      expect(find.text('safe work'), findsOneWidget);
      expect(adult.calls, [('rain', 1)]);
      await tap(tester, 'NSFW');
      await tester.pumpAndSettle();
      expect(find.text('safe work'), findsNothing);
      expect(find.text('late adult'), findsOneWidget);
    },
  );

  testWidgets(
    'partial first-page retry preserves good works through a second failure',
    (tester) async {
      final first = _Adapter(_first)
        ..respond = (_, __) async => result(_first, ['first work']);
      final second = _Adapter(_second)..respond = unavailable;
      await show(tester, [first, second]);
      await submit(tester, 'rain');
      first.respond = unavailable;
      await tap(tester, 'Retry');
      expect(find.text('first work'), findsOneWidget);
      expect(find.text('Some sources failed'), findsOneWidget);
      second.respond = (_, __) async => result(_second, ['second work']);
      await tap(tester, 'Retry');
      expect(find.text('first work'), findsOneWidget);
      expect(find.text('second work'), findsOneWidget);
      expect(find.text('2 works loaded'), findsOneWidget);
      expect(second.calls, List.filled(3, ('rain', 1)));
    },
  );

  testWidgets('partial search and source labels fit a narrow screen at 200%', (
    tester,
  ) async {
    final source = _Adapter(_first)
      ..respond = (_, __) async => result(_first, ['Rain']);
    await show(tester, [source, _Adapter(_second)..respond = unavailable]);
    tester.view.physicalSize = const Size(320, 540);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    await submit(tester, 'rain');
    await tester.pumpAndSettle();
    expect(find.text('Some sources failed'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Rain'),
      100,
      scrollable: find.descendant(
        of: find.byType(ListView),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Rain'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a later mirror adds a badge without counting a second work', (tester) async {
    const code = 'RJ01766491';
    final first = _Adapter(_first)
      ..respond = (_, page) async =>
          result(_first, page == 1 ? ['Rain'] : [], code: code, more: page == 1);
    final second = _Adapter(_second)
      ..respond = (_, page) async =>
          result(_second, page == 2 ? ['Rain'] : [], code: code, more: page == 1);
    await show(tester, [first, second]);
    await submit(tester, 'rain');
    await tap(tester, 'Load more');
    expect(find.text('1 work loaded'), findsOneWidget);
    expect(find.text('ASMR.one · HentaiASMR'), findsOneWidget);
    await filter(tester, _first);
    expect(find.text('ASMR.one · HentaiASMR'), findsNothing);
    expect(find.text('Rain'), findsOneWidget);
  });

  testWidgets('pagination uses rain while the field contains draft sleep', (
    tester,
  ) async {
    final source = _Adapter(_first);
    await show(tester, [source]);
    await submit(tester, 'rain');
    await tester.enterText(find.byType(TextField), 'sleep');
    await tap(tester, 'Load more');
    expect(source.calls, [('rain', 1), ('rain', 2)]);
    expect(find.text('rain 2 ASMR.one'), findsOneWidget);
  });

  testWidgets('submitting sleep during rain pagination replaces the results', (
    tester,
  ) async {
    final secondPage = Completer<SourceSearchPage>();
    final source = _Adapter(_first)
      ..respond = (word, page) async {
        if (page == 2) return secondPage.future;
        return result(_first, ['$word result'], more: true);
      };
    await show(tester, [source]);
    await submit(tester, 'rain');
    await tap(tester, 'Load more');
    await tester.enterText(find.byType(TextField), 'sleep');
    await tester.tap(find.byTooltip('Search'));
    await tester.pump();
    secondPage.complete(result(_first, ['stale page two']));
    await tester.pump();
    expect(source.calls, [('rain', 1), ('rain', 2), ('sleep', 1)]);
    expect(find.text('sleep result'), findsOneWidget);
    expect(find.text('rain result'), findsNothing);
    expect(find.text('stale page two'), findsNothing);
    expect(find.text('Load more'), findsOneWidget);
  });

  testWidgets('filter applies immediately to the submitted query during load', (
    tester,
  ) async {
    final pending = Completer<SourceSearchPage>();
    final first = _Adapter(_first)..respond = (_, __) => pending.future;
    final second = _Adapter(_second);
    await show(tester, [first, second]);
    await submit(tester, 'rain');
    await tester.enterText(find.byType(TextField), 'unsent');
    await filter(tester, _second);
    expect(second.calls, [('rain', 1), ('rain', 1)]);
    expect(first.calls, [('rain', 1)]);
    expect(find.text('rain 1 ${_second.label}'), findsOneWidget);
    pending.complete(result(_first, ['obsolete']));
    await tester.pump();
    expect(find.text('obsolete'), findsNothing);
  });

  testWidgets('rapid submits and filters discard older results and failures', (
    tester,
  ) async {
    final lateRain = Completer<SourceSearchPage>();
    final lateSleep = Completer<SourceSearchPage>();
    final first = _Adapter(_first)..respond = (_, __) => lateRain.future;
    final second = _Adapter(_second)
      ..respond = (word, page) async {
        if (word == 'sleep') return lateSleep.future;
        return result(_second, ['$word selected']);
      };
    await show(tester, [first, second]);
    await submit(tester, 'rain');
    await filter(tester, _second);
    await submit(tester, 'sleep');
    await tap(tester, 'All sources');
    await filter(tester, _second);
    await submit(tester, 'wind');
    expect(find.text('wind selected'), findsOneWidget);
    lateSleep.completeError(StateError('obsolete error'));
    lateRain.complete(result(_first, ['obsolete work']));
    await tester.pump();
    expect(find.text('wind selected'), findsOneWidget);
    expect(find.text('obsolete work'), findsNothing);
    expect(
      UnifiedSourceRegistry.instance.bundleForCanonical(
        'source:${_first.id}:obsolete work',
      ),
      isNull,
    );
    expect(find.text('Search failed'), findsNothing);
    expect(find.text('Some sources failed'), findsNothing);
    expect(second.calls, [
      ('rain', 1),
      ('rain', 1),
      ('sleep', 1),
      ('sleep', 1),
      ('sleep', 1),
      ('wind', 1),
    ]);
    expect(first.calls, [('rain', 1), ('sleep', 1)]);
  });

  testWidgets(
    'all-source pagination failure preserves results and retries page 2',
    (tester) async {
      var fail = true;
      final source = _Adapter(_first)
        ..respond = (_, page) async {
          if (page == 1) return result(_first, ['first work'], more: true);
          if (fail) throw StateError('temporary page failure');
          return result(_first, ['first work', 'second work'], more: true);
        };
      await show(tester, [source]);
      await submit(tester, 'rain');
      await tap(tester, 'Load more');
      expect(find.text('first work'), findsOneWidget);
      expect(find.text('No results'), findsNothing);
      expect(find.text('Could not load more results'), findsOneWidget);
      fail = false;
      await tester.enterText(find.byType(TextField), 'sleep');
      await tap(tester, 'Retry');
      expect(source.calls, [('rain', 1), ('rain', 2), ('rain', 2)]);
      expect(find.text('first work'), findsOneWidget);
      expect(find.text('second work'), findsOneWidget);
      await tap(tester, 'Load more');
      expect(source.calls.last, ('rain', 3));
    },
  );

  testWidgets('partial pagination keeps valid results while retrying page 2', (
    tester,
  ) async {
    var fail = true;
    final first = _Adapter(_first)
      ..respond = (_, page) async => result(_first, [
        page == 1 ? 'first work' : 'second work',
      ], more: page == 1);
    final second = _Adapter(_second)
      ..respond = (_, page) async {
        if (page == 1) return result(_second, []);
        if (fail) throw StateError('temporary page failure');
        return result(_second, ['recovered work']);
      };
    await show(tester, [first, second]);
    await submit(tester, 'rain');
    await tap(tester, 'Load more');
    expect(find.text('first work'), findsOneWidget);
    expect(find.text('second work'), findsOneWidget);
    expect(find.text('Some sources failed'), findsOneWidget);
    fail = false;
    await tap(tester, 'Retry');
    expect(first.calls, [('rain', 1), ('rain', 2), ('rain', 2)]);
    expect(second.calls, first.calls);
    expect(find.text('second work'), findsOneWidget);
    expect(find.text('recovered work'), findsOneWidget);
    expect(find.text('Retry'), findsNothing);
  });

  testWidgets('no active sources do not show an empty result', (tester) async {
    await show(tester, []);
    await submit(tester, 'rain');
    expect(find.text('No audio sources are enabled yet.'), findsOneWidget);
    expect(find.text('No results'), findsNothing);
    expect(find.text('Search failed'), findsNothing);
  });

  testWidgets('all sources failed shows retry for the applied query', (
    tester,
  ) async {
    final source = _Adapter(_first)..respond = unavailable;
    await show(tester, [source, _Adapter(_second)..respond = unavailable]);
    await submit(tester, 'rain');
    expect(find.text('Search failed'), findsOneWidget);
    expect(find.text('No results'), findsNothing);
    source.respond = null;
    await tester.enterText(find.byType(TextField), 'sleep');
    await tap(tester, 'Retry');
    expect(source.calls, [('rain', 1), ('rain', 1)]);
    expect(find.text('rain 1 ASMR.one'), findsOneWidget);
  });

  for (final hasResult in [true, false]) {
    testWidgets('partial failure is explicit with results=$hasResult', (
      tester,
    ) async {
      final healthy = _Adapter(_second)
        ..respond = (_, __) async =>
            result(_second, [if (hasResult) 'healthy work']);
      await show(tester, [_Adapter(_first)..respond = unavailable, healthy]);
      await submit(tester, 'rain');
      expect(find.text('Some sources failed'), findsOneWidget);
      expect(
        find.text('healthy work'),
        hasResult ? findsOneWidget : findsNothing,
      );
      expect(find.text('No results'), findsNothing);
      expect(find.text('Search failed'), findsNothing);
    });
  }

  testWidgets('all sources healthy and empty shows no results', (tester) async {
    _Adapter empty(UnifiedSourceKind kind) =>
        _Adapter(kind)..respond = (_, __) async => result(kind, []);
    await show(tester, [empty(_first), empty(_second)]);
    await submit(tester, 'rain');
    expect(find.text('No results'), findsOneWidget);
    expect(find.text('Search failed'), findsNothing);
    expect(find.text('Retry'), findsNothing);
  });

  testWidgets('an empty healthy page can still offer more results', (
    tester,
  ) async {
    final source = _Adapter(_first)
      ..respond = (_, page) async => page == 1
          ? result(_first, [], more: true)
          : result(_first, ['later work']);
    await show(tester, [source]);
    await submit(tester, 'rain');
    expect(find.text('No results'), findsOneWidget);
    await tap(tester, 'Load more');
    expect(source.calls, [('rain', 1), ('rain', 2)]);
    expect(find.text('later work'), findsOneWidget);
  });

  testWidgets(
    'submitting blank clears results and invalidates a pending page',
    (tester) async {
      final pending = Completer<SourceSearchPage>();
      final source = _Adapter(_first)
        ..respond = (_, page) async => page == 1
            ? result(_first, ['rain work'], more: true)
            : pending.future;
      await show(tester, [source]);
      await submit(tester, 'rain');
      await tap(tester, 'Load more');
      await submit(tester, '  ');
      pending.complete(result(_first, ['old page']));
      await tester.pump();
      await filter(tester, _first);
      expect(source.calls, [('rain', 1), ('rain', 2)]);
      expect(find.text('Search across Hiraukan'), findsOneWidget);
      expect(find.text('rain work'), findsNothing);
      expect(find.text('old page'), findsNothing);
      expect(find.text('Load more'), findsNothing);
    },
  );
}
