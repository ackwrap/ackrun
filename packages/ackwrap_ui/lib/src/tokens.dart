import 'package:flutter/material.dart';

enum AckwrapDensity { compact, touch }

/// Native counterpart of frontend/src/styles/{tokens,theme,global}.css.
/// Numbers here are logical pixels, corresponding to CSS px at browser zoom 100%.
class AckwrapTokens extends ThemeExtension<AckwrapTokens> {
  const AckwrapTokens(this.brightness, {this.density = AckwrapDensity.compact});

  static AckwrapTokens of(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<AckwrapTokens>() ?? AckwrapTokens(theme.brightness);
  }

  final Brightness brightness;
  final AckwrapDensity density;
  bool get dark => brightness == Brightness.dark;
  bool get compact => density == AckwrapDensity.compact;
  Color _color(int night, int day) => Color(dark ? night : day);

  @override
  AckwrapTokens copyWith({Brightness? brightness, AckwrapDensity? density}) =>
      AckwrapTokens(
        brightness ?? this.brightness,
        density: density ?? this.density,
      );

  @override
  AckwrapTokens lerp(AckwrapTokens? other, double t) =>
      t < .5 ? this : other ?? this;

  double controlHeight(double compactHeight) =>
      compact || compactHeight >= 48 ? compactHeight : 48;
  double get fieldHeight => controlHeight(34);
  MaterialTapTargetSize get tapTargets =>
      compact ? MaterialTapTargetSize.shrinkWrap : MaterialTapTargetSize.padded;

  static const tableHeaderHeight = 36.0;
  static const dialogInset = 16.0;
  static const dialogHorizontalPadding = 24.0;
  static const dialogVerticalPadding = 16.0;

  double get radiusSmall => dark ? 10 : 8;
  double get radiusMedium => dark ? 14 : 12;
  double get radiusLarge => dark ? 20 : 18;
  double get radiusDialog => dark ? 32 : 28;
  double get radiusCard => dark ? 16 : 24;
  double get radiusNav => dark ? 10 : 13;
  double get radiusButton => dark ? 999 : radiusMedium;
  double get radiusMode => dark ? radiusSmall : 999;
  double get radiusModeTrack => dark ? radiusMedium : 999;

  Color get accent => _color(0xffff8c38, 0xff007aff);
  Color get accentHover => _color(0xffffa45e, 0xff0071e3);
  Color get accentPressed => _color(0xffed7b2b, 0xff005fcc);
  Color get accentWash => accent.withValues(alpha: dark ? .14 : .08);
  Color get accentBorder => _color(0x61ff8c38, 0x3d3b82f6);
  Color get buttonPrimary => _color(0xffff913f, 0xff007aff);
  Color get buttonText => _color(0xff24170d, 0xffffffff);
  Color get buttonFill => _color(0xff242527, 0xffefedf1);
  Color get buttonHover => _color(0xff303134, 0xffe6e3ea);
  Color get dangerText => _color(0xff281215, 0xffffffff);
  Color get success => _color(0xffa1e88d, 0xff177d39);
  Color get successWash => _color(0x1f80d666, 0xffd8f8df);
  Color get warning => _color(0xffffc05a, 0xffd97706);
  Color get error => _color(0xffff858c, 0xffdc2626);
  Color get errorWash => error.withValues(alpha: .12);

  Color get base => _color(0xff101113, 0xffeeecef);
  Color get card => _color(0xff191a1c, 0xfffcfafc);
  Color get inset => _color(0xff232426, 0xffefedf1);
  Color get elevated => _color(0xff202123, 0xfffcfafc);
  Color get sidebar => _color(0xff111214, 0xffe4e2e6);
  Color get sidebarHover => _color(0xff202123, 0xffdad7df);
  Color get sidebarActive =>
      dark ? const Color(0xff422f23) : const Color(0xffd4d1d9);
  Color get sidebarText => _color(0xffdddddf, 0xff484854);
  Color get sidebarActiveText => text;
  Color get rowHover => _color(0xff2b2c2f, 0xffe7eaf3);
  Color get overlay => _color(0xad000000, 0x3d201d2a);
  Color get text => _color(0xfff5f5f6, 0xff1d1d24);
  Color get secondary => _color(0xffceced1, 0xff4b4c5b);
  Color get tertiary => _color(0xff9b9ca1, 0xff7b7a86);
  Color get disabled => _color(0xff6d6e73, 0xff9a9ba5);
  Color get border => _color(0x17ffffff, 0xffdfdce5);
  Color get line => _color(0x0effffff, 0xffe8e5ec);
  Color get cardBorder => dark ? border : const Color(0xccffffff);

  Color get pageScrollThumb => _color(0xff606061, 0xffa7a3a6);
  Color get insetScrollThumb => _color(0xff484748, 0xffd2cdcf);

  List<BoxShadow> get cardShadows => dark
      ? const [
          BoxShadow(
            color: Color(0x2e000000),
            offset: Offset(0, 8),
            blurRadius: 24,
          ),
        ]
      : const [
          BoxShadow(
            color: Color(0x09231d30),
            offset: Offset(0, 2),
            blurRadius: 4,
          ),
          BoxShadow(
            color: Color(0x21231d30),
            offset: Offset(0, 8),
            blurRadius: 20,
            spreadRadius: -5,
          ),
        ];

  /// Chrome paints text fields with a border, but native selects without one
  /// in the dark theme. Both use the same fill, line height and focus color.
  OutlineInputBorder get fieldBorder => OutlineInputBorder(
    borderRadius: BorderRadius.circular(radiusMedium),
    borderSide: BorderSide(color: border),
  );
}
