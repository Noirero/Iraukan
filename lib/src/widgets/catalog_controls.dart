import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../sources/catalog_filter.dart';

class CatalogControls extends ConsumerWidget {
  const CatalogControls({super.key, this.count, this.hidden = false});

  final int? count;
  final bool hidden;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final filter = ref.watch(catalogFilterProvider);
    final id = Localizations.localeOf(context).languageCode == 'id';
    final suffix = filter == CatalogFilter.all ? '' : ' ${filter.name.toUpperCase()}';
    final label = id
        ? '$count karya$suffix dimuat'
        : '$count$suffix ${count == 1 ? 'work' : 'works'} loaded';
    final explanation = id
        ? 'Angka ini menghitung karya berbeda yang sudah dimuat dan lolos filter. '
              'Ini bukan jumlah seluruh katalog. Membuka halaman berikutnya bisa menambah angka ini.'
        : 'This counts distinct works loaded so far that match your filters. '
              'It is not the full catalog size. Loading another page can increase this number.';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 6,
          children: [
            for (final option in CatalogFilter.values)
              ChoiceChip(
                label: Text(
                  option == CatalogFilter.all ? (id ? 'Semua' : 'All') : option.name.toUpperCase(),
                ),
                selected: filter == option,
                onSelected: (_) => ref.read(catalogFilterProvider.notifier).state = option,
              ),
          ],
        ),
        if (hidden)
          Text(
            id
                ? 'SFW menyembunyikan sumber khusus dewasa yang dipilih. Pilih sumber lain atau Semua.'
                : 'SFW hides a selected adult-only source. Choose another source or All.',
          ),
        if (count != null)
          TextButton(
            onPressed: () => showDialog<void>(
              context: context,
              builder: (context) => AlertDialog(
                scrollable: true,
                title: Text(label),
                content: Text(explanation),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: Text(id ? 'Tutup' : 'Close'),
                  ),
                ],
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(child: Text(label)),
                const SizedBox(width: 6),
                Icon(
                  Icons.info_outline,
                  size: 18,
                  semanticLabel: id ? 'Tentang jumlah karya' : 'About this count',
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class CatalogRetry extends StatelessWidget {
  const CatalogRetry({super.key, required this.partial, required this.onRetry});

  final bool partial;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final id = Localizations.localeOf(context).languageCode == 'id';
    return Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(
          partial
              ? (id
                    ? 'Hasil sebagian. Beberapa sumber tidak tersedia.'
                    : 'Partial results. Some sources are unavailable.')
              : (id ? 'Gagal memuat karya.' : 'Could not load works.'),
        ),
        TextButton(onPressed: onRetry, child: Text(id ? 'Coba lagi' : 'Retry')),
      ],
    );
  }
}
