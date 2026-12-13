part of 'settings_page.dart';

/// The deployed list has fixed outer tracks. Its compact layout is a single
/// bordered list with stacked rows, not the shared mobile table cards.
class _BypassList extends StatefulWidget {
  const _BypassList({
    required this.rules,
    required this.loading,
    required this.onRemove,
  });

  final List<TrafficBypassRule> rules;
  final bool loading;
  final ValueChanged<int>? onRemove;

  @override
  State<_BypassList> createState() => _BypassListState();
}

class _BypassListState extends State<_BypassList> {
  final _horizontal = ScrollController(keepScrollOffset: false);

  @override
  void dispose() {
    _horizontal.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final compactTable =
        AckwrapTokens.of(context).mobile ||
        SystemVpnScope.maybeOf(context) != null ||
        MediaQuery.sizeOf(context).width < 640;
    if (compactTable) {
      return AckwrapMobileTable(
        key: const ValueKey('traffic-bypass-list'),
        rowCount: widget.loading ? 0 : widget.rules.length,
        rowKey: (index) => ValueKey('traffic-bypass-row-$index'),
        empty: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 22),
          child: Semantics(
            liveRegion: true,
            child: Text(
              widget.loading
                  ? strings.loading
                  : strings.thereNoExclusionsForTimeBeing,
              style: _settingLabel(context).copyWith(color: t.secondary),
              textAlign: TextAlign.center,
            ),
          ),
        ),
        columns: [
          AckwrapMobileColumn(strings.matchValue, horizontalPadding: 8),
          AckwrapMobileColumn(strings.remarks, width: 78),
          AckwrapMobileColumn(
            strings.operation,
            width: 38,
            align: TextAlign.center,
            cellAlignment: Alignment.center,
            scaleWidth: false,
          ),
        ],
        cells: (context, index, _) {
          final rule = widget.rules[index];
          return [
            AckwrapMobileTitleCell(
              title: rule.value,
              monospaceTitle: true,
              subtitle: rule.kind.label,
            ),
            Text(
              rule.remark.isEmpty ? '—' : rule.remark,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: t.secondary),
            ),
            AckwrapMobileIconBtn(
              key: ValueKey('traffic-bypass-delete-$index'),
              icon: Icons.delete_outline_rounded,
              label: strings.removeExclusions,
              destructive: true,
              onPressed: widget.onRemove == null
                  ? null
                  : () => widget.onRemove!(index),
            ),
          ];
        },
      );
    }
    return Container(
      key: const ValueKey('traffic-bypass-list'),
      decoration: BoxDecoration(
        border: Border.all(color: t.border),
        borderRadius: BorderRadius.circular(t.radiusLarge),
      ),
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (MediaQuery.sizeOf(context).width < 640) {
            return _buildRows(context);
          }
          final scale = MediaQuery.textScalerOf(context);
          final type = scale.scale(180);
          final minValue = scale.scale(240);
          final minRemark = scale.scale(180);
          final action = math.max(44.0, t.controlHeight(40));
          const gaps = 3 * 12.0;
          const inset = 12.0;
          final reserved = type + action + gaps + inset;
          final viewport = constraints.maxWidth;
          // Chrome's overflowing grid includes the leading inset but not its
          // trailing padding in the scroll extent.
          final grid = math.max(viewport, reserved + minValue + minRemark);
          final trailing = (grid - reserved - minValue - minRemark).clamp(
            0.0,
            inset,
          );
          final flexible = grid - reserved - trailing;
          final value = (flexible / 1.7).clamp(minValue, flexible - minRemark);
          final tracks = [type, value, flexible - value, action];
          final rows = _buildRows(context, tracks: tracks, trailing: trailing);
          if (grid <= viewport) return rows;
          return AckwrapScrollbar(
            controller: _horizontal,
            axis: Axis.horizontal,
            child: SingleChildScrollView(
              key: const ValueKey('traffic-bypass-horizontal'),
              controller: _horizontal,
              scrollDirection: Axis.horizontal,
              primary: false,
              padding: const EdgeInsets.only(bottom: 15),
              child: SizedBox(width: grid, child: rows),
            ),
          );
        },
      ),
    );
  }

  Widget _buildRows(
    BuildContext context, {
    List<double>? tracks,
    double trailing = 12,
  }) {
    final t = AckwrapTokens.of(context);
    final secondary = _settingCaption(context);
    final heading = tracks == null
        ? null
        : ColoredBox(
            key: const ValueKey('traffic-bypass-header'),
            color: t.base,
            child: Padding(
              padding: EdgeInsetsDirectional.fromSTEB(12, 8, trailing, 8),
              child: _tracks(tracks, [
                for (final text in [
                  strings.exclusionType,
                  strings.matchValue,
                  strings.remarks,
                ])
                  Semantics(header: true, child: Text(text, style: secondary)),
                const SizedBox.shrink(),
              ]),
            ),
          );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (heading != null) ...[
          heading,
          Divider(height: 1, thickness: 1, color: t.border),
        ],
        if (widget.loading || widget.rules.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 40),
            child: Semantics(
              liveRegion: true,
              child: Text(
                widget.loading
                    ? strings.loading
                    : strings.thereNoExclusionsForTimeBeing,
                style: _settingLabel(
                  context,
                  large: true,
                ).copyWith(color: t.secondary),
                textAlign: TextAlign.center,
              ),
            ),
          )
        else
          for (final (index, rule) in widget.rules.indexed) ...[
            if (index > 0) Divider(height: 1, thickness: 1, color: t.border),
            _row(context, index, rule, tracks: tracks, trailing: trailing),
          ],
      ],
    );
  }

  Widget _row(
    BuildContext context,
    int index,
    TrafficBypassRule rule, {
    required List<double>? tracks,
    required double trailing,
  }) {
    final caption = _settingCaption(context);
    final cells = [
      Text(rule.kind.label, style: caption),
      Tooltip(
        message: rule.value,
        excludeFromSemantics: true,
        child: Text(
          rule.value,
          style: _settingLabel(context).copyWith(fontFamily: 'Consolas'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      Tooltip(
        message: rule.remark,
        excludeFromSemantics: true,
        child: Text(
          rule.remark.isEmpty ? '--' : rule.remark,
          style: caption,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      Align(
        alignment: AlignmentDirectional.centerEnd,
        child: AckwrapIconAction(
          key: ValueKey('traffic-bypass-delete-$index'),
          label: strings.removeExclusions,
          icon: Icons.delete_outline_rounded,
          iconSize: 14,
          size: AckwrapButtonSize.table,
          width: 40,
          variant: AckwrapButtonVariant.dangerAction,
          onPressed: widget.onRemove == null
              ? null
              : () => widget.onRemove!(index),
        ),
      ),
    ];
    return Padding(
      key: ValueKey('traffic-bypass-row-$index'),
      padding: EdgeInsetsDirectional.fromSTEB(12, 12, trailing, 12),
      child: tracks == null
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 8,
              children: cells,
            )
          : _tracks(tracks, cells),
    );
  }

  Widget _tracks(List<double> widths, List<Widget> children) => Row(
    spacing: 12,
    children: [
      for (final (index, child) in children.indexed)
        SizedBox(width: widths[index], child: child),
    ],
  );
}
