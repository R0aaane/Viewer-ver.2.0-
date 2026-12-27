import 'package:flutter/material.dart';

import '../app/design_tokens.dart';

/// One action under the page: an icon with its name.
class ReaderAction {
  final IconData icon;
  final String label;

  /// Longer name for the tooltip, when the visible one is shortened.
  final String? tooltip;
  final VoidCallback? onPressed;
  final bool selected;

  const ReaderAction({
    required this.icon,
    required this.label,
    this.tooltip,
    required this.onPressed,
    this.selected = false,
  });
}

/// The controls of a reader, at the bottom where a thumb reaches them.
class ReaderControls extends StatefulWidget {
  final int page;
  final int firstPage;
  final int lastPage;
  final ValueChanged<int>? onPage;
  final String Function(int page) labelOf;
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;
  final List<ReaderAction> actions;

  /// Picks an exact page; beside the slider.
  final Widget pageSelector;

  /// Pages advance to the left, so 次へ and the slider's end are there too.
  final bool rightToLeft;

  const ReaderControls({
    super.key,
    required this.page,
    required this.firstPage,
    required this.lastPage,
    required this.onPage,
    required this.labelOf,
    required this.onPrevious,
    required this.onNext,
    required this.actions,
    required this.pageSelector,
    this.rightToLeft = false,
  });

  @override
  State<ReaderControls> createState() => _ReaderControlsState();
}

class _ReaderControlsState extends State<ReaderControls> {
  // Pages load only when the thumb is let go, not for every page passed.
  double? _dragging;

  @override
  Widget build(BuildContext context) {
    final first = widget.firstPage;
    final last = widget.lastPage;
    final rightToLeft = widget.rightToLeft;
    final slider = last <= first
        ? const SizedBox.shrink()
        // A slider otherwise takes all the height it is offered.
        : SizedBox(
            height: minTarget,
            child: Directionality(
            textDirection: rightToLeft
                ? TextDirection.rtl
                : TextDirection.ltr,
            child: Slider(
            min: first.toDouble(),
            max: last.toDouble(),
            divisions: last - first,
            value: (_dragging ?? widget.page.toDouble()).clamp(
              first.toDouble(),
              last.toDouble(),
            ),
            label: widget.labelOf((_dragging ?? widget.page).round()),
            semanticFormatterCallback: (value) => widget.labelOf(value.round()),
            onChanged: widget.onPage == null
                ? null
                : (value) => setState(() => _dragging = value),
            onChangeEnd: (value) {
              setState(() => _dragging = null);
              final page = value.round();
              if (page != widget.page) widget.onPage?.call(page);
            },
            ),
            ),
          );
    final previous = ReaderAction(
      icon: rightToLeft ? Icons.chevron_right : Icons.chevron_left,
      label: '前へ',
      tooltip: '前のページ',
      onPressed: widget.onPrevious,
    );
    final next = ReaderAction(
      icon: rightToLeft ? Icons.chevron_left : Icons.chevron_right,
      label: '次へ',
      tooltip: '次のページ',
      onPressed: widget.onNext,
    );
    final (left, right) = rightToLeft ? (next, previous) : (previous, next);
    return Material(
      color: context.colors.surface,
      child: SafeArea(
        top: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            if (constraints.maxWidth >= Breakpoint.medium) {
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: Space.x8, vertical: Space.x4),
                child: Row(
                  children: [
                    _icon(left),
                    Expanded(child: slider),
                    widget.pageSelector,
                    _icon(right),
                    for (final action in widget.actions) _icon(action),
                  ],
                ),
              );
            }
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.only(left: Space.x8, right: Space.x16),
                  child: Row(
                    children: [
                      Expanded(child: slider),
                      widget.pageSelector,
                    ],
                  ),
                ),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final action in [left, ...widget.actions, right])
                      Expanded(child: _labelled(action)),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _icon(ReaderAction action) => IconButton(
    tooltip: action.tooltip ?? action.label,
    isSelected: action.selected,
    onPressed: action.onPressed,
    icon: Icon(action.icon),
    color: action.selected ? context.colors.primaryText : null,
  );

  Widget _labelled(ReaderAction action) {
    final color = action.onPressed == null
        ? context.colors.border
        : action.selected
        ? context.colors.primaryText
        : context.colors.text;
    return Tooltip(
      message: action.tooltip ?? action.label,
      excludeFromSemantics: true,
      child: Semantics(
        selected: action.selected,
        child: TextButton(
          onPressed: action.onPressed,
          style: TextButton.styleFrom(
            padding: const EdgeInsets.symmetric(vertical: Space.x8),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(action.icon, color: color),
              const SizedBox(height: Space.x4),
              // Six names share the width of a phone, so they grow less than
              // other text; the tooltip has the full name.
              MediaQuery.withClampedTextScaling(
                maxScaleFactor: 1.2,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    action.label,
                    maxLines: 1,
                    style: context.text.labelMedium?.copyWith(color: color),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
