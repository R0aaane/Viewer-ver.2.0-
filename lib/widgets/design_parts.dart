import 'package:flutter/material.dart';

import '../app/design_tokens.dart';

/// A form field with its visible label above it. The field itself carries the
/// same name through [FieldLabel], so the visible text is not read out twice.
class LabeledField extends StatelessWidget {
  final String label;
  final Widget child;

  const LabeledField({super.key, required this.label, required this.child});

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      ExcludeSemantics(
        child: Text(
          label,
          style: context.text.labelMedium?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      const SizedBox(height: Space.x8),
      child,
    ],
  );
}

/// Takes no room in the field: only screen readers see it.
class FieldLabel extends StatelessWidget {
  final String text;

  const FieldLabel(this.text, {super.key});

  @override
  Widget build(BuildContext context) =>
      Semantics(label: text, child: const SizedBox.shrink());
}

/// The outline every select shares with text fields, with its label above.
class SelectBox extends StatelessWidget {
  final String? label;
  final Widget child;

  const SelectBox({super.key, this.label, required this.child});

  @override
  Widget build(BuildContext context) {
    final box = DecoratedBox(
      decoration: BoxDecoration(
        color: context.colors.bg,
        border: Border.all(color: context.colors.border),
        borderRadius: BorderRadius.circular(Corner.x8),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.x12),
        child: DropdownButtonHideUnderline(child: child),
      ),
    );
    if (label == null) return box;
    return MergeSemantics(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label!,
            style: context.text.labelMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: Space.x8),
          box,
        ],
      ),
    );
  }
}

/// Errors stay until closed or replaced, and carry an icon as well as text.
SnackBar errorSnackBar(String message) => SnackBar(
  persist: true,
  content: Row(
    children: [
      Builder(
        builder: (context) => Icon(
          Icons.error_outline,
          color: DefaultTextStyle.of(context).style.color,
        ),
      ),
      const SizedBox(width: Space.x12),
      Expanded(child: Text(message)),
    ],
  ),
);

/// Shows a new message straight away instead of queueing it behind an error
/// that is waiting to be closed.
class AppMessenger extends ScaffoldMessenger {
  const AppMessenger({super.key, required super.child});

  @override
  ScaffoldMessengerState createState() => _AppMessengerState();
}

class _AppMessengerState extends ScaffoldMessengerState {
  bool _errorShown = false;

  @override
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason> showSnackBar(
    SnackBar snackBar, {
    AnimationStyle? snackBarAnimationStyle,
  }) {
    if (_errorShown) removeCurrentSnackBar();
    final isError = snackBar.persist && snackBar.action == null;
    _errorShown = isError;
    final shown = super.showSnackBar(
      snackBar,
      snackBarAnimationStyle: snackBarAnimationStyle,
    );
    if (isError) shown.closed.whenComplete(() => _errorShown = false);
    return shown;
  }
}

/// A still placeholder in the shape of the content that is loading.
class Skeleton extends StatelessWidget {
  final double? width;
  final double? height;
  final double radius;

  const Skeleton({super.key, this.width, this.height, this.radius = Corner.x4});

  @override
  Widget build(BuildContext context) => Container(
    width: width,
    height: height,
    decoration: BoxDecoration(
      color: context.colors.divider,
      borderRadius: BorderRadius.circular(radius),
    ),
  );
}

/// Placeholder rows: a cover or icon with two lines of text.
class SkeletonList extends StatelessWidget {
  final int count;
  final double coverWidth;
  final double coverHeight;
  final String label;

  const SkeletonList({
    super.key,
    this.count = 6,
    this.coverWidth = 48,
    this.coverHeight = 48,
    this.label = '読み込み中',
  });

  @override
  Widget build(BuildContext context) => Semantics(
    label: label,
    liveRegion: true,
    child: ListView.separated(
      shrinkWrap: true,
      primary: false,
      physics: const NeverScrollableScrollPhysics(),
      padding: EdgeInsets.zero,
      itemCount: count,
      separatorBuilder: (_, _) => const SizedBox(height: Space.x16),
      itemBuilder: (context, _) => Row(
        children: [
          Skeleton(
            width: coverWidth,
            height: coverHeight,
            radius: Corner.x8,
          ),
          const SizedBox(width: Space.x16),
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                FractionallySizedBox(widthFactor: 0.8, child: Skeleton(height: 16)),
                SizedBox(height: Space.x8),
                FractionallySizedBox(widthFactor: 0.4, child: Skeleton(height: 16)),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

/// Placeholder covers for a grid of works.
class SkeletonGrid extends StatelessWidget {
  final double maxExtent;
  final double aspectRatio;
  final int count;
  final String label;

  const SkeletonGrid({
    super.key,
    this.maxExtent = 200,
    this.aspectRatio = 0.7,
    this.count = 8,
    this.label = '読み込み中',
  });

  @override
  Widget build(BuildContext context) => Semantics(
    label: label,
    liveRegion: true,
    child: GridView.builder(
      shrinkWrap: true,
      primary: false,
      physics: const NeverScrollableScrollPhysics(),
      padding: EdgeInsets.zero,
      gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: maxExtent,
        mainAxisSpacing: Space.x16,
        crossAxisSpacing: Space.x16,
        childAspectRatio: aspectRatio,
      ),
      itemCount: count,
      itemBuilder: (_, _) => const Skeleton(radius: Corner.x12),
    ),
  );
}
