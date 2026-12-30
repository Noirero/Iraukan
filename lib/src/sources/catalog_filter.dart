import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/work.dart';
import '../utils/age_rating.dart';
import 'unified_source_models.dart';
import 'unified_source_registry.dart';

// Discovery is session-scoped. Library, history and playback never read this.
final catalogFilterProvider = StateProvider((ref) => CatalogFilter.all);

enum CatalogFilter {
  all,
  sfw,
  nsfw;

  // HentaiASMR advertises an erotic audio archive and an R18 index.
  // Neither ASMR+18 nor JapaneseASMR is an adult-only catalog.
  bool allows(UnifiedSourceKind? source) => this != sfw || source != UnifiedSourceKind.hentaiAsmr;

  bool accepts(Work work) {
    if (this == all) return true;
    if (UnifiedSourceRegistry.sourceForUrl(work.sourceUrl) == UnifiedSourceKind.hentaiAsmr) {
      return this == nsfw;
    }
    final level = AgeRatingFormatter.level(work.age);
    return switch (this) {
      all => true,
      sfw => level == AgeRatingLevel.general,
      nsfw => level == AgeRatingLevel.r18,
    };
  }
}
