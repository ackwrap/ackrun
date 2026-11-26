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
  });

  final List<AckwrapTableColumn> columns;
  final int rowCount;
  final List<Widget> Function(BuildContext context, int index) cells;
  final IndexedWidgetBuilder compactRow;
  final double minimumWidth;
  final Key? listKey;
  final Key Function(int)? rowKey;
  final Widget? empty;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact =
            constraints.maxWidth <
            MediaQuery.textScalerOf(context).scale(minimumWidth);
        final list = rowCount == 0 && empty != null
            ? empty!
            : ListView.separated(
                key: listKey,
                primary: false,
                padding: EdgeInsets.zero,
                itemCount: rowCount,
                separatorBuilder: (_, _) => Divider(height: 1, color: t.line),
                itemBuilder: (context, index) => compact
                    ? compactRow(context, index)
                    : _TableHover(
                        key: rowKey?.call(index),
                        child: _line(context, cells(context, index)),
                      ),
              );
        return Column(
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
            Expanded(key: const ValueKey('table-body'), child: list),
          ],
        );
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
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minHeight: AckwrapTokens.tableHeaderHeight,
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: 12,
            vertical: heading ? 4 : 8,
          ),
          child: Row(
            spacing: 10,
            children: [
              for (final (index, child) in children.indexed)
                Expanded(
                  flex: columns[index].$2,
                  child: heading
                      ? Semantics(header: true, child: child)
                      : child,
                ),
            ],
          ),
        ),
      ),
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
