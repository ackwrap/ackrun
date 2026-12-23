import 'package:material_ui/material_ui.dart';

import 'theme.dart';
import 'tokens.dart';

/// WebUI's independent filter pill or tab, without Material's selected check.
class AckwrapChoice extends StatelessWidget {
  const AckwrapChoice({
    super.key,
    required this.label,
    required this.selected,
    required this.onPressed,
    this.tab = false,
    this.icon,
    double? minimumWidth,
    this.minimumHeight,
    this.focusNode,
    this.textStyle,
    this.selectionSurface,
  }) : minimumWidth = minimumWidth ?? (tab && icon != null ? 96 : 0);

  final String label;
  final bool selected, tab;
  final IconData? icon;
  final double minimumWidth;
  final double? minimumHeight;
  final FocusNode? focusNode;
  final TextStyle? textStyle;
  final Color? selectionSurface;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final iconTab = tab && icon != null;
    final effectiveMinWidth =
        t.mobile && tab && icon != null && minimumWidth == 96
        ? 0.0
        : minimumWidth;
    final onTrack =
        tab &&
        context.dependOnInheritedWidgetOfExactType<_LiquidTabRow>() != null;
    final lightTab = tab && !t.dark;
    final (fill, ink) = onTrack
        ? (Colors.transparent, selected ? t.accent : t.secondary)
        : selected
        ? lightTab
              ? (
                  Color.alphaBlend(t.accentWash, selectionSurface ?? t.card),
                  t.accentHover,
                )
              : (t.buttonPrimary, t.buttonText)
        : (
            tab && icon != null ? Colors.transparent : t.buttonFill,
            t.secondary,
          );
    return Semantics(
      selected: selected,
      child: TextButton(
        focusNode: focusNode,
        onPressed: onPressed,
        style:
            ackwrapButtonStyle(
              context,
              size: iconTab ? AckwrapButtonSize.table : AckwrapButtonSize.small,
            ).copyWith(
              textStyle: textStyle == null
                  ? null
                  : WidgetStatePropertyAll(textStyle),
              minimumSize: WidgetStatePropertyAll(
                Size(
                  effectiveMinWidth,
                  t.controlHeight(
                    minimumHeight ??
                        (iconTab
                            ? 32
                            : icon == null
                            ? 28
                            : 36),
                  ),
                ),
              ),
              padding: WidgetStatePropertyAll(
                EdgeInsets.symmetric(
                  horizontal: t.mobile
                      ? (icon == null ? 9 : (iconTab ? 10 : 12))
                      : (icon == null ? 10 : (iconTab ? 12 : 16)),
                  vertical: t.mobile ? 2 : 4,
                ),
              ),
              shape: const WidgetStatePropertyAll(StadiumBorder()),
              foregroundColor: WidgetStateProperty.resolveWith(
                (states) => states.contains(WidgetState.disabled) && !selected
                    ? t.disabled
                    : states.contains(WidgetState.hovered) && !selected
                    ? t.accent
                    : ink,
              ),
              backgroundColor: WidgetStateProperty.resolveWith(
                (states) =>
                    !onTrack &&
                        states.contains(WidgetState.hovered) &&
                        !selected
                    ? Color.alphaBlend(t.accentWash, t.buttonFill)
                    : fill,
              ),
              side: WidgetStateProperty.resolveWith(
                (states) => BorderSide(
                  color: states.contains(WidgetState.focused)
                      ? t.accent
                      : onTrack || selected || (tab && icon != null)
                      ? Colors.transparent
                      : t.border,
                ),
              ),
            ),
        child: icon == null
            ? Text(label)
            : Row(
                mainAxisSize: MainAxisSize.min,
                spacing: iconTab ? 6 : 8,
                children: [
                  Icon(icon, size: iconTab ? 14 : 16),
                  Flexible(child: Text(label)),
                ],
              ),
      ),
    );
  }
}

/// Preserve the existing wrapping layout outside the glass theme.
class AckwrapTabStrip extends StatelessWidget {
  const AckwrapTabStrip({
    super.key,
    required this.children,
    required this.selected,
    this.indicatorKey,
    this.wrap = true,
  });

