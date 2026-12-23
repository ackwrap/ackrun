import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'flag_text.dart';
import 'tokens.dart';

/// Column specification for [AckwrapMobileTable].
class AckwrapMobileColumn {
  const AckwrapMobileColumn(
    this.label, {
    this.width,
    this.flex = 1,
    this.heading,
    this.align = TextAlign.start,
    this.cellAlignment = AlignmentDirectional.centerStart,
    this.scaleWidth = true,
    double? horizontalPadding,
  }) : horizontalPadding = horizontalPadding ?? (width == null ? 6 : 2),
       assert(width == null || width > 0),
       assert(flex > 0);

  final String label;
  final double? width;
  final int flex;
  final Widget? heading;
  final TextAlign align;
  final AlignmentGeometry cellAlignment;
  final bool scaleWidth;
  final double horizontalPadding;
}

/// Expansion state passed to row builders in [AckwrapMobileTable].
class AckwrapMobileRowScope {
  const AckwrapMobileRowScope({
    required this.expanded,
    required this.toggleExpanded,
  });

  final bool expanded;
  final VoidCallback? toggleExpanded;
}

/// High-density, expandable table primitive tailored for mobile phone viewports.
class AckwrapMobileTable extends StatefulWidget {
  const AckwrapMobileTable({
    super.key,
    required this.columns,
    required this.rowCount,
    required this.cells,
    this.rowKey,
    this.rowIdentity,
    this.selected,
    this.expandedBuilder,
    this.expandOnRowTap = true,
    this.onRowTap,
    this.wrapRow,
    this.empty,
    this.shrinkWrap = true,
    this.minimumRowHeight = 42,
    this.listKey,
  });

  final List<AckwrapMobileColumn> columns;
  final int rowCount;
  final List<Widget> Function(
    BuildContext context,
    int index,
    AckwrapMobileRowScope scope,
  )
  cells;
  final Key Function(int index)? rowKey;
  final Object Function(int index)? rowIdentity;
  final bool Function(int index)? selected;
  final Widget? Function(BuildContext context, int index)? expandedBuilder;
  final bool expandOnRowTap;
  final void Function(int index)? onRowTap;
  final Widget Function(BuildContext context, int index, Widget row)? wrapRow;
  final Widget? empty;
  final bool shrinkWrap;
  final double minimumRowHeight;
  final Key? listKey;

  @override
  State<AckwrapMobileTable> createState() => _AckwrapMobileTableState();
}

class _AckwrapMobileTableState extends State<AckwrapMobileTable> {
  Object? _expandedIdentity;

  Object _identityOf(int index) =>
      widget.rowIdentity?.call(index) ?? widget.rowKey?.call(index) ?? index;

  @override
  void didUpdateWidget(AckwrapMobileTable oldWidget) {
    super.didUpdateWidget(oldWidget);
    final current = _expandedIdentity;
    if (current == null) return;
    var found = false;
    for (var i = 0; i < widget.rowCount; i++) {
      if (_identityOf(i) == current) {
        found = true;
        break;
      }
    }
    if (!found) _expandedIdentity = null;
  }

  void _toggle(Object identity) {
    setState(() {
      _expandedIdentity = _expandedIdentity == identity ? null : identity;
    });
  }

