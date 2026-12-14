part of 'acktier_page.dart';

Widget _meshGlassCard(BuildContext context, Widget child) =>
    AckwrapCard(child: child);

class _MeshGlassPalette extends tier.CockpitPalette {
  _MeshGlassPalette(BuildContext context, this.tokens)
    : buttonFill = tokens.panelInset(context, strong: true),
      super(
        canvas: tokens.base,
        card: tokens.card,
        cardSubtle: tokens.panelInset(context),
        border: tokens.line,
        borderStrong: tokens.border,
        ink: tokens.text,
        muted: tokens.secondary,
        teal: tokens.accent,
        indigo: tokens.accent,
        ok: tokens.success,
        okSoft: tokens.successWash,
        warn: tokens.warning,
        warnSoft: tokens.warning.withValues(alpha: .14),
        danger: tokens.error,
        dangerSoft: tokens.errorWash,
        shadow: tokens.cardShadows.first.color,
      );

  final AckwrapTokens tokens;
  @override
  final Color buttonFill;
  @override
  Color get sidebar => tokens.sidebar;
  @override
  Color get sidebarHover => tokens.sidebarHover;
  @override
  Color get sidebarActive => tokens.sidebarActive;
  @override
  Color get sidebarActiveBorder => tokens.sidebarActiveBorder;
  @override
  Color get sidebarText => tokens.sidebarText;
  @override
  Color get elevated => tokens.elevated;
  @override
  Color get line => tokens.line;
  @override
  Color get secondaryText => tokens.secondary;
  @override
  Color get disabledText => tokens.disabled;
  @override
  Color get buttonHover => tokens.buttonHover;
  @override
  Color get buttonPrimary => tokens.buttonPrimary;
  @override
  Color get buttonPrimaryHover => tokens.buttonPrimaryHover;
  @override
  Color get buttonPrimaryPressed => tokens.buttonPrimaryPressed;
  @override
  Color get buttonText => tokens.buttonText;
  @override
  Color get accentBorder => tokens.accentBorder;
  @override
  Color get accentWash => tokens.accentWash;
  @override
  Color get selection => tokens.accent;
  @override
  Color get switchTrack => tokens.border;
  @override
  Color get logEmpty => tokens.secondary;
  @override
  Color get logTimestamp => tokens.secondary;
  @override
  Color get logTag => tokens.accent;
  @override
  Color get logInfo => tokens.success;
  @override
  Color get logWarning => tokens.warning;
  @override
  Color get logError => tokens.error;
  @override
  Color get logMessage => tokens.text;
  @override
  double get radiusCard => tokens.radiusCard;
  @override
  double get radiusField => tokens.radiusMedium;
  @override
  double get radiusButton => tokens.radiusButton;
  @override
  Color get logBackground => cardSubtle;
}
