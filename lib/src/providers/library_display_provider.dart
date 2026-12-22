import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/storage_service.dart';
import '../utils/persistent_enum_preference.dart';

enum LibrarySelector {
  badge('Lencana sumber', 'Source badges'),
  shelves('Dua rak', 'Two shelves'),
  capsule('Sakelar kapsul', 'Capsule switch'),
  doors('Pintu dua sisi', 'Double doors');

  const LibrarySelector(this.id, this.en);
  final String id, en;
}

enum LibraryLayout {
  large('Grid besar', 'Large grid', Icons.grid_view_rounded),
  dense('Grid rapat', 'Dense grid', Icons.grid_on_rounded),
  list('Daftar', 'List', Icons.view_list_rounded),
  cover('Cover saja', 'Covers only', Icons.image_outlined);

  const LibraryLayout(this.id, this.en, this.icon);
  final String id, en;
  final IconData icon;
  LibraryLayout get next => values[(index + 1) % values.length];
}

class LibraryChoice<T extends Enum> extends Notifier<T> {
  LibraryChoice(this.key, this.values);
  final String key;
  final List<T> values;

  @override
  T build() {
    final saved = StorageService.getString(key);
    final preference = PersistentEnumPreference(key: key, values: values, fallback: values.first);
    listenSelf((_, value) => preference.save(value));
    return values.where((v) => v.name == saved).firstOrNull ?? values.first;
  }

  void select(T value) => state = value;
}

NotifierProvider<LibraryChoice<T>, T> _choice<T extends Enum>(String key, List<T> values) =>
    NotifierProvider(() => LibraryChoice(key, values));

enum LibraryRegion { local, online }

enum LibraryTags { compact, expanded }

final libraryRegionProvider = _choice('library_region', LibraryRegion.values);
final librarySelectorProvider = _choice('library_selector', LibrarySelector.values);
final libraryLayoutProvider = _choice('library_layout', LibraryLayout.values);
final libraryTagsProvider = _choice('library_tags', LibraryTags.values);
