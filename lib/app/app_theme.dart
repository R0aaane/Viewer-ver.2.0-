import 'package:flutter/material.dart';

import 'design_tokens.dart';

final Map<(Brightness, String?), ThemeData> _themes = {};

ThemeData buildAppTheme({
  String? fontFamily,
  Brightness brightness = Brightness.dark,
}) => _themes[(brightness, fontFamily)] ??= _buildAppTheme(
  fontFamily,
  brightness,
);

ThemeData readerThemeOf(BuildContext context) {
  final theme = Theme.of(context);
  return theme.brightness == Brightness.dark
      ? theme
      : buildAppTheme(fontFamily: theme.textTheme.bodyMedium?.fontFamily);
}

ThemeData _buildAppTheme(String? fontFamily, Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final c = dark ? AppColors.dark : AppColors.light;
  final inverse = dark ? AppColors.light : AppColors.dark;

  final scheme =
      ColorScheme.fromSeed(
        seedColor: c.primary,
        brightness: brightness,
      ).copyWith(
        primary: c.primary,
        onPrimary: c.onPrimary,
        primaryContainer: c.selected,
        onPrimaryContainer: c.text,
        secondary: c.primaryText,
        onSecondary: c.bg,
        secondaryContainer: c.selected,
        onSecondaryContainer: c.text,
        tertiary: c.primaryText,
        onTertiary: c.bg,
        tertiaryContainer: c.selected,
        onTertiaryContainer: c.text,
        error: c.danger,
        onError: c.onDanger,
        errorContainer: c.raised,
        onErrorContainer: c.danger,
        surface: c.bg,
        surfaceDim: c.bg,
        surfaceBright: c.raised,
        surfaceContainerLowest: c.bg,
        surfaceContainerLow: c.surface,
        surfaceContainer: c.surface,
        surfaceContainerHigh: c.raised,
        surfaceContainerHighest: c.raised,
        onSurface: c.text,
        onSurfaceVariant: c.textSub,
        outline: c.border,
        outlineVariant: c.divider,
        inverseSurface: inverse.surface,
        onInverseSurface: inverse.text,
        inversePrimary: inverse.primaryText,
        surfaceTint: Colors.transparent,
      );

  final base = ThemeData(
    useMaterial3: true,
    fontFamily: fontFamily,
    colorScheme: scheme,
    brightness: brightness,
    scaffoldBackgroundColor: c.bg,
    // Desktop defaults shrink both; targets stay 48 on every platform.
    visualDensity: VisualDensity.standard,
    materialTapTargetSize: MaterialTapTargetSize.padded,
  );

  TextStyle role(
    double size,
    double lineHeight, {
    bool bold = false,
    Color? color,
  }) => TextStyle(
    fontFamily: fontFamily,
    fontSize: size,
    height: lineHeight / size,
    fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
    letterSpacing: 0,
    color: color ?? c.text,
  );
  final title = role(TypeSize.x32, 44, bold: true);
  final h1 = role(TypeSize.x24, 36, bold: true);
  final h2 = role(TypeSize.x20, 28, bold: true);
  final body = role(TypeSize.x16, 24);
  final bodyBold = role(TypeSize.x16, 24, bold: true);
  // Counts and dates use this role, so digits keep one width.
  const digits = [FontFeature.tabularFigures()];
  final sub = role(TypeSize.x14, 20).copyWith(fontFeatures: digits);
  final subMuted = sub.copyWith(color: c.textSub);
  // Buttons inherit their colour from the button, not from the text role.
  final buttonText = TextStyle(
    fontFamily: fontFamily,
    fontSize: TypeSize.x16,
    height: 1.5,
    fontWeight: FontWeight.w700,
    letterSpacing: 0,
  );

  final textTheme = base.textTheme.merge(
    TextTheme(
      displayLarge: title,
      displayMedium: title,
      displaySmall: title,
      headlineLarge: title,
      headlineMedium: title,
      headlineSmall: h1,
      titleLarge: h1,
      titleMedium: h2,
      titleSmall: bodyBold,
      bodyLarge: body,
      bodyMedium: body,
      bodySmall: subMuted,
      labelLarge: bodyBold,
      labelMedium: sub,
      labelSmall: sub,
    ),
  );

  RoundedRectangleBorder rounded(double radius) =>
      RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius));

  // A 2px ring with a 2px gap, drawn outside the control.
  final focusRing = BorderSide(color: c.primaryText, width: 2, strokeAlign: 3);
  WidgetStateProperty<BorderSide?> ringOr(BorderSide? Function(bool) normal) =>
      WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.focused)
            ? focusRing
            : normal(states.contains(WidgetState.disabled)),
      );

  OutlineInputBorder inputBorder(Color color, [double width = 1]) =>
      OutlineInputBorder(
        borderRadius: BorderRadius.circular(Corner.x8),
        borderSide: BorderSide(color: color, width: width),
      );
  final inputTheme = InputDecorationTheme(
    isDense: true,
    filled: true,
    fillColor: c.bg,
    contentPadding: const EdgeInsets.symmetric(
      horizontal: Space.x12,
      vertical: Space.x12,
    ),
    // Visible labels sit above the field (LabeledField); the one inside is
    // only for screen readers and must not hide the hint.
    floatingLabelBehavior: FloatingLabelBehavior.always,
    labelStyle: subMuted,
    floatingLabelStyle: subMuted,
    hintStyle: body.copyWith(color: c.textSub),
    helperStyle: subMuted,
    helperMaxLines: 6,
    errorStyle: sub.copyWith(color: c.danger),
    errorMaxLines: 3,
    prefixIconColor: c.textSub,
    suffixIconColor: c.textSub,
    border: inputBorder(c.border),
    enabledBorder: inputBorder(c.border),
    disabledBorder: inputBorder(c.divider),
    focusedBorder: inputBorder(c.primaryText, 2),
    errorBorder: inputBorder(c.danger),
    focusedErrorBorder: inputBorder(c.danger, 2),
  );

  const buttonPadding = EdgeInsets.symmetric(
    horizontal: Space.x24,
    vertical: Space.x8,
  );
  const buttonSize = Size(0, minTarget);

  return base.copyWith(
    extensions: [c],
    textTheme: textTheme,
    focusColor: c.primaryText.withValues(alpha: 0.24),
    hoverColor: c.text.withValues(alpha: 0.06),
    iconTheme: IconThemeData(color: c.text, size: IconSize.x24),
    appBarTheme: AppBarTheme(
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      surfaceTintColor: Colors.transparent,
      backgroundColor: c.bg,
      foregroundColor: c.text,
      titleTextStyle: h2,
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: c.surface,
      surfaceTintColor: Colors.transparent,
      indicatorColor: c.selected,
      height: 64,
      labelTextStyle: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? sub.copyWith(fontWeight: FontWeight.w700, color: c.primaryText)
            : subMuted,
      ),
      iconTheme: WidgetStateProperty.resolveWith(
        (states) => IconThemeData(
          size: IconSize.x24,
          color: states.contains(WidgetState.selected)
              ? c.primaryText
              : c.textSub,
        ),
      ),
    ),
    navigationRailTheme: NavigationRailThemeData(
      backgroundColor: c.surface,
      indicatorColor: c.selected,
      labelType: NavigationRailLabelType.all,
      minWidth: 80,
      selectedIconTheme: IconThemeData(
        size: IconSize.x24,
        color: c.primaryText,
      ),
      unselectedIconTheme: IconThemeData(size: IconSize.x24, color: c.textSub),
      selectedLabelTextStyle: sub.copyWith(
        fontWeight: FontWeight.w700,
        color: c.primaryText,
      ),
      unselectedLabelTextStyle: subMuted,
    ),
    drawerTheme: DrawerThemeData(backgroundColor: c.surface, elevation: 0),
    tooltipTheme: TooltipThemeData(
      waitDuration: const Duration(milliseconds: 500),
      padding: const EdgeInsets.symmetric(
        horizontal: Space.x12,
        vertical: Space.x8,
      ),
      textStyle: sub.copyWith(color: inverse.text),
      decoration: BoxDecoration(
        color: inverse.surface,
        borderRadius: BorderRadius.circular(Corner.x8),
      ),
    ),
    dividerTheme: DividerThemeData(thickness: 1, space: 1, color: c.divider),
    cardTheme: CardThemeData(
      elevation: 0,
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      color: c.surface,
      surfaceTintColor: Colors.transparent,
      shape: rounded(Corner.x12),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: c.primary,
        foregroundColor: c.onPrimary,
        minimumSize: buttonSize,
        padding: buttonPadding,
        textStyle: buttonText,
        shape: rounded(Corner.x8),
      ).copyWith(side: ringOr((_) => null)),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        elevation: 0,
        backgroundColor: c.raised,
        foregroundColor: c.text,
        minimumSize: buttonSize,
        padding: buttonPadding,
        textStyle: buttonText,
        shape: rounded(Corner.x8),
      ).copyWith(side: ringOr((_) => BorderSide(color: c.border))),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style:
          OutlinedButton.styleFrom(
            foregroundColor: c.text,
            minimumSize: buttonSize,
            padding: buttonPadding,
            textStyle: buttonText,
            shape: rounded(Corner.x8),
          ).copyWith(
            side: ringOr(
              (disabled) => BorderSide(color: disabled ? c.divider : c.border),
            ),
          ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: c.primaryText,
        minimumSize: const Size(minTarget, minTarget),
        padding: const EdgeInsets.symmetric(
          horizontal: Space.x12,
          vertical: Space.x8,
        ),
        textStyle: buttonText,
        shape: rounded(Corner.x8),
      ).copyWith(side: ringOr((_) => null)),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        minimumSize: const Size(minTarget, minTarget),
        iconSize: IconSize.x24,
        padding: const EdgeInsets.all(Space.x8),
        shape: rounded(Corner.x8),
      ).copyWith(side: ringOr((_) => null)),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style:
          SegmentedButton.styleFrom(
            minimumSize: buttonSize,
            textStyle: buttonText,
            foregroundColor: c.text,
            selectedForegroundColor: c.primaryText,
            selectedBackgroundColor: c.selected,
            shape: rounded(Corner.x8),
          ).copyWith(
            side: WidgetStatePropertyAll(BorderSide(color: c.border)),
          ),
    ),
    chipTheme: base.chipTheme.copyWith(
      backgroundColor: c.bg,
      selectedColor: c.selected,
      disabledColor: c.surface,
      checkmarkColor: c.primaryText,
      deleteIconColor: c.textSub,
      iconTheme: IconThemeData(color: c.textSub, size: IconSize.x16),
      labelStyle: sub,
      secondaryLabelStyle: sub.copyWith(
        color: c.primaryText,
        fontWeight: FontWeight.w700,
      ),
      padding: const EdgeInsets.symmetric(
        horizontal: Space.x4,
        vertical: Space.x4,
      ),
      labelPadding: const EdgeInsets.symmetric(horizontal: Space.x4),
      shape: const StadiumBorder(),
      side: WidgetStateBorderSide.resolveWith((states) {
        if (states.contains(WidgetState.focused)) {
          return BorderSide(color: c.primaryText, width: 2);
        }
        if (states.contains(WidgetState.selected)) {
          return BorderSide(color: c.primaryText);
        }
        return BorderSide(
          color: states.contains(WidgetState.disabled) ? c.divider : c.border,
        );
      }),
    ),
    checkboxTheme: CheckboxThemeData(
      side: BorderSide(color: c.border, width: 2),
      shape: rounded(Corner.x4),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: c.primary,
      linearTrackColor: c.divider,
      linearMinHeight: 4,
    ),
    tabBarTheme: TabBarThemeData(
      labelColor: c.primaryText,
      unselectedLabelColor: c.textSub,
      indicatorColor: c.primaryText,
      dividerColor: c.divider,
      labelStyle: buttonText,
      unselectedLabelStyle: buttonText.copyWith(fontWeight: FontWeight.w400),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      showCloseIcon: true,
      backgroundColor: inverse.surface,
      closeIconColor: inverse.text,
      actionTextColor: inverse.primaryText,
      contentTextStyle: body.copyWith(color: inverse.text),
      shape: rounded(Corner.x8),
    ),
    listTileTheme: ListTileThemeData(
      dense: false,
      minTileHeight: minTarget,
      minVerticalPadding: Space.x4,
      iconColor: c.textSub,
      contentPadding: const EdgeInsets.symmetric(horizontal: Space.x12),
      horizontalTitleGap: Space.x12,
      minLeadingWidth: IconSize.x24,
      titleTextStyle: body,
      subtitleTextStyle: subMuted,
      selectedColor: c.primaryText,
      selectedTileColor: c.selected,
      shape: rounded(Corner.x8),
    ),
    expansionTileTheme: const ExpansionTileThemeData(
      shape: Border(),
      collapsedShape: Border(),
    ),
    inputDecorationTheme: inputTheme,
    dropdownMenuTheme: DropdownMenuThemeData(
      textStyle: body,
      inputDecorationTheme: inputTheme,
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: c.raised,
      surfaceTintColor: Colors.transparent,
      textStyle: body,
      labelTextStyle: WidgetStatePropertyAll(body),
      shape: rounded(Corner.x8),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: c.raised,
      surfaceTintColor: Colors.transparent,
      titleTextStyle: h2,
      contentTextStyle: body,
      actionsPadding: const EdgeInsets.fromLTRB(
        Space.x24,
        Space.x8,
        Space.x24,
        Space.x24,
      ),
      insetPadding: const EdgeInsets.all(Space.x16),
      constraints: const BoxConstraints(minWidth: 280, maxWidth: Pane.dialog),
      shape: rounded(Corner.x16),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: c.raised,
      modalBackgroundColor: c.raised,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Corner.x16)),
      ),
    ),
  );
}
