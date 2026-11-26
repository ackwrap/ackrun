import 'package:flutter/material.dart';

// Surface and accent roles match Ackwrap's WebUI.
ThemeData desktopTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  Color tone(int night, int day) => Color(dark ? night : day);
  final colors = ColorScheme.fromSeed(
    seedColor: tone(0xffff8c38, 0xff0064ce),
    brightness: brightness,
    primary: tone(0xffff8c38, 0xff0064ce),
    onPrimary: tone(0xff24170d, 0xffffffff),
    primaryContainer: tone(0xff422f23, 0xffe5eefb),
    onPrimaryContainer: tone(0xffffc39b, 0xff174a84),
    secondaryContainer: tone(0xff29362f, 0xffe2f3e9),
    onSecondaryContainer: tone(0xffa8d9b6, 0xff27603f),
    surface: tone(0xff191a1c, 0xffffffff),
    surfaceContainerLowest: tone(0xff101113, 0xfff5f7fa),
    surfaceContainerLow: tone(0xff111214, 0xffeef1f6),
    surfaceContainer: tone(0xff232426, 0xfff1f4f8),
    surfaceContainerHigh: tone(0xff2b2c2f, 0xffe5eaf2),
    surfaceContainerHighest: tone(0xff303134, 0xffdce3ed),
    onSurface: tone(0xfff5f5f6, 0xff1d2837),
    onSurfaceVariant: tone(0xffceced1, 0xff506075),
    outline: tone(0xff9b9ca1, 0xff627187),
    outlineVariant: tone(0xff303134, 0xffd9e1eb),
  );
  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(8));
  final field = OutlineInputBorder(
    borderRadius: BorderRadius.circular(8),
    borderSide: BorderSide(color: colors.outlineVariant),
  );
  const type = TextTheme(
    headlineSmall: TextStyle(
      fontSize: 24,
      height: 1.27,
      fontWeight: FontWeight.w600,
    ),
    titleLarge: TextStyle(
      fontSize: 18,
      height: 1.33,
      fontWeight: FontWeight.w600,
    ),
    titleMedium: TextStyle(
      fontSize: 14,
      height: 1.43,
      fontWeight: FontWeight.w500,
    ),
    titleSmall: TextStyle(
      fontSize: 13,
      height: 1.46,
      fontWeight: FontWeight.w600,
    ),
    bodyLarge: TextStyle(fontSize: 14, height: 1.43),
    bodyMedium: TextStyle(fontSize: 13, height: 1.46),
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
  const buttonSize = Size(68, 36);
  const buttonPadding = EdgeInsets.symmetric(horizontal: 12);
  return ThemeData(
    useMaterial3: true,
    colorScheme: colors,
    visualDensity: VisualDensity.standard,
    scaffoldBackgroundColor: colors.surfaceContainerLowest,
    fontFamily: 'Segoe UI',
    fontFamilyFallback: const ['Microsoft YaHei UI', 'Microsoft YaHei'],
    textTheme: type,
    dividerColor: colors.outlineVariant,
    cardTheme: CardThemeData(
      color: colors.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: colors.outlineVariant),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: tone(0xff202123, 0xffffffff),
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: colors.outlineVariant),
      ),
      actionsPadding: const EdgeInsets.fromLTRB(22, 8, 22, 18),
      titleTextStyle: type.titleLarge?.copyWith(
        color: colors.onSurface,
        fontFamily: 'Segoe UI',
        fontFamilyFallback: const ['Microsoft YaHei UI', 'Microsoft YaHei'],
      ),
      contentTextStyle: type.bodyMedium?.copyWith(
        color: colors.onSurfaceVariant,
        fontFamily: 'Segoe UI',
        fontFamilyFallback: const ['Microsoft YaHei UI', 'Microsoft YaHei'],
      ),
      barrierColor: Colors.black.withValues(alpha: dark ? .58 : .36),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        shape: shape,
        minimumSize: buttonSize,
        padding: buttonPadding,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: shape,
        minimumSize: buttonSize,
        padding: buttonPadding,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        side: BorderSide(color: colors.outlineVariant),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        shape: shape,
        minimumSize: buttonSize,
        padding: buttonPadding,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    ),
    inputDecorationTheme: InputDecorationThemeData(
      isDense: true,
      filled: true,
      fillColor: colors.surfaceContainer,
      constraints: const BoxConstraints(minHeight: 40),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      labelStyle: type.bodySmall?.copyWith(color: colors.onSurfaceVariant),
      floatingLabelStyle: type.bodySmall?.copyWith(
        color: colors.onSurfaceVariant,
      ),
      hintStyle: type.bodyMedium?.copyWith(color: colors.outline),
      helperStyle: type.bodySmall?.copyWith(color: colors.outline),
      errorStyle: type.bodySmall?.copyWith(color: colors.error),
      border: field,
      enabledBorder: field,
      focusedBorder: field.copyWith(
        borderSide: BorderSide(color: colors.primary, width: 1.4),
      ),
      errorBorder: field.copyWith(borderSide: BorderSide(color: colors.error)),
      focusedErrorBorder: field.copyWith(
        borderSide: BorderSide(color: colors.error, width: 1.4),
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: colors.surfaceContainerHigh,
      shape: shape,
      surfaceTintColor: Colors.transparent,
      position: PopupMenuPosition.under,
    ),
  );
}
