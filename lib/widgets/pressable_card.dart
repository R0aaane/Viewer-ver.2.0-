import 'package:flutter/material.dart';

import '../app/design_tokens.dart';

/// A card that is one single control: the whole surface is the target, so it
/// holds no second button for the same action.
class PressableCard extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final bool selected;
  final EdgeInsetsGeometry padding;
  final String? semanticLabel;

  /// Without a surface of its own, for cards that are mostly a picture.
  final bool flat;

  const PressableCard({
    super.key,
    required this.child,
    required this.onTap,
    this.selected = false,
    this.padding = const EdgeInsets.all(Space.x16),
    this.semanticLabel,
    this.flat = false,
  });

  @override
  State<PressableCard> createState() => _PressableCardState();
}

class _PressableCardState extends State<PressableCard> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final radius = BorderRadius.circular(Corner.x12);
    return Semantics(
      button: true,
      selected: widget.selected,
      label: widget.semanticLabel,
      child: Material(
        color: widget.selected
            ? colors.selected
            : widget.flat
            ? Colors.transparent
            : colors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: _focused
              // A 2px ring with a 2px gap outside the card.
              ? BorderSide(color: colors.primaryText, width: 2, strokeAlign: 3)
              : widget.selected
              ? BorderSide(color: colors.primaryText, width: 2)
              : BorderSide.none,
        ),
        child: InkWell(
          borderRadius: radius,
          onTap: widget.onTap,
          onFocusChange: (focused) => setState(
            () => _focused =
                focused &&
                FocusManager.instance.highlightMode ==
                    FocusHighlightMode.traditional,
          ),
          child: Padding(padding: widget.padding, child: widget.child),
        ),
      ),
    );
  }
}
