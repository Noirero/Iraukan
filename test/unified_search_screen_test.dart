import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kikoeru_flutter/src/extensions/audio_extension_install_provider.dart';
import 'package:kikoeru_flutter/src/extensions/audio_extension_provider.dart';
import 'package:kikoeru_flutter/src/models/work.dart';
import 'package:kikoeru_flutter/src/screens/unified_search_screen.dart';
import 'package:kikoeru_flutter/src/sources/source_adapter.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_models.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_provider.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_registry.dart';
import 'package:kikoeru_flutter/src/sources/unified_source_service.dart';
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
}) {
  return SourceSearchPage(
    items: [
      for (final title in titles)
        SourceWorkCandidate(
          work: Work(id: 1, title: title),
          ref: UnifiedSourceRef(
            source: source,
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
