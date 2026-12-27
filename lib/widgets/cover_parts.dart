import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../app/design_tokens.dart';
import 'pressable_card.dart';

/// Width over height of a cover in shelves and grids.
const double coverAspect = 3 / 4;

/// Short label on a cover, such as 未読.
class CoverBadge extends StatelessWidget {
  final String text;

  const CoverBadge(this.text, {super.key});

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: Scrim.bg,
      borderRadius: BorderRadius.circular(Corner.x4),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: Space.x8, vertical: Space.x4),
      child: Text(
        text,
        style: context.text.labelMedium?.copyWith(
          color: Scrim.text,
          fontWeight: FontWeight.w700,
        ),
      ),
    ),
  );
}

/// Round mark on a cover while several works are being chosen.
class CoverCheck extends StatelessWidget {
  final bool selected;

  const CoverCheck({super.key, required this.selected});

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: const BoxDecoration(color: Scrim.bg, shape: BoxShape.circle),
    child: Padding(
      padding: const EdgeInsets.all(Space.x4),
      child: Icon(
        selected ? Icons.check_circle : Icons.circle_outlined,
        color: Scrim.text,
      ),
    ),
  );
}

/// The star on a cover, readable on any picture.
class CoverStar extends StatelessWidget {
  final bool isFavorite;

  const CoverStar({super.key, required this.isFavorite});

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: const BoxDecoration(color: Scrim.bg, shape: BoxShape.circle),
    child: Padding(
      padding: const EdgeInsets.all(Space.x8),
      child: Icon(
        isFavorite ? Icons.star_rounded : Icons.star_outline_rounded,
        size: IconSize.x20,
        color: isFavorite ? AppColors.dark.rating : Scrim.text,
      ),
    ),
  );
}

/// A cover with its title below. The whole tile is one control.
class CoverTile extends StatelessWidget {
  final Widget cover;
  final String title;
  final String subtitle;
  final String? badge;
  final double? progress;
  final bool selected;

  /// Null outside of multiple selection.
  final bool? checked;
  final VoidCallback? onTap;
  final String? semanticLabel;

  const CoverTile({
    super.key,
    required this.cover,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.badge,
    this.progress,
    this.selected = false,
    this.checked,
    this.semanticLabel,
  });

  /// Height of the text under the cover: two title lines and one more.
  static double textHeight(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    return Space.x8 * 2 +
        (scaler.scale(TypeSize.x16) * 1.5 * 2).ceilToDouble() +
        (scaler.scale(TypeSize.x14) * 20 / 14).ceilToDouble();
  }

  static double heightOf(BuildContext context, double width) =>
      width / coverAspect + textHeight(context);

  /// Grid of tiles that fills [width]: two covers on phones, more when wider.
  static SliverGridDelegate gridDelegate(
    BuildContext context,
    double width, {
    int? columns,
    double footer = 0,
  }) {
    final gap = width < Breakpoint.medium ? Space.x12 : Space.x16;
    final count = columns ?? math.max(2, (width / 208).floor());
    final tile = math.max(0.0, (width - gap * (count - 1)) / count);
    return SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: count,
      crossAxisSpacing: gap,
      mainAxisSpacing: Space.x16,
      mainAxisExtent: heightOf(context, tile) + footer,
    );
  }

  @override
  Widget build(BuildContext context) => PressableCard(
    flat: true,
    onTap: onTap,
    selected: checked ?? selected,
    padding: EdgeInsets.zero,
    semanticLabel: semanticLabel,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: Stack(
            fit: StackFit.expand,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(Corner.x12),
                child: ColoredBox(color: context.colors.surface, child: cover),
              ),
              if (badge != null)
                Positioned(
                  top: Space.x8,
                  left: Space.x8,
                  child: CoverBadge(badge!),
                ),
              if (checked != null)
                Positioned(
                  top: Space.x8,
                  right: Space.x8,
                  child: CoverCheck(selected: checked!),
                ),
              if (progress != null)
                Positioned(
                  left: Space.x8,
                  right: Space.x8,
                  bottom: Space.x8,
                  child: CoverProgress(progress!),
                ),
            ],
          ),
        ),
        SizedBox(
          height: textHeight(context),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: Space.x4,
              vertical: Space.x8,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Flexible(
                  child: Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: context.text.titleSmall,
                  ),
                ),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.text.bodySmall,
                ),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}

/// How far a work has been read, readable on any picture.
class CoverProgress extends StatelessWidget {
  final double value;

  const CoverProgress(this.value, {super.key});

  @override
  Widget build(BuildContext context) => Semantics(
    label: '読書の進捗',
    value: '${(value.clamp(0, 1) * 100).round()}%',
    child: LinearProgressIndicator(
      value: value.clamp(0, 1),
      minHeight: Space.x4,
      color: AppColors.dark.primaryText,
      backgroundColor: Scrim.bg,
      borderRadius: BorderRadius.circular(Corner.x4),
    ),
  );
}