  List<double?> _resolveWidths(TextScaler scale, double maxWidth) {
    final hasFlex = widget.columns.any((c) => c.width == null);
    final raw = <double?>[
      for (final col in widget.columns)
        col.width == null
            ? null
            : (col.scaleWidth
                  ? math.max(col.width!, scale.scale(col.width! * 0.92))
                  : col.width!),
    ];
    if (!maxWidth.isFinite || maxWidth <= 0) return raw;
    var fixedSum = 0.0;
    for (final w in raw) {
      if (w != null) fixedSum += w;
    }
    final maxFixed = hasFlex ? math.max(0.0, maxWidth - 88.0) : maxWidth;
    if (fixedSum <= maxFixed || fixedSum <= 0) return raw;
    final factor = maxFixed / fixedSum;
    return [for (final w in raw) w == null ? null : w * factor];
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context);
    final scale = MediaQuery.textScalerOf(context);
    final headerHeight = math.max(33.0, scale.scale(29));
    final headStyle = theme.textTheme.labelSmall?.copyWith(
      color: t.secondary,
      fontSize: 11,
      fontWeight: FontWeight.w600,
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final widths = _resolveWidths(scale, constraints.maxWidth - 2);

        Widget buildRowLine(
          List<Widget> children, {
          required bool heading,
          double? minHeight,
        }) {
          assert(children.length == widget.columns.length);
          return ConstrainedBox(
            constraints: BoxConstraints(minHeight: minHeight ?? headerHeight),
            child: Row(
              children: [
                for (var i = 0; i < widget.columns.length; i++)
                  if (widths[i] case final fixedWidth?)
                    SizedBox(
                      width: fixedWidth,
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: widget.columns[i].horizontalPadding,
                          vertical: heading ? 2 : 4,
                        ),
                        child: Align(
                          alignment: widget.columns[i].cellAlignment,
                          child: children[i],
                        ),
                      ),
                    )
                  else
                    Expanded(
                      flex: widget.columns[i].flex,
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: widget.columns[i].horizontalPadding,
                          vertical: heading ? 2 : 5,
                        ),
                        child: Align(
                          alignment: widget.columns[i].cellAlignment,
                          child: children[i],
                        ),
                      ),
                    ),
              ],
            ),
          );
        }

        Widget buildDataRow(BuildContext context, int index) {
          final identity = _identityOf(index);
          final canExpand = widget.expandedBuilder != null;
          final isExpanded = canExpand && _expandedIdentity == identity;
          final scope = AckwrapMobileRowScope(
            expanded: isExpanded,
            toggleExpanded: canExpand ? () => _toggle(identity) : null,
          );
          final rowCells = widget.cells(context, index, scope);
          final expandedContent = isExpanded
              ? widget.expandedBuilder!(context, index)
              : null;
          final isSelected = widget.selected?.call(index) ?? false;
          final rowTap = widget.onRowTap != null
              ? () => widget.onRowTap!(index)
              : (canExpand && widget.expandOnRowTap
                    ? scope.toggleExpanded
                    : null);

          Widget line = ColoredBox(
            color: isSelected
                ? t.amberSoft.withValues(alpha: t.dark ? .14 : .28)
                : Colors.transparent,
            child: buildRowLine(
              rowCells,
              heading: false,
              minHeight: widget.minimumRowHeight,
            ),
          );
          if (rowTap != null) {
            line = GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: rowTap,
              child: line,
            );
          }

          final key = widget.rowKey?.call(index);
          Widget combined = Column(
            key: key,
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              line,
              if (expandedContent != null) ...[
                Divider(height: 1, color: t.line),
                ColoredBox(
                  color: t.panelInset(context),
                  child: expandedContent,
                ),
              ],
            ],
          );
          if (widget.wrapRow case final wrap?) {
            combined = KeyedSubtree(
              key: key == null ? null : ValueKey(key),
              child: wrap(context, index, combined),
            );
          }
          return combined;
        }

        final header = ColoredBox(
          color: t.panelInset(context, strong: true),
          child: DefaultTextStyle.merge(
            style: headStyle,
            child: buildRowLine(
              [
                for (final col in widget.columns)
                  Semantics(
                    header: true,
                    child:
                        col.heading ??
                        Text(
                          col.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: col.align,
                          style: headStyle,
                        ),
                  ),
              ],
              heading: true,
              minHeight: headerHeight,
            ),
          ),
        );

        final body = switch ((
          widget.rowCount,
          widget.empty,
          widget.shrinkWrap,
        )) {
          (0, final empty?, _) => empty,
          (_, _, true) => Column(
            key: widget.listKey,
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < widget.rowCount; i++) ...[
                if (i > 0) Divider(height: 1, color: t.line),
                buildDataRow(context, i),
              ],
            ],
          ),
          _ => Expanded(
            key: const ValueKey('mobile-table-body'),
            child: ListView.separated(
              key: widget.listKey,
              primary: false,
              padding: EdgeInsets.zero,
              itemCount: widget.rowCount,
              itemBuilder: buildDataRow,
              separatorBuilder: (_, _) => Divider(height: 1, color: t.line),
            ),
          ),
        };

        return DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(t.radiusMedium),
            border: Border.all(color: t.line),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(t.radiusMedium),
            child: Column(
              mainAxisSize: widget.shrinkWrap
                  ? MainAxisSize.min
                  : MainAxisSize.max,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                header,
                Divider(height: 1, color: t.line),
                body,
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Primary two-line title + subtitle cell for [AckwrapMobileTable].
class AckwrapMobileTitleCell extends StatelessWidget {
  const AckwrapMobileTitleCell({
    super.key,
    required this.title,
    this.subtitle,
    this.subtitleWidget,
    this.badge,
    this.leading,
    this.dimmed = false,
    this.monospaceTitle = false,
    this.monospaceSubtitle = false,
  });

  final String title;
  final String? subtitle;
  final Widget? subtitleWidget;
  final Widget? badge;
  final Widget? leading;
  final bool dimmed;
  final bool monospaceTitle;
  final bool monospaceSubtitle;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context);
    final titleStyle = theme.textTheme.bodyMedium?.copyWith(
      fontSize: 12.5,
      fontWeight: FontWeight.w600,
      color: dimmed ? t.tertiary : t.text,
      fontFamily: monospaceTitle ? 'Consolas' : null,
      height: 1.25,
    );
    final subStyle = theme.textTheme.bodySmall?.copyWith(
      fontSize: 11,
      color: t.secondary,
      fontFamily: monospaceSubtitle ? 'Consolas' : null,
      height: 1.2,
    );

    final titleWidget = AckwrapFlagText(
      title,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: titleStyle,
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 1.5,
      children: [
        if (leading != null || badge != null)
          LayoutBuilder(
            builder: (context, constraints) {
              final maxW = constraints.maxWidth;
              if (!maxW.isFinite) {
                return Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 5,
                  children: [
                    ?leading,
                    Flexible(child: titleWidget),
                    ?badge,
                  ],
                );
              }
              final count =
                  1 + (leading != null ? 1 : 0) + (badge != null ? 1 : 0);
              final gap = maxW > 24 ? 5.0 : 0.0;
              final avail = math.max(0.0, maxW - gap * (count - 1));
              final leadingMax = avail * (badge != null ? 0.28 : 0.35);
              final badgeMax = avail * (leading != null ? 0.38 : 0.45);
              return Row(
                mainAxisSize: MainAxisSize.min,
                spacing: gap,
                children: [
                  if (leading != null)
                    ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: leadingMax),
                      child: leading,
                    ),
                  Flexible(child: titleWidget),
                  if (badge != null)
                    ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: badgeMax),
                      child: badge,
                    ),
                ],
              );
            },
          )
        else
          titleWidget,
        if (subtitleWidget != null)
          DefaultTextStyle.merge(style: subStyle, child: subtitleWidget!)
        else if (subtitle != null && subtitle!.isNotEmpty)
          AckwrapFlagText(
            subtitle!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: subStyle,
          ),
      ],
    );
  }
}

