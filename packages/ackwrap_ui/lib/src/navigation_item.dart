import 'package:flutter/material.dart';

import 'tokens.dart';

/// A navigational row for a sidebar, rail or drawer, without owning a route.
class AckwrapNavigationItem extends StatefulWidget {
  const AckwrapNavigationItem({
    super.key,
    required this.label,
    required this.icon,
    required this.selected,
    required this.onPressed,
    this.showLabel = true,
  });

  final String label;
  final IconData icon;
  final bool selected, showLabel;
  final VoidCallback onPressed;

  @override
  State<AckwrapNavigationItem> createState() => _AckwrapNavigationItemState();
}

class _AckwrapNavigationItemState extends State<AckwrapNavigationItem> {
  bool _hovered = false;
  bool _focusVisible = false;

  Object? _activate(Intent _) {
    widget.onPressed();
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final t = AckwrapTokens.of(context);
    final corners = BorderRadius.circular(t.radiusNav);
    final selected = widget.selected;
    final showLabel = widget.showLabel;
    final foreground = selected ? t.sidebarActiveText : t.sidebarText;
    final marker = t.dark ? const Color(0xffffd29d) : const Color(0xff3479bd);
    return Semantics(
      label: showLabel ? null : widget.label,
      selected: selected,
      button: true,
      child: Tooltip(
        message: widget.label,
        excludeFromSemantics: true,
        child: FocusableActionDetector(
          mouseCursor: SystemMouseCursors.click,
          onShowFocusHighlight: (value) =>
              setState(() => _focusVisible = value),
          onShowHoverHighlight: (value) => setState(() => _hovered = value),
          actions: {
            ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: _activate),
            ButtonActivateIntent: CallbackAction<ButtonActivateIntent>(
              onInvoke: _activate,
            ),
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onPressed,
            // Keep the selected fill independent of hover and focus effects.
            child: ClipRRect(
              borderRadius: corners,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: !selected && _hovered ? t.sidebarHover : null,
                  gradient: selected
                      ? LinearGradient(
                          begin: AlignmentDirectional.centerStart,
                          end: AlignmentDirectional.centerEnd,
                          colors: t.dark
                              ? const [Color(0xff30251e), Color(0xff343e49)]
                              : const [Color(0xffe4eaf2), Color(0xffd6e1ed)],
                        )
                      : null,
                ),
                child: DecoratedBox(
                  position: DecorationPosition.foreground,
                  decoration: BoxDecoration(
                    borderRadius: corners,
                    border: _focusVisible
                        ? Border.all(color: t.accent, width: 1.5)
                        : selected
                        ? Border.all(
                            color: t.dark
                                ? const Color(0xff56616c)
                                : const Color(0xffbcc9d8),
                          )
                        : null,
                  ),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: t.controlHeight(44)),
                    child: Stack(
                      alignment: AlignmentDirectional.centerStart,
                      children: [
                        if (selected)
                          PositionedDirectional(
                            start: 6,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: marker,
                                borderRadius: BorderRadius.circular(999),
                                boxShadow: [
                                  BoxShadow(
                                    color: t.accent.withValues(alpha: .72),
                                    blurRadius: 9,
                                  ),
                                ],
                              ),
                              child: const SizedBox(width: 3, height: 21),
                            ),
                          ),
                        Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: showLabel ? 16 : 0,
                            vertical: 8,
                          ),
                          child: Row(
                            mainAxisAlignment: showLabel
                                ? MainAxisAlignment.start
                                : MainAxisAlignment.center,
                            children: [
                              Icon(
                                widget.icon,
                                color: selected
                                    ? (t.dark
                                          ? const Color(0xffffd1a4)
                                          : const Color(0xff2965a3))
                                    : foreground,
                                size: 18,
                              ),
                              if (showLabel) ...[
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Text(
                                    widget.label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      color: foreground,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
