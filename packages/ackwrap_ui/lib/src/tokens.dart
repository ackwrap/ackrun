import 'package:flutter/material.dart';

enum AckwrapDensity { compact, touch, mobile }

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
  bool get mobile => density == AckwrapDensity.mobile;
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

  double controlHeight(double compactHeight) {
    if (compact || compactHeight >= 48) return compactHeight;
    if (!mobile) return 48;
    if (compactHeight <= 22) return compactHeight;
    if (compactHeight <= 28) return 30;
    if (compactHeight <= 32) return 32;
    if (compactHeight <= 36) return 34;
    return compactHeight;
  }

  double get fieldHeight => controlHeight(34);
  MaterialTapTargetSize get tapTargets => compact || mobile
      ? MaterialTapTargetSize.shrinkWrap
      : MaterialTapTargetSize.padded;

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

  Color get amber => _color(0xffff8c38, 0xffcb861c);
  Color get amberSoft => _color(0x24ff8c38, 0xfffbe5ac);
  Color get download => _color(0xff55adff, 0xff4584bb);
  Color get accent => _color(0xffff8c38, 0xff8c602f);
  Color get accentHover => _color(0xffffa45e, 0xff654426);
  Color get accentWash => amberSoft;
  Color get accentBorder => _color(0x61ff8c38, 0x4d995120);
  Color get buttonPrimary => _color(0xffff913f, 0xffe9a46d);
  Color get buttonPrimaryHover => _color(0xffffa45e, 0xffe29a5f);
  Color get buttonPrimaryPressed => _color(0xffed7b2b, 0xffdc9257);
  Color get buttonText => _color(0xff24170d, 0xff211e18);
  Color get buttonFill => _color(0xff242527, 0xfff2ecd9);
  Color get buttonHover => _color(0xff303134, 0xfff1e1ce);
  Color get dangerText => _color(0xff281215, 0xffffffff);
  Color get success => _color(0xffa1e88d, 0xff346337);
  Color get successWash => _color(0x1f80d666, 0xffe7f1de);
  Color get warning => _color(0xffffc05a, 0xff834515);
  Color get error => _color(0xffff858c, 0xffa13431);
  Color get errorWash =>
      dark ? error.withValues(alpha: .12) : const Color(0xfffae4df);
  Color get latencyGoodBg => _color(0xff263d2d, 0xffe7f1de);
  Color get latencyGoodText => success;
  Color get latencyGoodIndicator => _color(0xff55d781, 0xff259e4c);
  Color get latencyMidBg => _color(0xff483422, 0xfffbe5ac);
  Color get latencyMidText => warning;
  Color get latencyMidIndicator => _color(0xfffacc15, 0xffeab308);
  Color get latencyBadBg => _color(0xff482a30, 0xfffae4df);
  Color get latencyBadText => _color(0xffffabaf, 0xffa13431);
  Color get latencyBadIndicator => _color(0xffff5766, 0xffe83245);

  Color get base => _color(0xff101113, 0xfff7f1e4);
  Color get card => _color(0xff191a1c, 0xfffffefb);
  Color get inset => _color(0xff232426, 0xfff2ecd9);
  Color get elevated => _color(0xff202123, 0xfffffefb);
  Color get sidebar => _color(0xff111214, 0xfff4eedb);
  Color get sidebarHover => _color(0xff202123, 0xfff2ecd9);
  Color get sidebarActive => _color(0xff422f23, 0xfffbe7b9);
  Color get sidebarActiveBorder => _color(0xff56616c, 0xffe7c995);
  Color get sidebarText => _color(0xffdddddf, 0xff4b4033);
  Color get sidebarActiveText => text;
  Color get rowHover => _color(0xff2b2c2f, 0xfffaf3e0);
  Color get overlay => _color(0xad000000, 0x3d483122);
  Color get text => _color(0xfff5f5f6, 0xff211e18);
  Color get secondary => _color(0xffceced1, 0xff4b4033);
  Color get tertiary => _color(0xff9b9ca1, 0xff6a5845);
  Color get disabled => _color(0xff6d6e73, 0xff9e8c76);
  Color get border => _color(0x17ffffff, 0xffded0b6);
  Color get line => _color(0x0effffff, 0xffece4d6);
  Color get sidebarDivider => dark ? line : border;
  Color get cardBorder => _color(0x17ffffff, 0xffcebca0);

  Color get pageScrollThumb => _color(0xff606061, 0xffa28a77);
  Color get insetScrollThumb => _color(0xff484748, 0xffdcc4ab);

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
            color: Color(0x0f633b1b),
            offset: Offset(0, 1),
            blurRadius: 2,
          ),
          BoxShadow(
            color: Color(0x0d633b1b),
            offset: Offset(0, 4),
            blurRadius: 12,
          ),
        ];

  static const thumbShadows = [
    BoxShadow(color: Color(0x21633b1b), offset: Offset(0, 1), blurRadius: 3),
  ];

  /// Chrome paints text fields with a border, but native selects without one
  /// in the dark theme. Both use the same fill, line height and focus color.
  OutlineInputBorder get fieldBorder => OutlineInputBorder(
    borderRadius: BorderRadius.circular(radiusMedium),
    borderSide: BorderSide(color: border),
  );
}
