import 'package:flutter/material.dart';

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
    this.minimumWidth = 0,
    this.minimumHeight,
    this.focusNode,
    this.textStyle,
    this.selectionSurface,
  });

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
    final lightTab = tab && !t.dark;
    final (fill, ink) = selected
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
        style: ackwrapButtonStyle(context, size: AckwrapButtonSize.small)
            .copyWith(
              textStyle: textStyle == null
                  ? null
                  : WidgetStatePropertyAll(textStyle),
              minimumSize: WidgetStatePropertyAll(
                Size(
                  minimumWidth,
                  t.controlHeight(
                    minimumHeight ??
                        (tab && icon != null
                            ? 38
                            : icon == null
                            ? 28
                            : 36),
                  ),
                ),
              ),
              padding: WidgetStatePropertyAll(
                EdgeInsets.symmetric(
                  horizontal: icon == null ? 10 : 16,
                  vertical: 4,
                ),
              ),
              shape: const WidgetStatePropertyAll(StadiumBorder()),
              foregroundColor: WidgetStateProperty.resolveWith(
                (states) => states.contains(WidgetState.disabled)
                    ? t.disabled
                    : states.contains(WidgetState.hovered) && !selected
                    ? t.accent
                    : ink,
              ),
              backgroundColor: WidgetStateProperty.resolveWith(
                (states) => states.contains(WidgetState.hovered) && !selected
                    ? Color.alphaBlend(t.accentWash, t.buttonFill)
                    : fill,
              ),
              side: WidgetStateProperty.resolveWith(
                (states) => BorderSide(
                  color: states.contains(WidgetState.focused)
                      ? t.accent
                      : selected || (tab && icon != null)
                      ? Colors.transparent
                      : t.border,
                ),
              ),
            ),
        child: icon == null
            ? Text(label)
            : Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 8,
                children: [
                  Icon(icon, size: 16),
                  Flexible(child: Text(label)),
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
  });

  final Map<String, String> options;
  final String? value;
  final ValueChanged<String>? onChanged;
  final Key Function(String)? optionKey;
  final String Function(String)? tooltip;
  final bool dimLocked;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final group = DecoratedBox(
      decoration: BoxDecoration(
        color: t.inset,
        borderRadius: BorderRadius.circular(t.radiusModeTrack),
      ),
      child: Padding(
        padding: const EdgeInsets.all(6),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final buttons = [
              for (final option in options.entries)
                _option(context, t, option.key, option.value),
            ];
            if (constraints.maxWidth <
                MediaQuery.textScalerOf(context).scale(176)) {
              return Column(
                spacing: 4,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: buttons,
              );
            }
            return IntrinsicHeight(
              child: Row(
                spacing: 4,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final button in buttons) Expanded(child: button),
                ],
              ),
            );
          },
        ),
      ),
    );
    return group;
  }

  Widget _option(
    BuildContext context,
    AckwrapTokens t,
    String mode,
    String label,
  ) {
    final selected = value == mode;
    final fill = t.dark
        ? Color.alphaBlend(t.accent.withValues(alpha: .20), t.inset)
        : t.buttonPrimary;
    final foreground = t.dark ? t.text : t.buttonText;
    final button = Opacity(
      opacity: dimLocked && t.dark && onChanged == null ? .5 : 1,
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
                textStyle: const WidgetStatePropertyAll(
                  TextStyle(
                    fontSize: 12,
                    height: 4 / 3,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                padding: const WidgetStatePropertyAll(
                  EdgeInsets.symmetric(horizontal: 2),
                ),
                shape: WidgetStatePropertyAll(
                  RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(t.radiusMode),
                  ),
                ),
                foregroundColor: WidgetStateProperty.resolveWith(
                  (states) => selected
                      ? foreground
                      : onChanged == null
                      ? t.tertiary
                      : t.secondary,
                ),
                backgroundColor: WidgetStateProperty.resolveWith(
                  (states) => selected
                      ? fill
                      : states.contains(WidgetState.hovered)
                      ? t.buttonHover
                      : Colors.transparent,
                ),
                side: WidgetStateProperty.resolveWith((states) {
                  if ((t.dark && selected) ||
                      states.contains(WidgetState.focused)) {
                    return BorderSide(color: t.accent, width: 1.5);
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
