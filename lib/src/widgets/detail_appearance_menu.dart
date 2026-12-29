import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/library_display_provider.dart';
import '../providers/work_detail_display_provider.dart';
import 'extension_detail_header.dart';
import 'radio_option_group.dart';
import 'settings_option_dialog.dart';

typedef AppearanceChoice = ({IconData icon, String title, String value, VoidCallback open});

List<AppearanceChoice> appearanceChoices(
  BuildContext context,
  WidgetRef ref, {
  bool includeTags = false,
}) {
  final id = Localizations.localeOf(context).languageCode == 'id';
  final style = ref.watch(detailStyleProvider);
  AppearanceChoice choice<T extends Enum>(
    IconData icon,
    String title,
    NotifierProvider<LibraryChoice<T>, T> provider,
    List<T> values,
    String Function(T) label,
  ) {
    final current = ref.watch(provider);
    return (
      icon: icon,
      title: title,
      value: label(current),
      open: () => showDialog<void>(
        context: context,
        builder: (_) => CommonOptionDialog<T>(
          title: title,
          icon: icon,
          value: current,
          options: [for (final v in values) RadioOption(value: v, title: Text(label(v)))],
          onChanged: (value) {
            if (context.mounted) ref.read(provider.notifier).select(value);
            return true;
          },
        ),
      ),
    );
  }

  return [
    (
      icon: Icons.view_quilt_outlined,
      title: id ? 'Gaya halaman detail' : 'Detail page style',
      value: id ? style.id : style.en,
      open: () async {
        final next = await previewDetailStyle(context, style);
        if (next != null && context.mounted) ref.read(detailStyleProvider.notifier).select(next);
      },
    ),
    choice(
      Icons.view_week_outlined,
      id ? 'Gaya pemilih Koleksi' : 'Library selector style',
      librarySelectorProvider,
      LibrarySelector.values,
      (v) => id ? v.id : v.en,
    ),
    choice(
      Icons.grid_view,
      id ? 'Mode tampilan karya lokal' : 'Local work layout',
      libraryLayoutProvider,
      LibraryLayout.values,
      (v) => id ? v.id : v.en,
    ),
    if (includeTags)
      choice(
        Icons.sell_outlined,
        id ? 'Tag karya lokal' : 'Local work tags',
        libraryTagsProvider,
        LibraryTags.values,
        (v) => v == LibraryTags.compact
            ? (id ? 'Ringkas' : 'Compact')
            : (id ? 'Tampilkan semua' : 'Show all'),
      ),
  ];
}

class DetailAppearanceMenu extends ConsumerWidget {
  const DetailAppearanceMenu({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final choices = appearanceChoices(context, ref);
    return PopupMenuButton<VoidCallback>(
      icon: const Icon(Icons.more_vert),
      onSelected: (open) => open(),
      itemBuilder: (_) => [
        for (final item in choices)
          PopupMenuItem(
            value: item.open,
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(item.icon),
              title: Text(item.title),
              subtitle: Text(item.value),
            ),
          ),
      ],
    );
  }
}
