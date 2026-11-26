import 'package:flutter/material.dart';

const desktopNav = Color(0xff101f2d);
const desktopNavText = Color(0xffedf5ff);
const desktopNavMuted = Color(0xffa5b6c8);
const desktopMint = Color(0xff76e7cd);

ThemeData desktopTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final colors = ColorScheme.fromSeed(
    seedColor: const Color(0xff4675eb),
    brightness: brightness,
    primary: dark ? const Color(0xffa6bbff) : const Color(0xff2858cb),
    onPrimary: dark ? const Color(0xff102355) : Colors.white,
    primaryContainer: dark ? const Color(0xff233a71) : const Color(0xffe4edff),
    onPrimaryContainer: dark
        ? const Color(0xffe3ecff)
        : const Color(0xff183d9c),
    secondaryContainer: dark
        ? const Color(0xff164638)
        : const Color(0xffddf5ed),
    onSecondaryContainer: dark
        ? const Color(0xffa6f3df)
        : const Color(0xff125848),
    surface: dark ? const Color(0xff182838) : Colors.white,
    surfaceContainerLowest: dark
        ? const Color(0xff101b27)
        : const Color(0xffeef3f8),
    surfaceContainerLow: dark ? const Color(0xff182838) : Colors.white,
    surfaceContainer: dark ? const Color(0xff203344) : const Color(0xfff2f6fb),
    surfaceContainerHigh: dark
        ? const Color(0xff253b4d)
        : const Color(0xffe8eef7),
    surfaceContainerHighest: dark
        ? const Color(0xff2c4254)
        : const Color(0xffe1e9f3),
    onSurface: dark ? const Color(0xffeaf2fc) : const Color(0xff17293d),
    onSurfaceVariant: dark ? const Color(0xffaec0d3) : const Color(0xff4e6178),
    outline: dark ? const Color(0xff657f97) : const Color(0xff7d91ab),
    outlineVariant: dark ? const Color(0xff30465a) : const Color(0xffdbe5f0),
  );
  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(12));
  final fieldBorder = OutlineInputBorder(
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
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: colors.outlineVariant),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: colors.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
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
      border: fieldBorder,
      enabledBorder: fieldBorder,
      focusedBorder: fieldBorder.copyWith(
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
