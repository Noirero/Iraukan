import 'package:flutter/material.dart';

import 'extension_detail_header.dart';

class DetailDescription extends StatefulWidget {
  const DetailDescription(this.text, {super.key, this.status});
  final String text;
  final Widget? status;

  @override
  State<DetailDescription> createState() => _DetailDescriptionState();
}

class _DetailDescriptionState extends State<DetailDescription> {
  bool expanded = false;

  @override
  Widget build(BuildContext context) {
    final id = Localizations.localeOf(context).languageCode == 'id';
    final type = Theme.of(context).textTheme;
    return DetailBox(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final measure = TextPainter(
            text: TextSpan(text: widget.text, style: type.bodyMedium),
            textDirection: Directionality.of(context),
            textScaler: MediaQuery.textScalerOf(context),
            maxLines: 4,
          )..layout(maxWidth: constraints.maxWidth);
          final long = measure.didExceedMaxLines;
          measure.dispose();
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                header: true,
                child: Text(id ? 'Deskripsi' : 'Description', style: type.titleSmall),
              ),
              const SizedBox(height: 6),
              if (expanded || !long)
                SelectableText(widget.text, style: type.bodyMedium)
              else
                Text(widget.text, style: type.bodyMedium, maxLines: 4, overflow: TextOverflow.ellipsis),
              if (widget.status != null) widget.status!,
              if (long)
                TextButton(
                  onPressed: () => setState(() => expanded = !expanded),
                  child: Text(
                    expanded
                        ? (id ? 'Tampilkan lebih sedikit' : 'Show less')
                        : (id ? 'Baca selengkapnya' : 'Read more'),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class DetailTags extends StatefulWidget {
  const DetailTags(this.tags, {super.key});
  final Set<String> tags;

  @override
  State<DetailTags> createState() => _DetailTagsState();
}

class _DetailTagsState extends State<DetailTags> {
  bool expanded = false;

  @override
  Widget build(BuildContext context) {
    final id = Localizations.localeOf(context).languageCode == 'id';
    final theme = Theme.of(context);
    final title = '${id ? "Genre / Tag" : "Genre / Tags"} (${widget.tags.length})';
    const limit = 5;
    Widget pills(Iterable<String> tags) => Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final tag in tags)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
            decoration: BoxDecoration(
              color: theme.colorScheme.secondaryContainer,
              borderRadius: BorderRadius.circular(24),
            ),
            child: Text(
              tag,
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.onSecondaryContainer,
              ),
            ),
          ),
      ],
    );
    return DetailBox(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Semantics(header: true, child: Text(title, style: theme.textTheme.titleSmall)),
              TextButton(
                onPressed: () => showModalBottomSheet<void>(
                  context: context,
                  showDragHandle: true,
                  useSafeArea: true,
                  builder: (_) => SafeArea(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(title, style: theme.textTheme.titleMedium),
                          const SizedBox(height: 12),
                          pills(widget.tags),
                        ],
                      ),
                    ),
                  ),
                ),
                child: Text(id ? 'Lihat semua' : 'See all'),
              ),
            ],
          ),
          pills(expanded ? widget.tags : widget.tags.take(limit)),
          if (widget.tags.length > limit)
            TextButton.icon(
              onPressed: () => setState(() => expanded = !expanded),
              icon: Icon(expanded ? Icons.expand_less : Icons.expand_more),
              label: Text(expanded ? (id ? 'Ciutkan' : 'Collapse') : (id ? 'Perluas' : 'Expand')),
            ),
        ],
      ),
    );
  }
}