/// The colours of a cover as a dark ground for white text. Decoding it a few
/// pixels wide gives the soft look without the cost of a blur filter.
class CoverBackdrop extends StatelessWidget {
  final ImageProvider? image;

  const CoverBackdrop({super.key, this.image});

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: AppColors.dark.surface,
    child: Stack(
      fit: StackFit.expand,
      children: [
        if (image != null)
          Image(
            image: ResizeImage(image!, width: 12),
            fit: BoxFit.cover,
            filterQuality: FilterQuality.medium,
            gaplessPlayback: true,
            excludeFromSemantics: true,
            errorBuilder: (_, _, _) => const SizedBox.shrink(),
          ),
        const ColoredBox(color: Scrim.bg),
      ],
    ),
  );
}

/// The work being read, at the top of the home screen.
class ResumeHero extends StatelessWidget {
  final Widget cover;
  final Widget backdrop;
  final String title;
  final String detail;
  final double progress;
  final String pageLabel;
  final VoidCallback onResume;

  const ResumeHero({
    super.key,
    required this.cover,
    required this.backdrop,
    required this.title,
    required this.detail,
    required this.progress,
    required this.pageLabel,
    required this.onResume,
  });

  @override
  Widget build(BuildContext context) => ReaderTheme(
    child: LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final wide = width >= Breakpoint.medium;
        final side = width < Breakpoint.medium
            ? Space.x16
            : math.max(Space.x24, (width - Pane.content) / 2);
        final words = Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '続きから読む',
              style: context.text.labelMedium?.copyWith(
                color: context.colors.primaryText,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: Space.x4),
            Text(
              title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: context.text.titleLarge,
            ),
            const SizedBox(height: Space.x4),
            Text(
              detail,
              style: context.text.bodySmall?.copyWith(color: Scrim.text),
            ),
            const SizedBox(height: Space.x12),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: Pane.detailWide),
              child: CoverProgress(progress),
            ),
            const SizedBox(height: Space.x12),
            SizedBox(
              width: wide ? null : double.infinity,
              child: FilledButton.icon(
                onPressed: onResume,
                icon: const Icon(Icons.play_arrow_rounded),
                label: Text('${pageLabel}から再開'),
              ),
            ),
          ],
        );
        if (!wide) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ExcludeSemantics(
                child: GestureDetector(
                  onTap: onResume,
                  child: SizedBox(height: width * 0.9, child: cover),
                ),
              ),
              Stack(
                children: [
                  Positioned.fill(child: backdrop),
                  Padding(
                    padding: const EdgeInsets.all(Space.x16),
                    child: SizedBox(width: double.infinity, child: words),
                  ),
                ],
              ),
            ],
          );
        }
        return Stack(
          children: [
            Positioned.fill(child: backdrop),
            Padding(
              padding: EdgeInsets.symmetric(
                horizontal: side,
                vertical: Space.x32,
              ),
              child: Row(
                children: [
                  Expanded(child: words),
                  const SizedBox(width: Space.x32),
                  ExcludeSemantics(
                    child: GestureDetector(
                      onTap: onResume,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(Corner.x12),
                        child: SizedBox(width: 216, height: 288, child: cover),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    ),
  );
}

/// Name of a part of a page, with the way to see all of it.
class SectionTitle extends StatelessWidget {
  final String title;
  final Widget? trailing;
  final VoidCallback? onShowAll;

  const SectionTitle(this.title, {super.key, this.trailing, this.onShowAll});

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: minTarget),
    child: Row(
      children: [
        Expanded(
          child: Semantics(
            header: true,
            child: Text(title, style: context.text.titleMedium),
          ),
        ),
        if (onShowAll != null)
          TextButton(
            onPressed: onShowAll,
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('すべて表示'),
                Icon(Icons.chevron_right, size: IconSize.x20),
              ],
            ),
          ),
        ?trailing,
      ],
    ),
  );
}

/// Rows that belong together, on one rounded surface.
class RowGroup extends StatelessWidget {
  final List<Widget> children;

  const RowGroup({super.key, required this.children});

  @override
  Widget build(BuildContext context) => Material(
    color: context.colors.surface,
    borderRadius: BorderRadius.circular(Corner.x12),
    clipBehavior: Clip.antiAlias,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (index, child) in children.indexed) ...[
          if (index > 0) const Divider(height: 1),
          child,
        ],
      ],
    ),
  );
}

/// One row of a [RowGroup] that opens something.
class MenuRow extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;

  const MenuRow({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.trailing,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: const EdgeInsets.symmetric(
      horizontal: Space.x16,
      vertical: Space.x4,
    ),
    leading: Icon(icon),
    title: Text(title),
    subtitle: subtitle == null
        ? null
        : Text(subtitle!, maxLines: 2, overflow: TextOverflow.ellipsis),
    trailing: trailing ?? const Icon(Icons.chevron_right),
    enabled: onTap != null,
    onTap: onTap,
  );
}

/// Choices in one row that scrolls sideways.
class ChipRow extends StatelessWidget {
  final List<Widget> children;

