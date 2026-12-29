import 'package:material_ui/material_ui.dart';

enum AckwrapDensity { compact, touch, mobile, standard, comfortable }

/// Native counterpart of frontend/src/styles/{tokens,theme,global}.css.
/// Numbers here are logical pixels, corresponding to CSS px at browser zoom 100%.
class AckwrapTokens extends ThemeExtension<AckwrapTokens> {
  const AckwrapTokens(
    this.brightness, {
    this.density = AckwrapDensity.compact,
    this.glass = false,
  });

  static AckwrapTokens of(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<AckwrapTokens>() ?? AckwrapTokens(theme.brightness);
  }

  final Brightness brightness;
  final bool glass;
  final AckwrapDensity density;
  bool get dark => brightness == Brightness.dark;
  // Desktop variants share typography and pointer-sized hit targets.
  bool get compact => !mobile && density != AckwrapDensity.touch;
  bool get mobile => density == AckwrapDensity.mobile;
  Color _color(int night, int day) => Color(dark ? night : day);

  @override
  AckwrapTokens copyWith({
    Brightness? brightness,
    AckwrapDensity? density,
    bool? glass,
  }) => AckwrapTokens(
    brightness ?? this.brightness,
    density: density ?? this.density,
    glass: glass ?? this.glass,
  );

  @override
  AckwrapTokens lerp(AckwrapTokens? other, double t) =>
      t < .5 ? this : other ?? this;

  double get extraVerticalPadding => switch (density) {
    AckwrapDensity.standard => 2,
    AckwrapDensity.comfortable => 4,
    _ => 0,
  };

