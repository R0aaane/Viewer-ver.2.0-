import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models/tag.dart';
import 'app_theme.dart';

/// Shared design values. Screens use these names instead of raw numbers and
/// colours; test/design_rules_test.dart rejects anything outside the scale.
abstract final class Space {
  static const double x4 = 4;
  static const double x8 = 8;
  static const double x12 = 12;
  static const double x16 = 16;
  static const double x24 = 24;
  static const double x32 = 32;
  static const double x48 = 48;
  static const double x64 = 64;
}

abstract final class Corner {
  static const double x4 = 4;
  static const double x8 = 8;
  static const double x12 = 12;
  static const double x16 = 16;
  static const double full = 999;
}

abstract final class IconSize {
  static const double x16 = 16;
  static const double x20 = 20;
  static const double x24 = 24;
}

abstract final class TypeSize {
  static const double x14 = 14;
  static const double x16 = 16;
  static const double x20 = 20;
  static const double x24 = 24;
  static const double x32 = 32;
}

abstract final class Breakpoint {
  static const double medium = 600;
  static const double large = 840;
  static const double xlarge = 1200;
}

abstract final class Pane {
  static const double sidebar = 280;
  static const double detail = 360;
  static const double detailWide = 400;
  static const double dialog = 560;
  static const double form = 640;
  static const double content = 1296;
}

abstract final class Motion {
  static const press = Duration(milliseconds: 100);
  static const open = Duration(milliseconds: 200);
  static const move = Duration(milliseconds: 300);
}

const double minTarget = 48;

/// Labels and buttons laid over a picture, where the theme cannot know the
/// colour behind them. White on this scrim passes 4.5:1 even on a white page.
abstract final class Scrim {
  static const Color bg = Color(0xB3000000);
  static const Color text = Color(0xFFFFFFFF);
}

/// The document itself: PDF pages and EPUB text keep paper colours.
abstract final class Paper {
  static const Color page = Color(0xFFFFFFFF);
  static const Color bg = Color(0xFFFAF8F2);
  static const Color text = Color(0xFF211D18);
}

/// Colour roles for one brightness.
///
/// [primary] is the project's rose. It only reaches 4.5:1 with a dark label on
/// top of it, so text, links and focus rings use [primaryText] instead.
@immutable
class AppColors extends ThemeExtension<AppColors> {
  final Color bg;
  final Color surface;
  final Color raised;
  final Color selected;
  final Color text;
  final Color textSub;
  final Color border;
  final Color divider;
  final Color primary;
  final Color onPrimary;
  final Color primaryText;
  final Color danger;
  final Color onDanger;
  final Color success;
  final Color warning;
  final Color rating;
  final Color tagArtist;
  final Color tagSeries;
  final Color tagCharacter;
  final Color tagMediaType;
  final Color tagFree;

  const AppColors({
    required this.bg,
    required this.surface,
    required this.raised,
    required this.selected,
    required this.text,
    required this.textSub,
    required this.border,
    required this.divider,
    required this.primary,
    required this.onPrimary,
    required this.primaryText,
    required this.danger,
    required this.onDanger,
    required this.success,
    required this.warning,
    required this.rating,
    required this.tagArtist,
    required this.tagSeries,
    required this.tagCharacter,
    required this.tagMediaType,
    required this.tagFree,
  });

  static const light = AppColors(
    bg: Color(0xFFFFFFFF),
    surface: Color(0xFFF4F5F7),
    raised: Color(0xFFFFFFFF),
    selected: Color(0xFFFBE4EB),
    text: Color(0xFF1B1D21),
    textSub: Color(0xFF4D535C),
    border: Color(0xFF767C86),
    divider: Color(0xFFD9DCE1),
    primary: Color(0xFFC95072),
    onPrimary: Color(0xFF10060A),
    primaryText: Color(0xFFA02F50),
    danger: Color(0xFFB3201D),
    onDanger: Color(0xFFFFFFFF),
    success: Color(0xFF176B35),
    warning: Color(0xFF7A4A00),
    rating: Color(0xFF8A5B00),
    tagArtist: Color(0xFF8A4B08),
    tagSeries: Color(0xFF17663F),
    tagCharacter: Color(0xFF1B5E8C),
    tagMediaType: Color(0xFF4353B3),
    tagFree: Color(0xFF7D3F67),
  );

  static const dark = AppColors(
    bg: Color(0xFF121417),
    surface: Color(0xFF1C1F24),
    raised: Color(0xFF262A30),
    selected: Color(0xFF48252F),
    text: Color(0xFFF1F3F5),
    textSub: Color(0xFFBEC4CD),
    border: Color(0xFF8A919C),
    divider: Color(0xFF343941),
    primary: Color(0xFFC95072),
    onPrimary: Color(0xFF10060A),
    primaryText: Color(0xFFF5A3B9),
    danger: Color(0xFFFF9F97),
    onDanger: Color(0xFF2B0A08),
    success: Color(0xFF7BD69A),
    warning: Color(0xFFF2C063),
    rating: Color(0xFFFFD166),
    tagArtist: Color(0xFFE8B27A),
    tagSeries: Color(0xFF7FCFA8),
    tagCharacter: Color(0xFF86C1EA),
    tagMediaType: Color(0xFFA9B8FF),
    tagFree: Color(0xFFDDA6C4),
  );

  Color tag(TagCategory category) => switch (category) {
    TagCategory.artist => tagArtist,
    TagCategory.series => tagSeries,
    TagCategory.character => tagCharacter,
    TagCategory.mediaType => tagMediaType,
    TagCategory.free => tagFree,
  };

  @override
  AppColors copyWith() => this;

  // Theme changes are rare here; switching halfway avoids unreadable mid-tones.
  @override
  AppColors lerp(AppColors? other, double t) => t < 0.5 ? this : other ?? this;
}

extension DesignContext on BuildContext {
  AppColors get colors =>
      Theme.of(this).extension<AppColors>() ??
      (Theme.of(this).brightness == Brightness.dark
          ? AppColors.dark
          : AppColors.light);

  TextTheme get text => Theme.of(this).textTheme;

  Duration motion(Duration duration) =>
      MediaQuery.disableAnimationsOf(this) ? Duration.zero : duration;

  /// Side margin of a page: 16 on phones, 24 from 600 up.
  double get pageMargin =>
      MediaQuery.sizeOf(this).width < Breakpoint.medium ? Space.x16 : Space.x24;

  /// Height of a sideways-scrolling row of chips; grows with the text size.
  double get chipRowHeight =>
      math.max(minTarget, MediaQuery.textScalerOf(this).scale(20) + Space.x24);

  /// Inner padding of an information card.
  double get cardPadding =>
      MediaQuery.sizeOf(this).width < Breakpoint.large ? Space.x16 : Space.x24;

  /// Page margin that also centres the content once [width] passes the
  /// maximum, while the scroll view itself still spans the full width.
  EdgeInsets pageInsets(double width) {
    final side = (width - Pane.content) / 2;
    return EdgeInsets.symmetric(
      horizontal: side > pageMargin ? side : pageMargin,
      vertical: Space.x16,
    );
  }
}

/// For destructive actions. Never styled as the primary button.
ButtonStyle dangerButtonStyle(BuildContext context) => FilledButton.styleFrom(
  backgroundColor: context.colors.danger,
  foregroundColor: context.colors.onDanger,
);

/// Pages are read against a dark surround whatever the system theme is.
class ReaderTheme extends StatelessWidget {
  final Widget child;

  const ReaderTheme({super.key, required this.child});

  @override
  Widget build(BuildContext context) =>
      Theme(data: readerThemeOf(context), child: child);
}
