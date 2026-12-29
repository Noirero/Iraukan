import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/work.dart';
import '../providers/local_collections_provider.dart';
import '../sources/unified_source_models.dart';
import '../sources/unified_source_registry.dart';
import '../widgets/privacy_blur_cover.dart';
import 'unified_search_screen.dart';

/// Only the result action differs from regular discovery. The saved collection
/// itself is never filtered.
class LocalCollectionAddWorkScreen extends ConsumerWidget {
  const LocalCollectionAddWorkScreen({
    super.key,
    required this.collectionId,
  });

  final String collectionId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final id = Localizations.localeOf(context).languageCode == 'id';
    final collection = ref.watch(localCollectionsProvider).collections
        .where((item) => item.id == collectionId)
        .firstOrNull;
    return UnifiedSearchScreen(
      pickerTitle: collection == null
          ? (id ? 'Tambah Karya' : 'Add Works')
          : (id ? 'Tambah ke ${collection.name}' : 'Add to ${collection.name}'),
      pickerMessage: id
          ? 'Karya yang kamu pilih disimpan sebagai snapshot lokal di koleksi ini.'
          : 'Selected works are stored as local snapshots inside this collection.',
      resultBuilder: (work) => _ResultTile(work: work, collectionId: collectionId),
    );
  }
}

class _ResultTile extends ConsumerWidget {
  const _ResultTile({
    required this.work,
    required this.collectionId,
  });

  final Work work;
  final String collectionId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final id = Localizations.localeOf(context).languageCode == 'id';
    final state = ref.watch(localCollectionsProvider);
    final notifier = ref.read(localCollectionsProvider.notifier);
    final collection = state.collections
        .where((item) => item.id == collectionId)
        .firstOrNull;
    final isAdded = collection != null && notifier.contains(collectionId, work);
    final bundle = UnifiedSourceRegistry.instance.catalogBundle(work) ??
        UnifiedSourceRegistry.instance.ensureFromWork(work);
    final sourceLabel = (bundle?.sources ?? const <UnifiedSourceRef>[])
        .map((item) => item.source.label)
        .toSet()
        .join(' · ');
    final cover = bundle?.coverUrl ??
        (work.images?.isNotEmpty == true ? work.images!.first : null);
    final scheme = Theme.of(context).colorScheme;

    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      color: scheme.surfaceContainerLow,
      child: ListTile(
        contentPadding: const EdgeInsets.fromLTRB(10, 6, 8, 6),
        leading: ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: SizedBox(
            width: 54,
            height: 54,
            child: PrivacyBlurCover(child: _Cover(url: cover)),
          ),
        ),
        title: Text(
          work.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        subtitle: Text(
          sourceLabel.isEmpty ? work.displayId : '$sourceLabel · ${work.displayId}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: IconButton.filledTonal(
          tooltip: isAdded
              ? (id ? 'Hapus dari koleksi' : 'Remove from collection')
              : (id ? 'Tambahkan ke koleksi' : 'Add to collection'),
          onPressed: () async {
            if (isAdded) {
              await notifier.removeWork(collectionId, work);
            } else {
              await notifier.addWork(collectionId, work);
            }
          },
          icon: Icon(
            isAdded ? Icons.check_rounded : Icons.add_rounded,
          ),
        ),
      ),
    );
  }
}

class _Cover extends StatelessWidget {
  const _Cover({required this.url});
  final String? url;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final uri = url == null ? null : Uri.tryParse(url!);
    if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
      return ColoredBox(
        color: scheme.surfaceContainerHighest,
        child: Icon(Icons.graphic_eq_rounded, color: scheme.primary),
      );
    }
    return Image.network(
      url!,
      fit: BoxFit.cover,
      errorBuilder: (_, __, ___) => ColoredBox(
        color: scheme.surfaceContainerHighest,
        child: Icon(Icons.graphic_eq_rounded, color: scheme.primary),
      ),
    );
  }
}
