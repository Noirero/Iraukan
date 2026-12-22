import 'package:flutter/material.dart';

import '../providers/work_detail_display_provider.dart';

/// The picker and the live page use the same layouts. Only the page loads artwork.
class ExtensionDetailHeader extends StatelessWidget {
  const ExtensionDetailHeader({
    super.key,
    required this.style,
    required this.cover,
    required this.title,
    required this.code,
    required this.credits,
    this.summary = const [],
  });

  final DetailStyle style;
  final Widget Function(BoxFit) cover;
  final String title, code, credits;
  final List<String> summary;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    Widget art(double ratio, {BoxFit fit = BoxFit.contain}) => ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: AspectRatio(
        aspectRatio: ratio,
        child: ColoredBox(color: colors.surfaceContainerLow, child: cover(fit)),
      ),
    );
    Widget info({bool centered = false}) {
      final align = centered ? TextAlign.center : TextAlign.start;
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: centered ? CrossAxisAlignment.center : CrossAxisAlignment.start,
        children: [
          if (code.isNotEmpty)
            Text(
              code,
              textAlign: align,
              style: theme.textTheme.labelLarge?.copyWith(color: colors.primary),
            ),
          if (title.isNotEmpty)
            Semantics(
              header: true,
              child: Text(
                title,
                textAlign: align,
                style: theme.textTheme.titleMedium?.copyWith(fontSize: 16, fontWeight: FontWeight.bold),
              ),
            ),
          if (credits.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                credits,
                textAlign: align,
                style: theme.textTheme.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
              ),
            ),
        ],
      );
    }

    Widget stacked(Widget image, {bool centered = false}) => Column(
      crossAxisAlignment: centered ? CrossAxisAlignment.center : CrossAxisAlignment.stretch,
      children: [
        image,
        const SizedBox(height: 12),
        info(centered: centered),
      ],
    );
    final header = switch (style) {
      DetailStyle.classic => LayoutBuilder(
        builder: (context, constraints) {
          final scaled = MediaQuery.textScalerOf(context).scale(16);
          if (constraints.maxWidth < 230 || scaled > 24) {
            return stacked(Align(
              alignment: AlignmentDirectional.centerStart,
              child: SizedBox(width: 144, child: art(1)),
            ));
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(width: (constraints.maxWidth * .39).clamp(88, 260), child: art(1)),
              const SizedBox(width: 14),
              Expanded(child: info()),
            ],
          );
        },
      ),
      DetailStyle.hero => stacked(art(16 / 9)),
      DetailStyle.shelf => stacked(
        Column(
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 200),
              child: FractionallySizedBox(widthFactor: .88, child: art(.76)),
            ),
            Container(
              height: 7,
              decoration: BoxDecoration(
                color: colors.secondaryContainer,
                borderRadius: BorderRadius.circular(8),
              ),
            ),
          ],
        ),
        centered: true,
      ),
      DetailStyle.wave => stacked(
        Row(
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
        ),
        centered: true,
      ),
      DetailStyle.card => stacked(art(2.2)),
    };
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        header,
        if (summary.isNotEmpty)
          Container(
            margin: const EdgeInsets.only(top: 12),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: colors.surfaceContainerLow,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Wrap(
              spacing: 16,
              runSpacing: 6,
              alignment: WrapAlignment.spaceEvenly,
              children: [for (final item in summary) Text(item, style: theme.textTheme.labelLarge)],
            ),
          ),
      ],
    );
    if (style != DetailStyle.card) return content;
    return Card.outlined(
      margin: EdgeInsets.zero,
      color: colors.surfaceContainer,
      child: Padding(padding: const EdgeInsets.all(16), child: content),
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
                code: id ? 'Kode RJ' : 'RJ code',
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
