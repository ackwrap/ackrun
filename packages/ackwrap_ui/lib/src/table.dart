import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';

import 'action.dart';
import 'flag_text.dart';
import 'scrollbar.dart';
import 'theme.dart';
import 'tokens.dart';

typedef AckwrapTableColumn = (String label, int flex);

/// A cell that covers neighboring columns in an unpinned [AckwrapTable].
class AckwrapTableSpan extends StatelessWidget {
  const AckwrapTableSpan({
    super.key,
    required this.columns,
    required this.child,
  }) : assert(columns > 1);

  final int columns;
  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}

/// The WebUI's dense table header and unboxed rows. On a narrow viewport use
/// the caller's mobile row (labels and actions stack rather than being clipped).
class AckwrapTable extends StatelessWidget {
  const AckwrapTable({
    super.key,
    required this.columns,
    required this.rowCount,
    required this.cells,
    required this.compactRow,
    this.minimumWidth = 680,
    this.minimumRowHeight = AckwrapTokens.tableHeaderHeight,
    this.listKey,
    this.rowKey,
    this.empty,
    this.shrinkWrap = false,
    this.cellInset,
    this.cardViewportWidth,
    this.outlined = false,
    this.outlineRadius,
    this.firstHeading,
    this.cardHeading,
    this.pinLastColumn = false,
    this.selected,
    this.wrapRow,
  });

  final List<AckwrapTableColumn> columns;
  final int rowCount;
  final List<Widget> Function(BuildContext context, int index) cells;
  final IndexedWidgetBuilder compactRow;
  final double minimumWidth;
  final double minimumRowHeight;
  final Key? listKey;
  final Key Function(int)? rowKey;
  final Widget? empty;

  /// Use only when the containing page owns vertical scrolling.
  final bool shrinkWrap;

  /// Horizontal padding inside each cell, rather than gaps between cells.
  final double? cellInset;

  /// If set, use cards below this viewport width and scroll wide columns
  /// horizontally above it. Otherwise cards follow the available table width.
  final double? cardViewportWidth;
  final bool outlined;
  final BorderRadius? outlineRadius;
  final Widget? firstHeading, cardHeading;

  /// Keep the last column visible while a [cardViewportWidth] table scrolls.
  final bool pinLastColumn;
  final bool Function(int index)? selected;

