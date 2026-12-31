import 'package:material_ui/material_ui.dart';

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
    this.paintSelection = true,
    this.height = 44,
    this.fontSize,
    this.iconSize = 18,
    this.disclosureExpanded,
    this.badge,
  });

  final String label;
  final String? badge;
  final IconData icon;
  final bool selected, showLabel;

  /// Set to false when the sidebar paints one shared moving highlight.
  final bool paintSelection;
  final double height, iconSize;
  final double? fontSize;
  final VoidCallback onPressed;
  final bool? disclosureExpanded;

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
    return Semantics(
      label: showLabel ? null : widget.label,
      selected: selected,
      expanded: widget.disclosureExpanded,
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
            child: DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                borderRadius: corners,
                border: _focusVisible
                    ? Border.all(color: t.accent, width: 1.5)
                    : null,
              ),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: corners,
                  color: !selected && _hovered ? t.sidebarHover : null,
                ),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    minHeight: t.controlHeight(widget.height),
                  ),
                  child: Stack(
                    alignment: AlignmentDirectional.centerStart,
                    children: [
                      if (selected && widget.paintSelection)
                        const Positioned.fill(
                          child: AckwrapNavigationHighlight(),
                        ),
                      Padding(
                        padding: EdgeInsetsDirectional.only(
                          start: showLabel ? 16 : 0,
                          end: !showLabel
                              ? 0
                              : widget.badge == null
                              ? 16
                              : 6,
                          top: 8,
                          bottom: 8,
                        ),
                        child: Row(
                          mainAxisAlignment: showLabel
                              ? MainAxisAlignment.start
                              : MainAxisAlignment.center,
                          children: [
                            Icon(
                              widget.icon,
                              color: selected && t.dark && !t.glass
                                  ? const Color(0xffffd1a4)
                                  : foreground,
                              size: widget.iconSize,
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
                                    fontSize: widget.fontSize,
                                    fontWeight: selected && !t.dark
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                  ),
                                ),
                              ),
                              if (widget.badge case final badge?) ...[
                                const SizedBox(width: 4),
                                _NavigationBadge(badge),
                              ],
                              if (widget.disclosureExpanded
                                  case final open?) ...[
                                const SizedBox(width: 4),
                                Icon(
                                  open
                                      ? Icons.expand_less_rounded
                                      : Icons.expand_more_rounded,
                                  size: 15,
                                  color: foreground,
                                ),
                              ],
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
    );
  }
}

class _NavigationBadge extends StatelessWidget {
  const _NavigationBadge(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    return Transform.translate(
      offset: const Offset(0, -5),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1.5),
        decoration: BoxDecoration(
          color: t.amber.withValues(alpha: .16),
          border: Border.all(color: t.accentBorder),
          borderRadius: BorderRadius.circular(5),
        ),
        child: Text(
          label,
          maxLines: 1,
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
            color: t.warning,
            fontSize: 10,
            height: 1.1,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}

/// The selected fill, border and marker move together behind navigation rows.
class AckwrapNavigationHighlight extends StatelessWidget {
  const AckwrapNavigationHighlight({super.key});

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final corners = BorderRadius.circular(t.radiusNav);
    return IgnorePointer(
      child: ClipRRect(
        borderRadius: corners,
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: corners,
            border: Border.all(color: t.sidebarActiveBorder),
            color: t.dark && !t.glass ? null : t.sidebarActive,
            gradient: t.dark && !t.glass
                ? const LinearGradient(
                    begin: AlignmentDirectional.centerStart,
                    end: AlignmentDirectional.centerEnd,
                    colors: [Color(0xff30251e), Color(0xff343e49)],
                  )
                : null,
          ),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: Padding(
              padding: const EdgeInsetsDirectional.only(start: 6),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: t.dark && !t.glass
                      ? const Color(0xffffd29d)
                      : t.accent,
                  borderRadius: BorderRadius.circular(999),
                  boxShadow: [
                    if (t.dark)
                      BoxShadow(
                        color: t.accent.withValues(alpha: .72),
                        blurRadius: 9,
                      ),
                  ],
                ),
                child: SizedBox(width: t.glass ? 0 : 3, height: 21),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
