import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/library_display_provider.dart';
import 'local_library.dart';
import 'listening_moments_screen.dart';
import 'local_collections_screen.dart';
import 'local_saved_works_screen.dart';
import 'my_screen.dart';
import 'portable_backup_screen.dart';

class LibraryScreen extends ConsumerStatefulWidget {
  const LibraryScreen({super.key, required this.onBrowse});
  final VoidCallback onBrowse;

  @override
  ConsumerState<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends ConsumerState<LibraryScreen> {
  bool _visitedOnline = false;

  @override
  Widget build(BuildContext context) {
    final copy = _LibraryCopy.of(context);
    final region = ref.watch(libraryRegionProvider);
    _visitedOnline |= region == LibraryRegion.online;

    return Scaffold(
      appBar: AppBar(
        title: Text(copy.title),
        scrolledUnderElevation: 0,
        actions: [
          PopupMenuButton<String>(
            tooltip: copy.more,
            onSelected: (value) {
              final screen = switch (value) {
                'favorites' => const LocalSavedWorksScreen(),
                'moments' => const ListeningMomentsScreen(),
                'collections' => const LocalCollectionsScreen(),
                'backup' => const PortableBackupScreen(),
                _ => null,
              };
              if (screen != null) {
                Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => screen));
              }
            },
            itemBuilder: (_) => [
              PopupMenuItem(
                value: 'favorites',
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.favorite_outline_rounded),
                  title: Text(copy.favorites),
                ),
              ),
              PopupMenuItem(
                value: 'moments',
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.bookmarks_outlined),
                  title: Text(copy.moments),
                ),
              ),
              PopupMenuItem(
                value: 'collections',
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.folder_copy_outlined),
                  title: Text(copy.localCollections),
                ),
              ),
              PopupMenuItem(
                value: 'backup',
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.backup_outlined),
                  title: Text(copy.backup),
                ),
              ),
            ],
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: MediaQuery.removePadding(
        context: context,
        removeTop: true,
        child: Column(
          children: [
            const LibrarySwitch(),
            Expanded(
              child: IndexedStack(
                index: region.index,
                children: [
                  if (region == LibraryRegion.local)
                    LocalLibrary(onBrowse: widget.onBrowse)
                  else
                    const SizedBox.shrink(),
                  if (_visitedOnline) const MyScreen(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class LibrarySwitch extends ConsumerWidget {
  const LibrarySwitch({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final region = ref.watch(libraryRegionProvider);
    final style = ref.watch(librarySelectorProvider);
    final colors = Theme.of(context).colorScheme;
    final id = Localizations.localeOf(context).languageCode == 'id';
    final badge = style == LibrarySelector.badge;
    final capsule = style == LibrarySelector.capsule;
    Widget side(LibraryRegion value) {
      final local = value == LibraryRegion.local;
      final selected = region == value;
      final foreground = selected ? colors.onPrimary : colors.onSurfaceVariant;
      final shape = switch (style) {
        LibrarySelector.badge => BorderRadius.horizontal(
          left: Radius.circular(local ? 5 : 24),
          right: Radius.circular(local ? 24 : 5),
        ),
        LibrarySelector.shelves => BorderRadius.circular(8),
        LibrarySelector.capsule => BorderRadius.circular(28),
        LibrarySelector.doors => BorderRadius.horizontal(
          left: Radius.circular(local ? 18 : 0),
          right: Radius.circular(local ? 0 : 18),
        ),
      };
      final icon = Icon(local ? Icons.folder_outlined : Icons.cloud_outlined, color: foreground, size: 20);
      return Semantics(
        selected: selected,
        button: true,
        child: Material(
          color: selected ? colors.primary : colors.surfaceContainerHigh,
          borderRadius: shape,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => ref.read(libraryRegionProvider.notifier).select(value),
            child: Container(
              constraints: const BoxConstraints(minHeight: 48),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: style == LibrarySelector.shelves
                  ? BoxDecoration(
                      border: Border(bottom: BorderSide(color: colors.outline, width: 3)),
                    )
                  : null,
              child: Row(
                mainAxisSize: badge ? MainAxisSize.min : MainAxisSize.max,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (local) icon,
                  Flexible(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 5),
                      child: Text(
                        local ? (id ? 'Lokal' : 'Local') : 'ASMR.one',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: foreground, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
                  if (!local) icon,
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      margin: EdgeInsets.fromLTRB(badge ? 0 : 12, 0, badge ? 0 : 12, 8),
      padding: EdgeInsets.all(capsule ? 3 : 0),
      decoration: capsule
          ? ShapeDecoration(shape: const StadiumBorder(), color: colors.surfaceContainerHigh)
          : null,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Flexible(fit: badge ? FlexFit.loose : FlexFit.tight, child: side(LibraryRegion.local)),
          SizedBox(width: style == LibrarySelector.shelves ? 12 : 2),
          Flexible(fit: badge ? FlexFit.loose : FlexFit.tight, child: side(LibraryRegion.online)),
        ],
      ),
    );
  }
}

class _LibraryCopy {
  const _LibraryCopy({
    required this.title,
    required this.favorites,
    required this.localCollections,
    required this.moments,
    required this.backup,
    required this.more,
  });

  final String title;
  final String favorites;
  final String localCollections;
  final String moments;
  final String backup;
  final String more;

  static _LibraryCopy of(BuildContext context) {
    final locale = Localizations.localeOf(context);
    return switch (locale.languageCode) {
      'id' => const _LibraryCopy(
        title: 'Koleksi',
        favorites: 'Favorit Hiraukan',
        localCollections: 'Koleksi lokal',
        moments: 'Moments',
        backup: 'Backup & Restore',
        more: 'Opsi koleksi',
      ),
      'ja' => const _LibraryCopy(
        title: 'ライブラリ',
        favorites: 'Hiraukan お気に入り',
        localCollections: 'ローカルコレクション',
        moments: 'モーメント',
        backup: 'バックアップと復元',
        more: 'ライブラリメニュー',
      ),
      'zh' => _LibraryCopy(
        title: locale.scriptCode == 'Hant' ? '資料庫' : '资料库',
        favorites: locale.scriptCode == 'Hant' ? 'Hiraukan 最愛' : 'Hiraukan 收藏',
        localCollections: locale.scriptCode == 'Hant' ? '本機收藏' : '本地收藏',
        moments: locale.scriptCode == 'Hant' ? '時間標記' : '时间标记',
        backup: locale.scriptCode == 'Hant' ? '備份與還原' : '备份与恢复',
        more: locale.scriptCode == 'Hant' ? '資料庫選項' : '资料库选项',
      ),
      'ru' => const _LibraryCopy(
        title: 'Медиатека',
        favorites: 'Избранное Hiraukan',
        localCollections: 'Локальные коллекции',
        moments: 'Моменты',
        backup: 'Резервная копия',
        more: 'Параметры медиатеки',
      ),
      _ => const _LibraryCopy(
        title: 'Library',
        favorites: 'Hiraukan Favorites',
        localCollections: 'Local collections',
        moments: 'Moments',
        backup: 'Backup & Restore',
        more: 'Library options',
      ),
    };
  }
}
