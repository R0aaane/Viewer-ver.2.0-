import 'package:flutter/material.dart';

import '../../app/design_tokens.dart';
import '../../widgets/cover_parts.dart';

/// Shared card layout for the library, with actions outside the cover image.
class LibraryMediaCard extends StatelessWidget {
  const LibraryMediaCard({
    super.key,
    required this.title,
    required this.subtitle,
    required this.preview,
    this.listView = false,
    this.selected = false,
    this.showCheck = true,
    this.isFavorite = false,
    this.onToggleFavorite,
    this.menu,
    this.badge,
    this.progress,
  });
  final String title;
  final String subtitle;
  final Widget preview;
  final bool listView;
  final bool selected;

  /// False where being selected only means that its details are shown.
  final bool showCheck;
  final bool isFavorite;
  final VoidCallback? onToggleFavorite;
  final Widget? menu;
  final String? badge;
  final double? progress;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final titleWidget = Text(
      title,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: Theme.of(context).textTheme.titleSmall,
    );
    final metadata = Text(
      subtitle,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: Theme.of(
        context,
      ).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
    );
    final actions = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (onToggleFavorite != null)
          IconButton(
            tooltip: isFavorite ? 'お気に入りを解除' : 'お気に入りに追加',
            icon: Icon(
              isFavorite ? Icons.star_rounded : Icons.star_outline_rounded,
            ),
            color: isFavorite
                ? context.colors.rating
                : scheme.onSurfaceVariant,
            onPressed: onToggleFavorite,
          ),
        if (menu != null) menu!,
      ],
    );
    return Semantics(
      selected: selected,
      child: AnimatedContainer(
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : Motion.press,
        curve: Curves.easeOut,
        decoration: BoxDecoration(
          color: selected
              ? context.colors.selected
              : listView
              ? scheme.surfaceContainerLow
              : Colors.transparent,
          borderRadius: BorderRadius.circular(Corner.x12),
        ),
        // Painted over the child so selecting a card never shifts its layout.
        foregroundDecoration: selected
            ? BoxDecoration(
                borderRadius: BorderRadius.circular(Corner.x12),
                border: Border.all(color: context.colors.primaryText, width: 2),
              )
            : null,
        clipBehavior: Clip.antiAlias,
        child: listView
            ? Padding(
                padding: const EdgeInsets.all(Space.x8),
                child: Row(
                  children: [
                    SizedBox(width: 64, height: 80, child: preview),
                    const SizedBox(width: Space.x16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          titleWidget,
                          const SizedBox(height: Space.x4),
                          metadata,
                        ],
                      ),
                    ),
                    if (selected)
                      Icon(
                        Icons.check_circle,
                        color: context.colors.primaryText,
                      ),
                    actions,
                  ],
                ),
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(Corner.x12),
                          child: ColoredBox(
                            color: context.colors.surface,
                            child: preview,
                          ),
                        ),
                        if (selected && showCheck)
                          const Positioned(
                            top: Space.x8,
                            left: Space.x8,
                            child: CoverCheck(selected: true),
                          )
                        else if (badge != null)
                          Positioned(
                            top: Space.x8,
                            left: Space.x8,
                            child: CoverBadge(badge!),
                          ),
                        if (progress != null)
                          Positioned(
                            left: Space.x8,
                            right: Space.x8,
                            bottom: Space.x8,
                            child: CoverProgress(progress!),
                          ),
                        if (onToggleFavorite != null)
                          Positioned(
                            top: 0,
                            right: 0,
                            child: IconButton(
                              tooltip: isFavorite ? 'お気に入りを解除' : 'お気に入りに追加',
                              onPressed: onToggleFavorite,
                              icon: CoverStar(isFavorite: isFavorite),
                            ),
                          ),
                      ],
                    ),
                  ),
                  SizedBox(
                    height: CoverTile.textHeight(context),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: Space.x4,
                              vertical: Space.x8,
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Flexible(child: titleWidget),
                                metadata,
                              ],
                            ),
                          ),
                        ),
                        ?menu,
                      ],
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}