  double controlHeight(double compactHeight) {
    if (compact && compactHeight >= 26 && compactHeight < 48) {
      return (compactHeight + 2 * extraVerticalPadding).clamp(0, 48);
    }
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
  double get radiusCard => glass
      ? 27
      : dark
      ? 16
      : 14;
  double get radiusNav => glass ? 24 : 10;
  double get radiusButton => glass || dark ? 999 : radiusMedium;
  double get radiusMode => radiusSmall;
  double get radiusModeTrack => radiusMedium;

  Color get amber =>
      glass ? _color(0xff88c4ff, 0xff005cc5) : _color(0xffff8c38, 0xffcb861c);
  Color get amberSoft =>
      glass ? _color(0xff203952, 0xffe0edfe) : _color(0x24ff8c38, 0xfffbe5ac);
  Color get download => _color(0xff55adff, 0xff4584bb);
  Color get accent =>
      glass ? _color(0xffa6d5ff, 0xff005cc5) : _color(0xffff8c38, 0xff8c602f);
  Color get accentHover =>
      glass ? _color(0xffb7e2ff, 0xff004795) : _color(0xffffa45e, 0xff654426);
  Color get accentWash => amberSoft;
  Color get accentBorder =>
      glass ? _color(0xff4773ab, 0xffa8c3e5) : _color(0x61ff8c38, 0x4d995120);
  Color get buttonPrimary =>
      glass ? _color(0xff88c4ff, 0xff0064d6) : _color(0xffff913f, 0xffe9a46d);
  Color get buttonPrimaryHover =>
      glass ? _color(0xffa3d9ff, 0xff0053b5) : _color(0xffffa45e, 0xffe29a5f);
  Color get buttonPrimaryPressed =>
      glass ? _color(0xff69b8ff, 0xff00479a) : _color(0xffed7b2b, 0xffdc9257);
  Color get buttonText =>
      glass ? _color(0xff071c35, 0xffffffff) : _color(0xff24170d, 0xff211e18);
  Color get buttonFill =>
      glass ? _color(0xff202b3d, 0xffeff1f4) : _color(0xff242527, 0xfff2ecd9);
  Color get buttonHover =>
      glass ? _color(0xff374760, 0xffe3e8ef) : _color(0xff303134, 0xfff1e1ce);
  Color get dangerText => _color(0xff281215, 0xffffffff);
  Color get success =>
      glass ? _color(0xff70e7b2, 0xff076644) : _color(0xffa1e88d, 0xff346337);
  Color get successWash =>
      glass ? _color(0xff133d38, 0xffd6f7e8) : _color(0x1f80d666, 0xffe7f1de);
  Color get warning =>
      glass ? _color(0xffffcc77, 0xff854600) : _color(0xffffc05a, 0xff834515);
  Color get error =>
      glass ? _color(0xffff9ba9, 0xffb01939) : _color(0xffff858c, 0xffa13431);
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

  Color get base =>
      glass ? _color(0xff101a2b, 0xffeef0f3) : _color(0xff101113, 0xfff7f1e4);
  Color get card =>
      glass ? _color(0xff2a3546, 0xffffffff) : _color(0xff191a1c, 0xfffffefb);
  Color get inset =>
      glass ? _color(0xff202b3d, 0xffeff1f4) : _color(0xff232426, 0xfff2ecd9);
  // Tables and metrics can reuse the blur already painted by their card.
  // Keep pinned cells opaque when other columns scroll underneath.
  Color panelInset(BuildContext context, {bool strong = false}) {
    if (!glass || MediaQuery.highContrastOf(context)) return inset;
    return _color(0xff112137, 0xfff8fcff).withValues(alpha: strong ? .42 : .24);
  }

  Color get elevated =>
      glass ? _color(0xff2b384d, 0xfff9fafb) : _color(0xff202123, 0xfffffefb);
  Color get sidebar =>
      glass ? _color(0xff162338, 0xfff3f5f7) : _color(0xff111214, 0xfff4eedb);
  Color get sidebarHover =>
      glass ? _color(0xff33435a, 0xffe8edf3) : _color(0xff202123, 0xfff2ecd9);
  Color get sidebarActive =>
      glass ? _color(0xff203952, 0xffe0edfe) : _color(0xff422f23, 0xfffbe7b9);
  Color get sidebarActiveBorder =>
      glass ? _color(0xff485b70, 0xffffffff) : _color(0xff56616c, 0xffe7c995);
  Color get sidebarText =>
      glass ? _color(0xfff7faff, 0xff191c21) : _color(0xffdddddf, 0xff4b4033);
  Color get sidebarActiveText => glass ? accent : text;
  Color get rowHover =>
      glass ? _color(0xff33435a, 0xffe8edf3) : _color(0xff2b2c2f, 0xfffaf3e0);
  Color get overlay => _color(0xad000000, 0x3d483122);
  Color get text =>
      glass ? _color(0xfff7faff, 0xff191c21) : _color(0xfff5f5f6, 0xff211e18);
  Color get secondary =>
      glass ? _color(0xffd8e1f0, 0xff404650) : _color(0xffceced1, 0xff4b4033);
  Color get tertiary =>
      glass ? _color(0xffb9c7db, 0xff565f6d) : _color(0xff9b9ca1, 0xff6a5845);
  Color get disabled =>
      glass ? _color(0xff94a2b8, 0xff737984) : _color(0xff6d6e73, 0xff9e8c76);
  Color get border =>
      glass ? _color(0xff435169, 0xffd9dde3) : _color(0x17ffffff, 0xffded0b6);
  Color get line =>
      glass ? _color(0xff39475c, 0xffe6e8ec) : _color(0x0effffff, 0xffece4d6);
  Color get sidebarDivider => dark ? line : border;
  Color get cardBorder =>
      glass ? _color(0xff39475c, 0xffe6e8ec) : _color(0x17ffffff, 0xffcebca0);

  Color get pageScrollThumb =>
      glass ? _color(0xff696f79, 0xff9da4ae) : _color(0xff606061, 0xffa28a77);
  Color get insetScrollThumb =>
      glass ? _color(0xff595f69, 0xffb1b6bf) : _color(0xff484748, 0xffdcc4ab);

  List<BoxShadow> get cardShadows => glass
      ? [
          BoxShadow(
            color: _color(0x59000413, 0x19152336),
            offset: const Offset(0, 3),
            blurRadius: 14,
          ),
        ]
      : dark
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
