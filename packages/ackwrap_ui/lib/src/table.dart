import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'tokens.dart';

typedef AckwrapTableColumn = (String label, int flex);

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
    this.listKey,
    this.rowKey,
    this.empty,
    this.shrinkWrap = false,
    this.cellInset,
    this.cardViewportWidth,
    this.outlined = false,
  });

  final List<AckwrapTableColumn> columns;
  final int rowCount;
  final List<Widget> Function(BuildContext context, int index) cells;
  final IndexedWidgetBuilder compactRow;
  final double minimumWidth;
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

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final minWidth = MediaQuery.textScalerOf(context).scale(minimumWidth);
        final breakpoint = cardViewportWidth;
        final compact = breakpoint == null
            ? constraints.maxWidth < minWidth
            : MediaQuery.sizeOf(context).width < breakpoint;
        Widget row(BuildContext context, int index) => compact
            ? compactRow(context, index)
            : _TableHover(
                key: rowKey?.call(index),
                child: _line(context, cells(context, index)),
              );
        final separator = compact && shrinkWrap
            ? const SizedBox(height: 12)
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
        final table = Column(
          mainAxisSize: shrinkWrap ? MainAxisSize.min : MainAxisSize.max,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!compact)
              DecoratedBox(
                decoration: BoxDecoration(
                  color: t.inset,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: _line(context, [
                  for (final (label, _) in columns) Text(label),
                ], heading: true),
              ),
            if (shrinkWrap)
              list
            else
              Expanded(key: const ValueKey('table-body'), child: list),
          ],
        );
        if (breakpoint == null || compact) return table;
        final width = constraints.maxWidth - (outlined ? 2 : 0);
        final scroll = _HorizontalTable(
          width: math.max(width, minWidth),
          overflow: width < minWidth,
          child: table,
        );
        return outlined
            ? DecoratedBox(
                decoration: BoxDecoration(border: Border.all(color: t.border)),
                child: Padding(padding: const EdgeInsets.all(1), child: scroll),
              )
            : scroll;
      },
    );
  }

  Widget _line(
    BuildContext context,
    List<Widget> children, {
    bool heading = false,
  }) {
    assert(children.length == columns.length);
    final theme = Theme.of(context);
    return DefaultTextStyle.merge(
      style: theme.textTheme.bodySmall?.copyWith(
        color: AckwrapTokens.of(context).secondary,
        fontWeight: heading ? FontWeight.w600 : FontWeight.w400,
        height: cellInset == null ? null : 4 / 3,
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minHeight: AckwrapTokens.tableHeaderHeight,
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: cellInset == null ? 12 : 0,
            vertical: heading ? (cellInset == null ? 4 : 10) : 8,
          ),
          child: Row(
            spacing: cellInset == null ? 10 : 0,
            children: [
              for (final (index, child) in children.indexed)
                Expanded(
                  flex: columns[index].$2,
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: cellInset ?? 0),
                    child: heading
                        ? Semantics(header: true, child: child)
                        : child,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HorizontalTable extends StatefulWidget {
  const _HorizontalTable({
    required this.width,
    required this.overflow,
    required this.child,
  });

  final double width;
  final bool overflow;
  final Widget child;

  @override
  State<_HorizontalTable> createState() => _HorizontalTableState();
}

class _HorizontalTableState extends State<_HorizontalTable> {
  final _controller = ScrollController(keepScrollOffset: false);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scrollbar(
    controller: _controller,
    thumbVisibility: widget.overflow,
    thickness: 6,
    notificationPredicate: (n) => n.metrics.axis == Axis.horizontal,
    child: ScrollConfiguration(
      behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
      child: SingleChildScrollView(
        controller: _controller,
        primary: false,
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.only(bottom: widget.overflow ? 15 : 0),
        child: SizedBox(width: widget.width, child: widget.child),
      ),
    ),
  );
}

/// Labeled card counterpart of a table row when the columns no longer fit.
class AckwrapTableCard extends StatelessWidget {
  const AckwrapTableCard({
    super.key,
    required this.title,
    required this.fields,
    required this.actions,
  });

  final String title;
  final List<Widget> fields;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final style = Theme.of(
      context,
    ).textTheme.bodySmall!.copyWith(height: 4 / 3, color: t.secondary);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: t.inset,
        border: Border.all(color: t.line),
        borderRadius: BorderRadius.circular(t.radiusLarge),
      ),
      child: Padding(
        padding: const EdgeInsets.all(17),
        child: DefaultTextStyle(
          style: style,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: [
              Text(
                title,
                style: TextStyle(color: t.text, fontWeight: FontWeight.w600),
              ),
              ...fields,
              if (actions.isNotEmpty)
                DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border(top: BorderSide(color: t.line)),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.only(top: 13),
                    child: Wrap(spacing: 8, runSpacing: 8, children: actions),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class AckwrapTableField extends StatelessWidget {
  const AckwrapTableField(this.label, this.value, {super.key});

  final String label;
  final Widget value;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: 4,
    children: [
      Text(
        label,
        style: TextStyle(
          fontSize: 10,
          color: AckwrapTokens.of(context).tertiary,
        ),
      ),
      value,
    ],
  );
}

class AckwrapTableText extends StatelessWidget {
  const AckwrapTableText(this.text, {super.key, this.strong = false});

  final String text;
  final bool strong;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: text,
    excludeFromSemantics: true,
    child: Text(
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
  const _TableHover({super.key, required this.child});
  final Widget child;

  @override
  State<_TableHover> createState() => _TableHoverState();
}

class _TableHoverState extends State<_TableHover> {
  bool _inside = false;

  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: (_) => setState(() => _inside = true),
    onExit: (_) => setState(() => _inside = false),
    child: ColoredBox(
      color: _inside ? AckwrapTokens.of(context).rowHover : Colors.transparent,
      child: widget.child,
    ),
  );
}
