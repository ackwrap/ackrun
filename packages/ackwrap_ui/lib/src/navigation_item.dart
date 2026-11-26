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
    final background = selected
        ? t.sidebarActive
        : _hovered
        ? t.sidebarHover
        : Colors.transparent;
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
              child: ColoredBox(
                color: background,
                child: DecoratedBox(
                  position: DecorationPosition.foreground,
                  decoration: BoxDecoration(
                    borderRadius: corners,
                    border: _focusVisible
                        ? Border.all(color: t.accent, width: 1.5)
                        : null,
                  ),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: t.controlHeight(44)),
                    child: Stack(
                      alignment: Alignment.centerLeft,
                      children: [
                        if (selected)
                          DecoratedBox(
                            decoration: BoxDecoration(
                              color: t.accent,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: SizedBox(width: 3, height: t.dark ? 16 : 20),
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
                              Icon(widget.icon, color: foreground, size: 18),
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