  final List<Widget> children;
  final int selected;
  final Key? indicatorKey;
  final bool wrap;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    if (!t.glass || selected < 0) {
      return wrap
          ? Wrap(spacing: 6, runSpacing: 6, children: children)
          : Row(mainAxisSize: MainAxisSize.min, spacing: 6, children: children);
    }
    return Align(
      alignment: AlignmentDirectional.centerStart,
      widthFactor: 1,
      child: _LiquidTrack(
        selected: selected,
        indicatorKey: indicatorKey,
        count: children.length,
        child: _LiquidTabRow(
          child: IntrinsicWidth(
            child: Row(
              children: [for (final child in children) Expanded(child: child)],
            ),
          ),
        ),
      ),
    );
  }
}

class _LiquidTrack extends StatelessWidget {
  const _LiquidTrack({
    required this.selected,
    required this.count,
    required this.child,
    this.indicatorKey,
  });

  final int selected, count;
  final Widget child;
  final Key? indicatorKey;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: t.text.withValues(alpha: t.dark ? .12 : .075),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: Stack(
          children: [
            if (selected >= 0)
              Positioned.fill(
                child: AckwrapLiquidIndicator(
                  key: indicatorKey,
                  selected: selected,
                  count: count,
                ),
              ),
            child,
          ],
        ),
      ),
    );
  }
}

class _LiquidTabRow extends InheritedWidget {
  const _LiquidTabRow({required super.child});

  @override
  bool updateShouldNotify(_LiquidTabRow oldWidget) => false;
}

/// Equal-width choices above a single movable thumb.
class AckwrapSegmentedTrack extends StatelessWidget {
  const AckwrapSegmentedTrack({
    super.key,
    required this.selected,
    required this.children,
    this.emphasizeSelection = false,
    this.outlinedPill = false,
    this.slideDuration = const Duration(milliseconds: 200),
    this.slideCurve = const Cubic(.2, .8, .2, 1),
  }) : assert(children.length >= 2);