  /// Optional interaction around the entire row in either layout.
  final Widget Function(BuildContext context, int index, Widget row)? wrapRow;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final scale = MediaQuery.textScalerOf(context);
        final minWidth = scale.scale(minimumWidth);
        final breakpoint = cardViewportWidth;
        final viewport = math.max(
          0.0,
          constraints.maxWidth - (outlined ? 2 : 0),
        );
        final pinnedWidth = pinLastColumn
            ? minWidth *
                  columns.last.$2 /
                  columns.fold(0, (sum, column) => sum + column.$2)
            : 0.0;
        final minReadableWidth = pinnedWidth + scale.scale(120);
        final compact = breakpoint == null
            ? constraints.maxWidth < minWidth
            : MediaQuery.sizeOf(context).width < breakpoint ||
                  (pinLastColumn && viewport < minReadableWidth);
        final radius = outlined && breakpoint != null ? outlineRadius : null;
        Widget buildTable(_PinnedColumn? pin) {
          Widget row(BuildContext context, int index) {
            final key = rowKey?.call(index);
            final child = compact
                ? compactRow(context, index)
                : _TableHover(
                    key: key,
                    selected: selected?.call(index) ?? false,
                    builder: (fill) => _line(
                      context,
                      cells(context, index),
                      pin: pin,
                      pinFill: Color.alphaBlend(fill, t.card),
                    ),
                  );
            final wrap = wrapRow;
            return wrap == null
                ? child
                : KeyedSubtree(
                    key: key == null ? null : ValueKey(key),
                    child: wrap(context, index, child),
                  );
          }

          final separator = compact && (shrinkWrap || t.mobile)
              ? SizedBox(height: t.mobile ? 8 : 12)
              : Divider(height: 1, color: t.line);
          final list = switch ((rowCount, empty, shrinkWrap)) {
            (0, final empty?, _) => empty,
            (_, _, true) => Column(
              key: listKey,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var index = 0; index < rowCount; index++) ...[
                  if (index > 0) separator,
                  row(context, index),
                ],
              ],
            ),
            _ => ListView.separated(
              key: listKey,
              primary: false,
              padding: EdgeInsets.zero,
              itemCount: rowCount,
              itemBuilder: row,
              separatorBuilder: (_, _) => separator,
            ),
          };
          return Column(
            mainAxisSize: shrinkWrap ? MainAxisSize.min : MainAxisSize.max,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (compact && cardHeading != null) ...[
                cardHeading!,
                SizedBox(height: t.mobile ? 8 : 12),
              ],
              if (!compact)
                ClipRRect(
                  borderRadius: radius == null
                      ? const BorderRadius.all(Radius.circular(12))
                      : BorderRadius.zero,
                  clipper: radius != null || pin == null || pin.overflow == 0
                      ? null
                      : _PinnedHeaderClipper(pin, Directionality.of(context)),
                  child: ColoredBox(
                    color: t.panelInset(context, strong: true),
                    child: _line(
                      context,
                      [
                        for (final (index, (label, _)) in columns.indexed)
                          if (index == 0 && firstHeading != null)
                            firstHeading!
                          else
                            Text(label),
                      ],
                      heading: true,
                      pin: pin,
                      pinFill: t.inset,
                    ),
                  ),
                ),
              if (shrinkWrap)
                list
              else
                Expanded(key: const ValueKey('table-body'), child: list),
            ],
          );
        }

        if (breakpoint == null || compact) return buildTable(null);
        final scroll = _HorizontalTable(
          width: math.max(viewport, minWidth),
          overflow: viewport < minWidth,
          pinnedExtent: viewport < minWidth ? pinnedWidth : 0,
          pinLastColumn: pinLastColumn,
          builder: (controller) => buildTable(
            pinLastColumn
                ? (
                    controller: controller,
                    overflow: math.max(0.0, minWidth - viewport),
                  )
                : null,
          ),
        );
        return outlined
            ? Container(
                decoration: BoxDecoration(
                  border: Border.all(color: t.border),
                  borderRadius: radius,
                ),
                clipBehavior: radius == null ? Clip.none : Clip.antiAlias,
                child: scroll,
              )
            : scroll;
      },
    );
  }

  Widget _line(
    BuildContext context,
    List<Widget> children, {
    bool heading = false,
    _PinnedColumn? pin,
    Color? pinFill,
  }) {
    final theme = Theme.of(context);
    final last = children.length - 1;
    final vertical = heading ? (cellInset == null ? 4.0 : 10.0) : 8.0;
    Widget cell(int i) {
      final inset = cellInset ?? 0;
      return Padding(
        padding: EdgeInsetsDirectional.fromSTEB(
          inset,
          0,
          pinLastColumn && i == last ? 0 : inset,
          0,
        ),
        child: heading
            ? Semantics(header: true, child: children[i])
            : children[i],
      );
    }

    List<Widget> flexCells() {
      var column = 0;
      final result = <Widget>[];
      for (final (index, child) in children.indexed) {
        final span = child is AckwrapTableSpan ? child.columns : 1;
        var flex = 0;
        for (var i = 0; i < span; i++) {
          flex += columns[column++].$2;
        }
        result.add(Expanded(flex: flex, child: cell(index)));
      }
      assert(column == columns.length);
      return result;
    }

    return DefaultTextStyle.merge(
      style: theme.textTheme.bodySmall?.copyWith(
        color: AckwrapTokens.of(context).secondary,
        fontWeight: heading ? FontWeight.w600 : FontWeight.w400,
        height: cellInset == null ? null : 4 / 3,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minHeight:
              (heading ? AckwrapTokens.tableHeaderHeight : minimumRowHeight) +
              2 * AckwrapTokens.of(context).extraVerticalPadding,
        ),
        child: pin == null
            ? Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: cellInset == null ? 12 : 0,
                  vertical: vertical,
                ),
                child: Row(
                  spacing: cellInset == null ? 10 : 0,
                  children: flexCells(),
                ),
              )
            : Table(
                defaultVerticalAlignment:
                    TableCellVerticalAlignment.intrinsicHeight,
                columnWidths: {
                  for (var i = 0; i < children.length; i++)
                    i: FlexColumnWidth(columns[i].$2.toDouble()),
                },
                children: [
                  TableRow(
                    children: [
                      for (var i = 0; i < children.length; i++)
                        if (i != last)
                          _paddedTableCell(vertical, cell(i))
                        else
                          _PinnedTableCell(
                            pin: pin,
                            fill: pinFill!,
                            child: _paddedTableCell(vertical, cell(i)),
                          ),
                    ],
                  ),
                ],
              ),
      ),
    );
  }

  Widget _paddedTableCell(double vertical, Widget child) => Padding(
    padding: EdgeInsets.symmetric(vertical: vertical),
    child: Align(alignment: AlignmentDirectional.centerStart, child: child),
  );
}

typedef _PinnedColumn = ({ScrollController controller, double overflow});

/// Keep the rounded header within the viewport, including the pinned cell.
class _PinnedHeaderClipper extends CustomClipper<RRect> {
  _PinnedHeaderClipper(this.pin, this.direction)
    : super(reclip: pin.controller);

  final _PinnedColumn pin;
  final TextDirection direction;