/// Compact pill badge for mobile table cells.
class AckwrapMobilePill extends StatelessWidget {
  const AckwrapMobilePill(
    this.label, {
    super.key,
    this.highlight = false,
    this.color,
    this.fill,
  });

  final String label;
  final bool highlight;
  final Color? color;
  final Color? fill;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: fill ?? (highlight ? t.buttonPrimary : t.buttonFill),
        shape: const StadiumBorder(),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 10,
            height: 1.25,
            fontWeight: FontWeight.w600,
            color: color ?? (highlight ? t.buttonText : t.secondary),
          ),
        ),
      ),
    );
  }
}

/// Compact interactive or static status chip tailored for narrow mobile columns.
class AckwrapMobileStatusChip extends StatelessWidget {
  const AckwrapMobileStatusChip({
    super.key,
    required this.label,
    required this.active,
    this.onPressed,
    this.tooltip,
  });

  final String label;
  final bool active;
  final VoidCallback? onPressed;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final interactive = onPressed != null;
    final fg = active ? t.success : (interactive ? t.secondary : t.tertiary);
    final bg = active
        ? t.success.withValues(alpha: t.dark ? .16 : .13)
        : t.buttonFill.withValues(alpha: interactive ? 1 : .55);
    final border = active ? t.success.withValues(alpha: .35) : t.line;