  const ChipRow({super.key, required this.children});

  @override
  Widget build(BuildContext context) => SizedBox(
    height: context.chipRowHeight,
    child: ListView.separated(
      scrollDirection: Axis.horizontal,
      itemCount: children.length,
      separatorBuilder: (_, _) => const SizedBox(width: Space.x8),
      itemBuilder: (_, index) => Center(child: children[index]),
    ),
  );
}

/// A large entry of the menu page.
class MenuTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  const MenuTile({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return PressableCard(
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            icon,
            color: enabled ? context.colors.primaryText : context.colors.textSub,
          ),
          const SizedBox(height: Space.x12),
          Text(
            label,
            style: context.text.titleSmall?.copyWith(
              color: enabled ? null : context.colors.textSub,
            ),
          ),
        ],
      ),
    );
  }
}

/// Menu tiles, two across on phones and four from 600 up.
class MenuTiles extends StatelessWidget {
  final List<Widget> children;

  const MenuTiles({super.key, required this.children});

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final columns = constraints.maxWidth >= Breakpoint.medium ? 4 : 2;
      return Column(
        children: [
          for (var start = 0; start < children.length; start += columns) ...[
            if (start > 0) const SizedBox(height: Space.x16),
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = start; i < start + columns; i++) ...[
                    if (i > start) const SizedBox(width: Space.x16),
                    Expanded(
                      child: i < children.length
                          ? children[i]
                          : const SizedBox.shrink(),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      );
    },
  );
}

/// Two buttons side by side, one under the other when the text is too large.
class ActionPair extends StatelessWidget {
  final Widget first;
  final Widget second;

  const ActionPair(this.first, this.second, {super.key});

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final scale = MediaQuery.textScalerOf(context).scale(1);
      if (constraints.maxWidth < 300 * scale) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [first, const SizedBox(height: Space.x8), second],
        );
      }
      return Row(
        children: [
          Expanded(child: first),
          const SizedBox(width: Space.x12),
          Expanded(child: second),
        ],
      );
    },
  );
}

/// The first thing on the import page: one press takes over the copied URLs.
class PastePanel extends StatelessWidget {
  final String title;
  final String message;
  final VoidCallback onTap;

  const PastePanel({
    super.key,
    this.title = 'コピーした URL を貼り付け',
    this.message = '複数の URL もまとめて貼れます',
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    child: Material(
      color: context.colors.selected,
      borderRadius: BorderRadius.circular(Corner.x16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(Space.x32),
          child: Column(
            children: [
              Icon(
                Icons.content_paste_outlined,
                color: context.colors.primaryText,
              ),
              const SizedBox(height: Space.x12),
              Text(
                title,
                textAlign: TextAlign.center,
                style: context.text.titleMedium?.copyWith(
                  color: context.colors.primaryText,
                ),
              ),
              const SizedBox(height: Space.x4),
              Text(
                message,
                textAlign: TextAlign.center,
                style: context.text.bodySmall?.copyWith(
                  color: context.colors.text,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// The site a pasted address belongs to, for the list of URLs.
String importSiteName(String url) {
  final host = Uri.tryParse(url)?.host ?? '';
  for (final (part, name) in const [
    ('hitomi', 'Hitomi'),
    ('kemono', 'Kemono'),
    ('coomer', 'Coomer'),
  ]) {
    if (host.contains(part)) return name;
  }
  return host.isEmpty ? 'URL' : host;
}

/// Shows the current choice; pressing it lists the others.
class ChoiceMenuChip<T> extends StatelessWidget {
  final T value;
  final Map<T, String> labels;
  final String tooltip;
  final ValueChanged<T>? onSelected;

  const ChoiceMenuChip({
    super.key,
    required this.value,
    required this.labels,
    required this.tooltip,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) => MenuAnchor(
    menuChildren: [
      for (final MapEntry(:key, value: label) in labels.entries)
        MenuItemButton(
          leadingIcon: Icon(key == value ? Icons.check : null),
          onPressed: () => onSelected?.call(key),
          child: Text(label),
        ),
    ],
    builder: (context, controller, _) => ActionChip(
      tooltip: tooltip,
      label: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(labels[value] ?? ''),
          const Icon(Icons.expand_more, size: IconSize.x20),
        ],
      ),
      onPressed: onSelected == null
          ? null
          : () => controller.isOpen ? controller.close() : controller.open(),
    ),
  );
}

/// The main action of a page, always in reach at its bottom.
class BottomAction extends StatelessWidget {
  final Widget child;

  const BottomAction({super.key, required this.child});

  @override
  Widget build(BuildContext context) => Material(
    color: context.colors.bg,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Divider(height: 1),
        SafeArea(
          top: false,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: context.pageMargin,
              vertical: Space.x12,
            ),
            child: Center(
              heightFactor: 1,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: Pane.form),
                child: SizedBox(width: double.infinity, child: child),
              ),
            ),
          ),
        ),
      ],
    ),
  );
}
