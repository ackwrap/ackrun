import 'package:flutter/material.dart';

// Match the Ackwrap WebUI roles in frontend/src/styles/tokens.css.
ThemeData desktopTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  Color tone(int night, int day) => Color(dark ? night : day);
  final colors = ColorScheme.fromSeed(
    seedColor: tone(0xffff8c38, 0xff007aff),
    brightness: brightness,
    primary: tone(0xffff8c38, 0xff0064ce),
    onPrimary: tone(0xff24170d, 0xffffffff),
    primaryContainer: tone(0xff422f23, 0xffdbe7f8),
    onPrimaryContainer: tone(0xffffc499, 0xff064889),
    secondaryContainer: tone(0xff273828, 0xffd8f8df),
    onSecondaryContainer: tone(0xffa1e88d, 0xff19502b),
    surface: tone(0xff191a1c, 0xfffcfafc),
    surfaceContainerLowest: tone(0xff101113, 0xffeeecef),
    surfaceContainerLow: tone(0xff111214, 0xffe4e2e6),
    surfaceContainer: tone(0xff232426, 0xffefedf1),
    surfaceContainerHigh: tone(0xff2b2c2f, 0xffe6e3ea),
    surfaceContainerHighest: tone(0xff303134, 0xffd4d1d9),
    onSurface: tone(0xfff5f5f6, 0xff1d1d24),
    onSurfaceVariant: tone(0xffceced1, 0xff4b4c5b),
    outline: tone(0xff9b9ca1, 0xff7b7a86),
    outlineVariant: tone(0xff303134, 0xffdfdce5),
  );
  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(12));
  final field = OutlineInputBorder(
    borderRadius: BorderRadius.circular(12),
    borderSide: BorderSide(color: colors.outlineVariant),
  );
  return ThemeData(
    useMaterial3: true,
    colorScheme: colors,
    scaffoldBackgroundColor: colors.surfaceContainerLowest,
    fontFamily: 'Segoe UI',
    fontFamilyFallback: const ['Microsoft YaHei UI', 'Microsoft YaHei'],
    dividerColor: colors.outlineVariant,
    cardTheme: CardThemeData(
      color: colors.surface,
      surfaceTintColor: Colors.transparent,
      elevation: dark ? 0 : 1,
      shadowColor: const Color(0x1a231d30),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: colors.outlineVariant),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: colors.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(shape: shape),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: shape,
        side: BorderSide(color: colors.outlineVariant),
      ),
    ),
    inputDecorationTheme: InputDecorationThemeData(
      isDense: true,
      filled: true,
      fillColor: colors.surfaceContainer,
      border: field,
      enabledBorder: field,
      focusedBorder: field.copyWith(
        borderSide: BorderSide(color: colors.primary, width: 2),
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: colors.surface,
      indicatorColor: colors.primaryContainer,
      labelTextStyle: WidgetStatePropertyAll(
        TextStyle(
          color: colors.onSurfaceVariant,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
  );
}
