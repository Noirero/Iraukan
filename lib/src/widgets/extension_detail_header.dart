import 'package:flutter/material.dart';

import '../providers/work_detail_display_provider.dart';

class DetailBox extends StatelessWidget {
  const DetailBox({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Card.outlined(
      margin: const EdgeInsets.only(bottom: 10),
      color: colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: colors.outlineVariant),
      ),
      child: Padding(padding: const EdgeInsets.all(12), child: child),
    );
  }
}

/// The picker and the live page use the same layouts. Only the page loads artwork.
class ExtensionDetailHeader extends StatelessWidget {
  const ExtensionDetailHeader({
    super.key,
    required this.style,
    required this.cover,
    required this.title,
    required this.credits,
    required this.source,
    this.actions,
    this.tracks,
    this.rating,
    this.summary = const [],
  });

  final DetailStyle style;
  final Widget Function(BoxFit) cover;
  final String title, credits;
  final Widget source;
  final Widget? actions;
  final String? tracks;
  final double? rating;
  final List<String> summary;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    Widget art(double ratio, {BoxFit fit = BoxFit.contain}) => ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: AspectRatio(
        aspectRatio: ratio,
        child: ColoredBox(color: colors.surfaceContainerHighest, child: cover(fit)),
      ),
    );
    final items = [if (tracks != null && style != DetailStyle.hero) tracks!, ...summary];
    final stats = items.isEmpty && rating == null
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Wrap(
              spacing: 12,
              runSpacing: 4,
              alignment: style == DetailStyle.wave ? WrapAlignment.center : WrapAlignment.start,
              children: [
                for (final item in items)
                  Text(item, style: theme.textTheme.labelMedium?.copyWith(color: colors.primary)),
                if (rating != null)
                  Semantics(
                    container: true,
                    label: 'Rating $rating',
                    excludeSemantics: true,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.star_rounded, size: 16, color: colors.primary),
                        const SizedBox(width: 3),
                        Text(
                          '$rating',
                          style: theme.textTheme.labelMedium?.copyWith(color: colors.primary),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          );
    Widget info({bool centered = false, bool withStats = false, bool withSource = false}) {
      final align = centered ? TextAlign.center : TextAlign.start;
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: centered ? CrossAxisAlignment.center : CrossAxisAlignment.start,
        children: [
          if (title.isNotEmpty)
            Semantics(
              header: true,
              child: Text(
                title,
                textAlign: align,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontSize: style == DetailStyle.hero ? 20 : 16,
                  height: 1.25,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          if (credits.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                credits,
                textAlign: align,
                style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
              ),
            ),
          if (withStats) stats,
          if (withSource) ...[const SizedBox(height: 8), source],
        ],
      );
    }

    Widget sideBySide(double fraction, double ratio, {bool shelf = false}) => LayoutBuilder(
      builder: (context, constraints) {
        final width = (constraints.maxWidth * fraction).clamp(64.0, 240.0);
        final image = SizedBox(width: width, child: art(ratio));
        final copy = info(withStats: style != DetailStyle.card, withSource: shelf);
        if (constraints.maxWidth - width < MediaQuery.textScalerOf(context).scale(105)) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [image, const SizedBox(height: 8), copy],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            image,
            const SizedBox(width: 12),
            Expanded(child: copy),
          ],
        );
      },
    );
    Widget wave() => Row(
      children: [
        Expanded(
          child: ExcludeSemantics(
            child: ClipOval(child: art(1, fit: BoxFit.cover)),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: ExcludeSemantics(
            child: Row(
              children: [
                for (final h in [12, 25, 40, 18, 52, 72, 34, 18, 48, 32, 12])
                  Expanded(
                    child: FractionallySizedBox(
                      widthFactor: .5,
                      child: Container(
                        height: h.toDouble(),
                        decoration: BoxDecoration(
                          color: colors.primary,
                          borderRadius: BorderRadius.circular(6),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(child: art(1)),
      ],
    );
    final hero = style == DetailStyle.hero;
    final box = DetailBox(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (style == DetailStyle.classic) ...[
            sideBySide(.39, 1.25),
            const SizedBox(height: 8),
            source,
          ] else if (hero)
            info(withStats: true)
          else if (style == DetailStyle.shelf)
            sideBySide(.34, .68, shelf: true)
          else if (style == DetailStyle.wave) ...[
            wave(),
            const SizedBox(height: 10),
            info(centered: true, withStats: true),
            const SizedBox(height: 8),
            source,
          ] else ...[
            sideBySide(.25, 1),
            const Divider(height: 12),
            if (items.isNotEmpty || rating != null) ...[stats, const SizedBox(height: 8)],
            source,
          ],
          if (actions != null) ...[const SizedBox(height: 6), actions!],
        ],
      ),
    );
    if (!hero) return box;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: source),
            if (tracks != null)
              Container(
                constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .28),
                padding: const EdgeInsetsDirectional.only(start: 8),
                child: Text(tracks!, style: theme.textTheme.labelLarge?.copyWith(color: colors.primary)),
              ),
          ],
        ),
        const SizedBox(height: 6),
        art(16 / 9),
        const SizedBox(height: 10),
        box,
      ],
    );
  }
}

Future<DetailStyle?> previewDetailStyle(BuildContext context, DetailStyle current) {
  final id = Localizations.localeOf(context).languageCode == 'id';
  var selected = current;
  return showModalBottomSheet<DetailStyle>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheet) => StatefulBuilder(
      builder: (context, update) {
        final theme = Theme.of(context);
        return SafeArea(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            children: [
              Text(id ? 'Gaya halaman detail' : 'Detail page style', style: theme.textTheme.titleLarge),
              Text(
                id
                    ? 'Pratinjau untuk semua sumber selain ASMR.one.'
                    : 'Preview for all sources except ASMR.one.',
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  for (final style in DetailStyle.values)
                    ChoiceChip(
                      label: Text(id ? style.id : style.en),
                      selected: selected == style,
                      onSelected: (_) => update(() => selected = style),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              ExtensionDetailHeader(
                style: selected,
                cover: (_) => Icon(Icons.landscape_outlined, size: 48, color: theme.colorScheme.primary),
                title: id ? 'Judul karya' : 'Work title',
                source: ListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: Text(id ? 'Sumber' : 'Source'),
                  trailing: const Icon(Icons.expand_more),
                ),
                tracks: id ? 'Trek' : 'Tracks',
                credits: id ? 'Circle · Pengisi suara' : 'Circle · Voice actors',
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: () => Navigator.pop(sheet, selected),
                child: Text(id ? 'Terapkan' : 'Apply'),
              ),
              TextButton(onPressed: () => Navigator.pop(sheet), child: Text(id ? 'Batal' : 'Cancel')),
            ],
          ),
        );
      },
    ),
  );
}