  final int selected;
  final List<Widget> children;
  final bool emphasizeSelection;
  final bool outlinedPill;
  final Duration slideDuration;
  final Curve slideCurve;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : slideDuration;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: t.inset,
        borderRadius: BorderRadius.circular(
          outlinedPill || t.glass ? 99 : t.radiusModeTrack,
        ),
        border: outlinedPill ? Border.all(color: t.cardBorder) : null,
      ),
      child: Padding(
        padding: EdgeInsets.all(t.mobile ? 2.5 : 3),
        child: Stack(
          children: [
            if (selected >= 0 && t.glass)
              Positioned.fill(
                child: AckwrapLiquidIndicator(
                  selected: selected,
                  count: children.length,
                ),
              )
            else if (selected >= 0)
              Positioned.fill(
                child: IgnorePointer(
                  child: ClipRect(
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: FractionallySizedBox(
                        widthFactor: 1 / children.length,
                        heightFactor: 1,
                        child: AnimatedSlide(
                          key: ValueKey(duration != Duration.zero),
                          duration: duration,
                          curve: slideCurve,
                          offset: Offset(
                            Directionality.of(context) == TextDirection.rtl
                                ? -selected.toDouble()
                                : selected.toDouble(),
                            0,
                          ),
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: emphasizeSelection && !outlinedPill
                                  ? t.amberSoft
                                  : t.card,
                              border: emphasizeSelection
                                  ? Border.all(color: t.accent)
                                  : null,
                              borderRadius: BorderRadius.circular(
                                outlinedPill ? 99 : t.radiusMode,
                              ),
                              boxShadow: AckwrapTokens.thumbShadows,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final child in children) Expanded(child: child),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// WebUI's three-way mode control. It keeps the selected state even when the
/// service locks all choices, and never writes when re-selecting the same mode.
class AckwrapModeGroup extends StatelessWidget {
  const AckwrapModeGroup({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
    this.optionKey,
    this.tooltip,
    this.dimLocked = false,
    this.outlinedPill = false,
    this.slideDuration = const Duration(milliseconds: 200),
    this.slideCurve = const Cubic(.2, .8, .2, 1),
  });

  final Map<String, String> options;
  final String? value;
  final ValueChanged<String>? onChanged;
  final Key Function(String)? optionKey;
  final String Function(String)? tooltip;
  final bool dimLocked;
  final bool outlinedPill;
  final Duration slideDuration;
  final Curve slideCurve;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final useTrack = outlinedPill || !t.dark;
    final glassPill =
        t.glass &&
        outlinedPill &&
        Theme.of(context).platform == TargetPlatform.windows;
    final padding = t.mobile ? 2.5 : (useTrack ? 3.0 : 6.0);
    return LayoutBuilder(
      builder: (context, constraints) {
        final stacked =
            constraints.maxWidth - 2 * padding <
            MediaQuery.textScalerOf(context).scale(176);
        final animated = useTrack && !stacked && options.length >= 2;
        final buttons = [
          for (final option in options.entries)
            _option(context, t, option.key, option.value, animated, glassPill),
        ];
        if (animated) {
          final selected = options.keys.toList().indexWhere(
            (mode) => mode == value,
          );
          if (glassPill) {
            return _LiquidTrack(
              selected: selected,
              count: buttons.length,
              child: IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final button in buttons) Expanded(child: button),
                  ],
                ),
              ),
            );
          }
          return AckwrapSegmentedTrack(
            selected: selected,
            emphasizeSelection: true,
            outlinedPill: outlinedPill,
            slideDuration: slideDuration,
            slideCurve: slideCurve,
            children: buttons,
          );
        }
        return DecoratedBox(
          decoration: BoxDecoration(
            color: t.inset,
            borderRadius: BorderRadius.circular(t.radiusModeTrack),
          ),
          child: Padding(
            padding: EdgeInsets.all(padding),
            child: stacked
                ? Column(
                    spacing: 4,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: buttons,
                  )
                : IntrinsicHeight(
                    child: Row(
                      spacing: 4,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final button in buttons) Expanded(child: button),
                      ],
                    ),
                  ),
          ),
        );
      },
    );
  }

  Widget _option(
    BuildContext context,
    AckwrapTokens t,
    String mode,
    String label,
    bool animated,
    bool glassPill,
  ) {
    final selected = value == mode;
    final fill = animated
        ? Colors.transparent
        : outlinedPill
        ? t.card
        : t.dark
        ? Color.alphaBlend(t.accent.withValues(alpha: .20), t.inset)
        : t.amberSoft;
    final button = Opacity(
      opacity: dimLocked && t.dark && !outlinedPill && onChanged == null
          ? .5
          : 1,
      child: Semantics(
        selected: selected,
        inMutuallyExclusiveGroup: true,
        child: TextButton(
          key: optionKey?.call(mode),
          onPressed: onChanged == null || selected
              ? null
              : () => onChanged!(mode),
          style:
              ackwrapButtonStyle(
                context,
                variant: AckwrapButtonVariant.ghost,
              ).copyWith(
                minimumSize: t.mobile
                    ? WidgetStatePropertyAll(Size(0, t.controlHeight(28)))
                    : null,
                textStyle: WidgetStatePropertyAll(
                  (Theme.of(context).textTheme.labelMedium ?? const TextStyle())
                      .copyWith(
                        fontSize: 12,
                        letterSpacing: 0,
                        height: 4 / 3,
                        fontWeight: selected && (outlinedPill || !t.dark)
                            ? FontWeight.w700
                            : FontWeight.w600,
                      ),
                ),
                padding: const WidgetStatePropertyAll(
                  EdgeInsets.symmetric(horizontal: 2),
                ),
                shape: WidgetStatePropertyAll(
                  RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(
                      outlinedPill ? 99 : t.radiusMode,
                    ),
                  ),
                ),
                foregroundColor: WidgetStateProperty.resolveWith(
                  (states) => selected
                      ? (glassPill
                            ? t.accent
                            : t.dark || outlinedPill
                            ? t.text
                            : t.accentHover)
                      : onChanged == null
                      ? (outlinedPill ? t.secondary : t.tertiary)
                      : t.secondary,
                ),
                backgroundColor: WidgetStateProperty.resolveWith(
                  (states) => selected
                      ? fill
                      : !glassPill && states.contains(WidgetState.hovered)
                      ? t.buttonHover
                      : Colors.transparent,
                ),
                side: WidgetStateProperty.resolveWith((states) {
                  if (states.contains(WidgetState.focused) ||
                      (t.dark && !outlinedPill && selected)) {
                    return BorderSide(color: t.accent, width: 1.5);
                  }
                  if (selected && !animated && !glassPill) {
                    return BorderSide(color: t.accent);
                  }
                  return BorderSide.none;
                }),
              ),
          child: Text(label, textAlign: TextAlign.center),
        ),
      ),
    );
    return tooltip == null
        ? button
        : Tooltip(message: tooltip!(mode), child: button);
  }
}
