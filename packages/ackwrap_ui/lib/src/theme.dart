import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;

import 'tokens.dart';

part 'glass.dart';

enum AckwrapAppearance {
  system(ThemeMode.system),
  light(ThemeMode.light),
  dark(ThemeMode.dark),
  glass(ThemeMode.system);

  const AckwrapAppearance(this.mode);
  final ThemeMode mode;
}

/// Share the same palette selection and lazy theme cache across both hosts.
class AckwrapThemes {
  AckwrapThemes({this.density = AckwrapDensity.compact});
  final AckwrapDensity density;
  final _cache = <(Brightness, bool), ThemeData>{};

  ThemeData resolve(AckwrapAppearance appearance, Brightness brightness) {
    final glass = appearance == AckwrapAppearance.glass;
    return _cache.putIfAbsent((
      brightness,
      glass,
    ), () => ackwrapTheme(brightness, density: density, glass: glass));
  }
}

enum AckwrapButtonSize {
  small(28, 12, 13),
  regular(32, 14, 13),
  field(34, 12, 13),
  large(36, 16, 14),
  action(32, 12, 13),
  toolbar(28, 12, 13),
  table(32, 10, 12),
  row(28, 8, 12);

  const AckwrapButtonSize(this.height, this.inset, this.fontSize);
  final double height, inset, fontSize;
}

enum AckwrapButtonVariant {
  primary,
  secondary,
  ghost,
  successAction,
  danger,
  dangerAction,
}

ButtonStyle ackwrapButtonStyle(
  BuildContext context, {
  AckwrapButtonVariant variant = AckwrapButtonVariant.secondary,
  AckwrapButtonSize size = AckwrapButtonSize.regular,
}) => _buttonStyle(
  AckwrapTokens.of(context),
  variant,
  size,
  baseTextStyle: Theme.of(context).textTheme.labelLarge,
);

ButtonStyle _buttonStyle(
  AckwrapTokens t,
  AckwrapButtonVariant variant,
  AckwrapButtonSize size, {
  TextStyle? baseTextStyle,
}) {
  final (background, foreground, hovered) = switch (variant) {
    AckwrapButtonVariant.primary => (
      t.buttonPrimary,
      t.buttonText,
      t.buttonPrimaryHover,
    ),
    AckwrapButtonVariant.secondary => (t.buttonFill, t.text, t.buttonHover),
    AckwrapButtonVariant.ghost => (
      Colors.transparent,
      t.secondary,
      t.sidebarHover,
    ),
    AckwrapButtonVariant.successAction => (
      t.successWash,
      t.success,
      t.success.withValues(alpha: .20),
    ),
    AckwrapButtonVariant.danger => (t.error, t.dangerText, t.error),
    AckwrapButtonVariant.dangerAction => (
      t.errorWash,
      t.error,
      t.error.withValues(alpha: .20),
    ),
  };
  final outlined = variant == AckwrapButtonVariant.secondary;
  final table = size == AckwrapButtonSize.table;
  final dangerAction = variant == AckwrapButtonVariant.dangerAction;
  final successAction = variant == AckwrapButtonVariant.successAction;
  final ghost = variant == AckwrapButtonVariant.ghost;
  return ButtonStyle(
    minimumSize: WidgetStatePropertyAll(Size(0, t.controlHeight(size.height))),
    padding: WidgetStatePropertyAll(
      EdgeInsets.symmetric(horizontal: size.inset, vertical: 4),
    ),
    textStyle: WidgetStatePropertyAll(
      (baseTextStyle ?? const TextStyle()).copyWith(
        fontSize: size.fontSize,
        letterSpacing: 0,
        height: size == AckwrapButtonSize.toolbar ? 16 / 13 : 1.38,
        fontWeight: switch (size) {
          AckwrapButtonSize.action ||
          AckwrapButtonSize.toolbar => FontWeight.w400,
          _ => FontWeight.w500,
        },
      ),
    ),
    shape: WidgetStatePropertyAll(
      RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(
          size == AckwrapButtonSize.field ? t.radiusSmall : t.radiusButton,
        ),
      ),
    ),
    foregroundColor: WidgetStateProperty.resolveWith((states) {
      if (states.contains(WidgetState.disabled)) {
        return t.dark || successAction
            ? foreground.withValues(alpha: .5)
            : const Color(0xff9ca3af);
      }
      return foreground;
    }),
    backgroundColor: WidgetStateProperty.resolveWith((states) {
      if (states.contains(WidgetState.disabled)) {
        return t.dark || ghost || successAction
            ? background.withValues(alpha: background.a * .5)
            : const Color(0xffe5e7eb);
      }
      if (states.contains(WidgetState.pressed) &&
          variant == AckwrapButtonVariant.primary) {
        return t.buttonPrimaryPressed;
      }
      return states.contains(WidgetState.hovered) ? hovered : background;
    }),
    side: WidgetStateProperty.resolveWith((states) {
      if (states.contains(WidgetState.disabled)) {
        return !t.dark && !ghost && !successAction
            ? const BorderSide(color: Color(0xffd1d5db))
            : BorderSide(
                color: outlined && !table ? t.line : Colors.transparent,
              );
      }
      if (states.contains(WidgetState.focused)) {
        return BorderSide(color: t.accent, width: 1.5);
      }
      if (outlined && states.contains(WidgetState.hovered)) {
        return BorderSide(color: t.accentBorder);
      }
      return BorderSide(
        color: dangerAction
            ? t.error.withValues(alpha: .34)
            : outlined && !table && t.dark
            ? t.border
            : Colors.transparent,
      );
    }),
    overlayColor: const WidgetStatePropertyAll(Colors.transparent),
    splashFactory: NoSplash.splashFactory,
    elevation: const WidgetStatePropertyAll(0),
    tapTargetSize: t.tapTargets,
    visualDensity: VisualDensity.standard,
    animationDuration: const Duration(milliseconds: 150),
  );
}

