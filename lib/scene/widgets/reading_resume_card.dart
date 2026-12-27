import 'package:flutter/material.dart';

import '../../app/design_tokens.dart';

class ReadingResumeCard extends StatelessWidget {
  const ReadingResumeCard({
    super.key,
    required this.title,
    required this.preview,
    required this.progress,
    required this.pageLabel,
    required this.description,
    required this.onResume,
  });
  final String title;
  final Widget preview;
  final double progress;
  final String pageLabel;
  final String description;
  final VoidCallback onResume;

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: EdgeInsets.all(
        MediaQuery.sizeOf(context).width >= Breakpoint.large
            ? Space.x24
            : Space.x16,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final theme = Theme.of(context);
          final cover = ClipRRect(
            borderRadius: BorderRadius.circular(Corner.x8),
            child: SizedBox(width: 120, height: 156, child: preview),
          );
          final details = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '続きから読む',
                style: theme.textTheme.labelLarge?.copyWith(
                  color: context.colors.primaryText,
                ),
              ),
              const SizedBox(height: Space.x8),
              Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleMedium,
              ),
              const SizedBox(height: Space.x8),
              Text(
                description,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: Space.x16),
              Semantics(
                label: '読書の進捗',
                value: '${(progress.clamp(0, 1) * 100).round()}%',
                child: LinearProgressIndicator(
                  value: progress.clamp(0, 1),
                  minHeight: 4,
                  borderRadius: BorderRadius.circular(Corner.x4),
                ),
              ),
              const SizedBox(height: Space.x12),
              FilledButton.icon(
                onPressed: onResume,
                icon: const Icon(Icons.play_arrow_rounded),
                label: Text('$pageLabel から再開'),
              ),
            ],
          );
          // Beside the cover there must be room for the button's label.
          final scale = MediaQuery.textScalerOf(context).scale(1);
          if (constraints.maxWidth < 120 + Space.x16 + 200 * scale) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [cover, const SizedBox(height: Space.x16), details],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              cover,
              const SizedBox(width: Space.x16),
              Expanded(child: details),
            ],
          );
        },
      ),
    ),
  );
}