  @override
  RRect getClip(Size size) {
    final scroll = pin.controller.hasClients ? pin.controller.offset : 0.0;
    final offset = scroll.clamp(0.0, pin.overflow);
    final left = direction == TextDirection.ltr
        ? offset
        : pin.overflow - offset;
    return RRect.fromRectAndRadius(
      Rect.fromLTWH(left, 0, size.width - pin.overflow, size.height),
      const Radius.circular(12),
    );
  }

  @override
  bool shouldReclip(_PinnedHeaderClipper oldClipper) =>
      oldClipper.pin != pin || oldClipper.direction != direction;
}

/// Moves the real cell rather than painting a duplicate. Hit testing and
/// keyboard focus follow the visible position.
class _PinnedTableCell extends StatelessWidget {
  const _PinnedTableCell({
    required this.pin,
    required this.fill,
    required this.child,
  });

  final _PinnedColumn pin;
  final Color fill;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: pin.controller,
    child: ColoredBox(color: fill, child: child),
    builder: (context, child) {
      final offset = pin.controller.hasClients ? pin.controller.offset : 0.0;
      final distance = math.max(0.0, pin.overflow - offset);
      return Transform.translate(
        offset: Offset(
          Directionality.of(context) == TextDirection.ltr
              ? -distance
              : distance,
          0,
        ),
        child: child,
      );
    },
  );
}

class _HorizontalTable extends StatefulWidget {
  const _HorizontalTable({
    required this.width,
    required this.overflow,
    required this.builder,
    required this.pinnedExtent,
    required this.pinLastColumn,
  });

  final double width;
  final bool overflow;
  final double pinnedExtent;
  final bool pinLastColumn;
  final Widget Function(ScrollController) builder;

  @override
  State<_HorizontalTable> createState() => _HorizontalTableState();
}

class _HorizontalTableState extends State<_HorizontalTable> {
  final _controller = ScrollController(keepScrollOffset: false);
  late final _policy = WidgetOrderTraversalPolicy(
    requestFocusCallback: _revealFocus,
  );

  void _revealFocus(
    FocusNode node, {
    double? alignment,
    ScrollPositionAlignmentPolicy? alignmentPolicy,
    Duration? duration,
    Curve? curve,
  }) {
    FocusTraversalPolicy.defaultTraversalRequestFocusCallback(
      node,
      alignment: alignment,
      alignmentPolicy: alignmentPolicy,
    );
    final context = node.context;
    if (widget.pinnedExtent == 0 ||
        !_controller.hasClients ||
        context == null ||
        context.findAncestorWidgetOfExactType<_PinnedTableCell>() != null) {
      return;
    }
    final box = context.findRenderObject();
    if (box == null) return;
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport == null) return;
    // Default ensureVisible knows about the viewport but not the pinned layer.
    // Reveal the focused cell before that layer as well.
    final position = _controller.position;
    final end = viewport.getOffsetToReveal(box, 1).offset + widget.pinnedExtent;
    if (end > position.pixels) {
      position.jumpTo(
        end.clamp(position.minScrollExtent, position.maxScrollExtent),
      );
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final view = SingleChildScrollView(
      controller: _controller,
      primary: false,
      scrollDirection: Axis.horizontal,
      padding: EdgeInsets.only(bottom: widget.overflow ? 15 : 0),
      child: SizedBox(width: widget.width, child: widget.builder(_controller)),
    );
    if (widget.pinLastColumn) {
      return FocusTraversalGroup(
        policy: _policy,
        child: AckwrapScrollbar(
          controller: _controller,
          axis: Axis.horizontal,
          child: view,
        ),
      );
    }
    return Scrollbar(
      controller: _controller,
      thumbVisibility: widget.overflow,
      thickness: 6,
      notificationPredicate: (n) => n.metrics.axis == Axis.horizontal,
      child: ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
        child: view,
      ),
    );
  }
}

/// Labeled card counterpart of a table row when the columns no longer fit.
class AckwrapTableCard extends StatelessWidget {
  const AckwrapTableCard({
    super.key,
    this.title,
    required this.fields,
    required this.actions,
    this.leading,
    this.trailing,
    this.selected = false,
  });