ThemeData ackwrapTheme(
  Brightness brightness, {
  AckwrapDensity density = AckwrapDensity.compact,
  TargetPlatform? platform,
  bool glass = false,
}) {
  final t = AckwrapTokens(brightness, density: density, glass: glass);
  final target = platform ?? defaultTargetPlatform;
  final colors =
      ColorScheme.fromSeed(
        seedColor: t.accent,
        brightness: brightness,
      ).copyWith(
        primary: t.accent,
        onPrimary: t.dark ? t.buttonText : Colors.white,
        primaryContainer: Color.alphaBlend(t.accentWash, t.inset),
        onPrimaryContainer: t.accentHover,
        secondaryContainer: Color.alphaBlend(t.successWash, t.card),
        onSecondaryContainer: t.success,
        tertiary: t.warning,
        error: t.error,
        onError: t.dangerText,
        errorContainer: Color.alphaBlend(t.errorWash, t.card),
        onErrorContainer: t.error,
        surface: t.card,
        surfaceContainerLowest: t.base,
        surfaceContainerLow: t.sidebar,
        surfaceContainer: t.inset,
        surfaceContainerHigh: t.rowHover,
        surfaceContainerHighest: t.buttonHover,
        onSurface: t.text,
        onSurfaceVariant: t.secondary,
        outline: t.tertiary,
        outlineVariant: t.border,
      );
  const compactType = TextTheme(
    headlineSmall: TextStyle(
      fontSize: 26,
      height: 1.3,
      letterSpacing: -.91,
      fontWeight: FontWeight.w700,
    ),
    titleLarge: TextStyle(
      fontSize: 16,
      height: 1.5,
      fontWeight: FontWeight.w600,
    ),
    titleMedium: TextStyle(
      fontSize: 14,
      height: 1.43,
      fontWeight: FontWeight.w600,
    ),
    titleSmall: TextStyle(
      fontSize: 13,
      height: 1.5,
      fontWeight: FontWeight.w600,
    ),
    // The Material desktop editable style is bodyLarge; WebUI fields are 12px.
    bodyLarge: TextStyle(fontSize: 12, height: 1.5),
    bodyMedium: TextStyle(fontSize: 13, height: 1.5),
    bodySmall: TextStyle(fontSize: 12, height: 1.5),
    labelLarge: TextStyle(
      fontSize: 13,
      height: 1.38,
      fontWeight: FontWeight.w500,
    ),
    labelMedium: TextStyle(
      fontSize: 12,
      height: 1.42,
      fontWeight: FontWeight.w500,
    ),
    labelSmall: TextStyle(
      fontSize: 11,
      height: 1.45,
      fontWeight: FontWeight.w500,
    ),
  );
  final type = t.compact || t.mobile
      ? compactType
      : compactType.copyWith(
          bodyLarge: const TextStyle(fontSize: 14, height: 1.5),
          bodyMedium: const TextStyle(fontSize: 14, height: 1.5),
        );
  final windows = target == TargetPlatform.windows;
  final font = windows ? 'Segoe UI' : null;
  final fontFallback = windows
      ? const ['Microsoft YaHei', 'Segoe UI Emoji', 'Segoe UI Symbol']
      : null;
  final input = t.fieldBorder;
  return ThemeData(
    useMaterial3: true,
    platform: target,
    colorScheme: colors,
    extensions: [t],
    visualDensity: VisualDensity.standard,
    scaffoldBackgroundColor: t.base,
    fontFamily: font,
    fontFamilyFallback: fontFallback,
    textTheme: type,
    dividerColor: t.line,
    cardTheme: CardThemeData(
      color: t.glass ? t.card.withValues(alpha: .89) : t.card,
      surfaceTintColor: Colors.transparent,
      shadowColor: t.glass
          ? t.cardShadows.first.color
          : t.dark
          ? const Color(0x4d231d30)
          : const Color(0x406d532f),
      elevation: 2,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(t.radiusCard),
        side: BorderSide(color: t.cardBorder),
      ),
    ),
    dialogTheme: DialogThemeData(barrierColor: t.overlay),
    filledButtonTheme: FilledButtonThemeData(
      style: _buttonStyle(
        t,
        AckwrapButtonVariant.primary,
        AckwrapButtonSize.regular,
        baseTextStyle: TextStyle(
          fontFamily: font,
          fontFamilyFallback: fontFallback,
        ),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: _buttonStyle(
        t,
        AckwrapButtonVariant.secondary,
        AckwrapButtonSize.regular,
        baseTextStyle: TextStyle(
          fontFamily: font,
          fontFamilyFallback: fontFallback,
        ),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: _buttonStyle(
        t,
        AckwrapButtonVariant.ghost,
        AckwrapButtonSize.regular,
        baseTextStyle: TextStyle(
          fontFamily: font,
          fontFamilyFallback: fontFallback,
        ),
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style:
          _buttonStyle(
            t,
            AckwrapButtonVariant.ghost,
            AckwrapButtonSize.regular,
            baseTextStyle: TextStyle(
              fontFamily: font,
              fontFamilyFallback: fontFallback,
            ),
          ).copyWith(
            minimumSize: WidgetStatePropertyAll(
              Size.square(t.controlHeight(32)),
            ),
            padding: const WidgetStatePropertyAll(EdgeInsets.all(6)),
            iconSize: const WidgetStatePropertyAll(16),
          ),
    ),
    checkboxTheme: CheckboxThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(3)),
      side: WidgetStateBorderSide.resolveWith(
        (states) => BorderSide(
          color: states.contains(WidgetState.focused) ? t.accent : t.tertiary,
        ),
      ),
      fillColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled)) return t.buttonHover;
        return states.contains(WidgetState.selected) ? t.amber : t.buttonFill;
      }),
      checkColor: WidgetStatePropertyAll(t.buttonText),
      materialTapTargetSize: t.tapTargets,
    ),
    inputDecorationTheme: InputDecorationThemeData(
      isDense: true,
      filled: true,
      fillColor: t.buttonFill,
      hoverColor: Colors.transparent,
      constraints: BoxConstraints(minHeight: t.fieldHeight),
      contentPadding: EdgeInsets.symmetric(
        horizontal: 10,
        vertical: t.mobile ? 6 : 8 + t.extraVerticalPadding,
      ),
      prefixIconConstraints: const BoxConstraints(minWidth: 32, minHeight: 20),
      suffixIconConstraints: const BoxConstraints(minWidth: 28, minHeight: 20),
      labelStyle: type.bodySmall?.copyWith(color: t.secondary),
      floatingLabelStyle: type.bodySmall?.copyWith(color: t.secondary),
      hintStyle: type.bodySmall?.copyWith(color: t.tertiary),
      helperStyle: type.bodySmall?.copyWith(color: t.tertiary),
      errorStyle: type.bodySmall?.copyWith(color: t.error),
      border: input,
      enabledBorder: input,
      disabledBorder: input,
      focusedBorder: input.copyWith(borderSide: BorderSide(color: t.accent)),
      errorBorder: input.copyWith(borderSide: BorderSide(color: t.error)),
      focusedErrorBorder: input.copyWith(
        borderSide: BorderSide(color: t.error, width: 1.5),
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: t.elevated,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(t.radiusLarge),
        side: BorderSide(color: t.border),
      ),
      surfaceTintColor: Colors.transparent,
      textStyle: type.bodyMedium?.copyWith(
        color: t.text,
        fontFamily: font,
        fontFamilyFallback: fontFallback,
      ),
      position: PopupMenuPosition.under,
    ),
    scrollbarTheme: ScrollbarThemeData(
      radius: const Radius.circular(999),
      thickness: const WidgetStatePropertyAll(6),
      thumbColor: WidgetStateProperty.resolveWith(
        (states) =>
            states.contains(WidgetState.hovered) ? t.tertiary : t.border,
      ),
    ),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: t.accent,
      selectionColor: t.accent.withValues(alpha: .32),
    ),
  );
}
