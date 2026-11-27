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

  double get radiusSmall => dark ? 10 : 7;
  double get radiusMedium => dark ? 14 : 10;
  double get radiusLarge => dark ? 20 : 14;
  double get radiusDialog => dark ? 32 : 14;
  double get radiusCard => dark ? 16 : 14;
  double get radiusNav => 10;
  double get radiusButton => dark ? 999 : radiusMedium;
  double get radiusMode => radiusSmall;
  double get radiusModeTrack => radiusMedium;

  Color get amber => _color(0xffff8c38, 0xfff59e0b);
  Color get amberSoft => _color(0x24ff8c38, 0xfffef3c7);
  Color get download => _color(0xff55adff, 0xff3b82f6);
  Color get accent => _color(0xffff8c38, 0xff9a5308);
  Color get accentHover => _color(0xffffa45e, 0xff92400e);
  Color get accentWash => amberSoft;
  Color get accentBorder => _color(0x61ff8c38, 0x42b45309);
  Color get buttonPrimary => _color(0xffff913f, 0xfff59e0b);
  Color get buttonPrimaryHover => _color(0xffffa45e, 0xffe89108);
  Color get buttonPrimaryPressed => _color(0xffed7b2b, 0xffdd8104);
  Color get buttonText => _color(0xff24170d, 0xff0f172a);
  Color get buttonFill => _color(0xff242527, 0xfff1f5f9);
  Color get buttonHover => _color(0xff303134, 0xffe8edf3);
  Color get dangerText => _color(0xff281215, 0xffffffff);
  Color get success => _color(0xffa1e88d, 0xff15803d);
  Color get successWash => _color(0x1f80d666, 0xffdcfce7);
  Color get warning => _color(0xffffc05a, 0xffb45309);
  Color get error => _color(0xffff858c, 0xffb91c1c);
  Color get errorWash =>
      dark ? error.withValues(alpha: .12) : const Color(0xfffee2e2);

  Color get base => _color(0xff101113, 0xfff6f8fa);
  Color get card => _color(0xff191a1c, 0xffffffff);
  Color get inset => _color(0xff232426, 0xfff1f5f9);
  Color get elevated => _color(0xff202123, 0xffffffff);
  Color get sidebar => _color(0xff111214, 0xfff8fafc);
  Color get sidebarHover => _color(0xff202123, 0xfff1f5f9);
  Color get sidebarActive => _color(0xff422f23, 0x0d0f172a);
  Color get sidebarText => _color(0xffdddddf, 0xff475569);
  Color get sidebarActiveText => text;
  Color get rowHover => _color(0xff2b2c2f, 0xfff8fafc);
  Color get overlay => _color(0xad000000, 0x3d0f172a);
  Color get text => _color(0xfff5f5f6, 0xff0f172a);
  Color get secondary => _color(0xffceced1, 0xff475569);
  Color get tertiary => _color(0xff9b9ca1, 0xff5e6d82);
  Color get disabled => _color(0xff6d6e73, 0xff94a3b8);
  Color get border => _color(0x17ffffff, 0xffe2e8f0);
  Color get line => _color(0x0effffff, 0xfff1f5f9);
  Color get sidebarDivider => dark ? line : border;
  Color get cardBorder => _color(0x17ffffff, 0x120f172a);

  Color get pageScrollThumb => _color(0xff606061, 0xff94a3b8);
  Color get insetScrollThumb => _color(0xff484748, 0xffcbd5e1);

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
            color: Color(0x0a0f172a),
            offset: Offset(0, 1),
            blurRadius: 2,
          ),
          BoxShadow(
            color: Color(0x050f172a),
            offset: Offset(0, 4),
            blurRadius: 12,
          ),
        ];

  static const thumbShadows = [
    BoxShadow(color: Color(0x140f172a), offset: Offset(0, 1), blurRadius: 3),
    BoxShadow(color: Color(0x0a0f172a), offset: Offset(0, 1), blurRadius: 1),
  ];

  /// Chrome paints text fields with a border, but native selects without one
  /// in the dark theme. Both use the same fill, line height and focus color.
  OutlineInputBorder get fieldBorder => OutlineInputBorder(
    borderRadius: BorderRadius.circular(radiusMedium),
    borderSide: BorderSide(color: border),
  );
}
