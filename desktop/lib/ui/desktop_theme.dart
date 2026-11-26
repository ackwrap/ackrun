import 'package:flutter/material.dart';

ThemeData desktopTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final colors = ColorScheme.fromSeed(
    seedColor: dark ? const Color(0xfffa9e5b) : const Color(0xff006bdc),
    brightness: brightness,
    primary: dark ? const Color(0xffffa660) : const Color(0xff0068d6),
    onPrimary: dark ? const Color(0xff291407) : Colors.white,
    primaryContainer: dark ? const Color(0xff4b3020) : const Color(0xffe0eafc),
    onPrimaryContainer: dark
        ? const Color(0xffffddc5)
        : const Color(0xff08457f),
    secondaryContainer: dark
        ? const Color(0xff234629)
        : const Color(0xffd6f5d5),
    onSecondaryContainer: dark
        ? const Color(0xffb5edaf)
        : const Color(0xff19502b),
    surface: dark ? const Color(0xff28231f) : const Color(0xfffaf9fa),
    surfaceContainerLowest: dark
        ? const Color(0xff171411)
        : const Color(0xffeeedf0),
    surfaceContainerLow: dark
        ? const Color(0xff211c18)
        : const Color(0xffe4e2e5),
    surfaceContainer: dark ? const Color(0xff322b25) : const Color(0xffeeedf0),
    surfaceContainerHigh: dark
        ? const Color(0xff3c332b)
        : const Color(0xffe4e2e6),
    surfaceContainerHighest: dark
        ? const Color(0xff463a31)
        : const Color(0xffd8d6db),
    onSurface: dark ? const Color(0xfff8efe7) : const Color(0xff1b1d26),
    onSurfaceVariant: dark ? const Color(0xffd3bfb0) : const Color(0xff555868),
    outline: dark ? const Color(0xffa28b7b) : const Color(0xff787b88),
    outlineVariant: dark ? const Color(0xff4a3e35) : const Color(0xffd7d5db),
  );
  const shape = StadiumBorder();
  final field = OutlineInputBorder(
    borderRadius: BorderRadius.circular(18),
    borderSide: BorderSide.none,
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
      elevation: dark ? 2 : 2.5,
      shadowColor: dark ? const Color(0x66000000) : const Color(0x260f1120),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: colors.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(26)),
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
      fillColor: colors.surface,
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