    Widget chip = Semantics(
      button: interactive,
      enabled: interactive,
      label: tooltip ?? label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onPressed,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: DecoratedBox(
            decoration: ShapeDecoration(
              color: bg,
              shape: StadiumBorder(side: BorderSide(color: border)),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 10.5,
                  height: 1.15,
                  fontWeight: FontWeight.w600,
                  color: fg,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    if (tooltip != null && tooltip!.isNotEmpty) {
      chip = Tooltip(message: tooltip!, child: chip);
    }
    return chip;
  }
}

/// Compact icon action button for mobile table action columns.
class AckwrapMobileIconBtn extends StatelessWidget {
  const AckwrapMobileIconBtn({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.destructive = false,
    this.highlighted = false,
    this.iconSize = 15.5,
    this.width = 26,
    this.height = 34,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final bool destructive;
  final bool highlighted;
  final double iconSize;
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final enabled = onPressed != null;
    final color = !enabled
        ? t.disabled
        : destructive
        ? t.error
        : highlighted
        ? t.accent
        : t.secondary;
    return Tooltip(
      message: label,
      child: Semantics(
        button: true,
        enabled: enabled,
        label: label,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onPressed,
          child: SizedBox(
            width: width,
            height: height,
            child: Icon(icon, size: iconSize, color: color),
          ),
        ),
      ),
    );
  }
}

/// Expand/collapse chevron button for [AckwrapMobileTable].
class AckwrapMobileChevron extends StatelessWidget {
  const AckwrapMobileChevron({
    super.key,
    required this.expanded,
    required this.onTap,
    required this.label,
    this.width = 26,
    this.height = 34,
  });

  final bool expanded;
  final VoidCallback? onTap;
  final String label;
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    return Semantics(
      button: true,
      expanded: expanded,
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox(
          width: width,
          height: height,
          child: Icon(
            expanded
                ? Icons.keyboard_arrow_up_rounded
                : Icons.keyboard_arrow_down_rounded,
            size: 18,
            color: expanded ? t.text : t.secondary,
          ),
        ),
      ),
    );
  }
}

/// Item in an [AckwrapMobileDetailDrawer].
class AckwrapMobileDetailItem {
  const AckwrapMobileDetailItem(
    this.label,
    this.value, {
    this.fullWidth = false,
  });

  final String label;
  final Widget value;
  final bool fullWidth;
}

/// Standardized inline expanded metadata + action drawer for [AckwrapMobileTable].
class AckwrapMobileDetailDrawer extends StatelessWidget {
  const AckwrapMobileDetailDrawer({
    super.key,
    this.items = const [],
    this.actions = const [],
  });

  final List<AckwrapMobileDetailItem> items;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context);
    final valueStyle = theme.textTheme.bodySmall?.copyWith(
      fontSize: 11.5,
      color: t.text,
      height: 1.3,
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
      child: DefaultTextStyle.merge(
        style: valueStyle,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 8,
          children: [
            if (items.isNotEmpty)
              LayoutBuilder(
                builder: (context, constraints) {
                  final twoCol = constraints.maxWidth >= 220;
                  final halfWidth = twoCol
                      ? (constraints.maxWidth - 10) / 2 - .01
                      : constraints.maxWidth;
                  return Wrap(
                    spacing: 10,
                    runSpacing: 6,
                    children: [
                      for (final item in items)
                        SizedBox(
                          width: item.fullWidth || !twoCol
                              ? constraints.maxWidth
                              : halfWidth,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            spacing: 1.5,
                            children: [
                              Text(
                                item.label,
                                style: TextStyle(
                                  fontSize: 10,
                                  color: t.tertiary,
                                  height: 1.2,
                                ),
                              ),
                              item.value,
                            ],
                          ),
                        ),
                    ],
                  );
                },
              ),
            if (actions.isNotEmpty)
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: actions,
              ),
          ],
        ),
      ),
    );
  }
}