  final String? title;
  final List<Widget> fields;
  final List<Widget> actions;
  final Widget? leading;
  final Widget? trailing;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final style = Theme.of(
      context,
    ).textTheme.bodySmall!.copyWith(height: 4 / 3, color: t.secondary);
    final inlineActions =
        t.mobile &&
        actions.isNotEmpty &&
        actions.length <= 3 &&
        actions.every((w) => w is AckwrapIconAction);
    final pairFields =
        t.mobile &&
        fields.length >= 2 &&
        fields.every((w) => w is AckwrapTableField);
    final hasHeader =
        title != null || leading != null || trailing != null || inlineActions;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: selected
            ? Color.alphaBlend(t.accentWash, t.panelInset(context))
            : t.panelInset(context),
        border: Border.all(color: t.line),
        borderRadius: BorderRadius.circular(
          t.mobile ? t.radiusMedium : t.radiusLarge,
        ),
      ),
      child: Padding(
        padding: t.mobile
            ? const EdgeInsets.symmetric(horizontal: 11, vertical: 9)
            : const EdgeInsets.all(17),
        child: DefaultTextStyle(
          style: style,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: t.mobile ? 6 : 12,
            children: [
              if (hasHeader)
                Row(
                  spacing: t.mobile ? (inlineActions ? 4 : 8) : 12,
                  children: [
                    ?leading,
                    Expanded(
                      child: title == null
                          ? const SizedBox.shrink()
                          : AckwrapFlagText(
                              title!,
                              style: TextStyle(
                                color: t.text,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                    ),
                    ?trailing,
                    if (inlineActions) ...actions,
                  ],
                ),
              if (pairFields)
                LayoutBuilder(
                  builder: (context, constraints) {
                    final twoColumn = constraints.maxWidth >= 230;
                    final itemWidth = twoColumn
                        ? (constraints.maxWidth - 8) / 2 - .01
                        : constraints.maxWidth;
                    return Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        for (final field in fields)
                          SizedBox(width: itemWidth, child: field),
                      ],
                    );
                  },
                )
              else
                ...fields,
              if (actions.isNotEmpty && !inlineActions)
                DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border(top: BorderSide(color: t.line)),
                  ),
                  child: Padding(
                    padding: EdgeInsets.only(top: t.mobile ? 6 : 13),
                    child: Wrap(
                      spacing: t.mobile ? 6 : 8,
                      runSpacing: t.mobile ? 6 : 8,
                      children: actions,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Return individual actions so the table and compact card can lay them out
/// using their existing gaps and wrapping behavior.
List<Widget> ackwrapRowActions({
  required String editLabel,
  required String deleteLabel,
  required VoidCallback? onEdit,
  required VoidCallback? onDelete,
  required bool narrow,
  Key? editKey,
}) {
  final size = narrow ? AckwrapButtonSize.table : AckwrapButtonSize.row;
  return [
    AckwrapIconAction(
      key: editKey,
      label: editLabel,
      icon: Icons.edit_outlined,
      size: size,
      onPressed: onEdit,
    ),
    AckwrapIconAction(
      label: deleteLabel,
      icon: Icons.delete_outline_rounded,
      variant: AckwrapButtonVariant.dangerAction,
      size: size,
      onPressed: onDelete,
    ),
  ];
}

class AckwrapTableField extends StatelessWidget {
  const AckwrapTableField(
    this.label,
    this.value, {
    super.key,
    this.labelStyle,
    this.spacing,
    this.singleLine = false,
  });
  final TextStyle? labelStyle;
  final double? spacing;
  final bool singleLine;

  final String label;
  final Widget value;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: spacing ?? (t.mobile ? 2 : 4),
      children: [
        Text(
          label,
          maxLines: singleLine ? 1 : null,
          overflow: singleLine ? TextOverflow.ellipsis : null,
          style: labelStyle ?? TextStyle(fontSize: 10, color: t.tertiary),
        ),
        value,
      ],
    );
  }
}

class AckwrapTableText extends StatelessWidget {
  const AckwrapTableText(this.text, {super.key, this.strong = false});

  final String text;
  final bool strong;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: text,
    excludeFromSemantics: true,
    child: AckwrapFlagText(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: strong
          ? TextStyle(
              color: AckwrapTokens.of(context).text,
              fontWeight: FontWeight.w500,
            )
          : null,
    ),
  );
}

class _TableHover extends StatefulWidget {
  const _TableHover({super.key, required this.builder, required this.selected});
  final Widget Function(Color) builder;
  final bool selected;

  @override
  State<_TableHover> createState() => _TableHoverState();
}

class _TableHoverState extends State<_TableHover> {
  bool _inside = false;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final fill = widget.selected
        ? t.accentWash
        : _inside
        ? t.rowHover
        : Colors.transparent;
    return MouseRegion(
      onEnter: (_) => setState(() => _inside = true),
      onExit: (_) => setState(() => _inside = false),
      child: ColoredBox(color: fill, child: widget.builder(fill)),
    );
  }
}

class AckwrapSectionHeader extends StatelessWidget {
  const AckwrapSectionHeader({
    super.key,
    required this.title,
    this.details = const [],
    this.spacing = 4,
  });

  final Widget title;
  final List<Widget> details;
  final double spacing;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: spacing,
    children: [
      Semantics(header: true, child: title),
      ...details,
    ],
  );
}
