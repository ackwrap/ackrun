part of 'source_nodes.dart';

String _nodeName(DesktopNode node) =>
    sourceLabel(node.name, strings.unnamedNode);
String _nodeProtocol(DesktopNode node) =>
    sourceLabel(node.protocol, strings.unknownProtocol);
String _nodeSource(DesktopNode node) =>
    sourceLabel(node.source, strings.unknownSource);
String _nodeStatus(DesktopNode node) => switch (node) {
  LibraryNode(:final status) => status.name,
  _ => '--',
};
String _shortUid(DesktopNode node) => LibraryNodeActions.supportsUid(node.uid)
    ? '${node.uid.substring(0, 12)}…'
    : strings.hidden;

String _nodeUpdated(DesktopNode node) {
  if (node case LibraryNode(updatedAt: final time?)) {
    final local = time.toLocal();
    String pad(int n) => '$n'.padLeft(2, '0');
    return '${local.year}/${pad(local.month)}/${pad(local.day)} '
        '${pad(local.hour)}:${pad(local.minute)}:${pad(local.second)}';
  }
  return '--';
}

enum _NodeView { details, trace, exit }

class _NodeCheckbox extends StatelessWidget {
  const _NodeCheckbox({
    required this.caption,
    required this.checked,
    required this.onChanged,
    this.showCaption = false,
    this.compactCard = false,
  });

  final String caption;
  final bool? checked;
  final ValueChanged<bool?>? onChanged;
  final bool showCaption, compactCard;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final size = t.controlHeight(compactCard ? 18 : 16);
    final checkbox = SizedBox(
      width: size,
      height: size,
      child: Transform.scale(
        scale: t.compact && !compactCard ? 13 / Checkbox.width : 1,
        transformHitTests: false,
        child: Checkbox(
          value: checked,
          tristate: true,
          onChanged: onChanged,
          semanticLabel: caption,
          materialTapTargetSize: t.tapTargets,
          visualDensity: VisualDensity.compact,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(3)),
        ),
      ),
    );
    if (!showCaption) return checkbox;
    return SizedBox(
      height: t.controlHeight(16),
      child: Row(
        spacing: 6,
        children: [
          checkbox,
          Flexible(
            child: ExcludeSemantics(
              child: GestureDetector(
                onTap: onChanged == null
                    ? null
                    : () => onChanged!(!(checked ?? false)),
                child: Text(
                  caption,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _NodeRow extends StatelessWidget {
  const _NodeRow({
    super.key,
    required this.node,
    required this.selected,
    required this.testing,
    this.onSelect,
    this.onEnabled,
    this.onPreferred,
    this.onProbe,
    this.onDetails,
  });

  final DesktopNode node;
  final bool selected, testing;
  final ValueChanged<bool?>? onSelect;
  final VoidCallback? onEnabled, onPreferred, onProbe;
  final ValueChanged<_NodeView>? onDetails;

  Widget _checkbox({bool card = false}) => _NodeCheckbox(
    caption: strings.selection2((_nodeName(node)).toString()),
    checked: selected,
    onChanged: onSelect,
    compactCard: card,
  );

  List<(String, Widget)> _fields(BuildContext context) => [
    (strings.agreement, AckwrapTableText(_nodeProtocol(node))),
    (strings.address, Text(strings.hidden)),
    (strings.subscriptions5, AckwrapTableText(_nodeSource(node))),
    (
      'UID',
      Text(
        _shortUid(node),
        style: const TextStyle(fontFamily: 'monospace'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    ),
    (
      strings.delay,
      _statusButton(
        context,
        _SourceNodesState._probeLabel,
        testing
            ? strings.speeding
            : node.latencyMs == null
            ? '--'
            : '${node.latencyMs} ms',
        onProbe,
      ),
    ),
    (strings.status, Text(_nodeStatus(node))),
    (
      strings.enable,
      _statusButton(
        context,
        node.enabled ? strings.disableNode : strings.enableNode,
        node.enabled ? strings.enable : strings.disableAction,
        onEnabled,
      ),
    ),
    (
      strings.preferred,
      _statusButton(
        context,
        node.preferred ? strings.undoPriority : strings.setPriority,
        node.preferred ? strings.preferred : strings.normal,
        onPreferred,
        icon: Icons.star_border,
      ),
    ),
    (strings.updateTime, AckwrapTableText(_nodeUpdated(node))),
  ];

  Widget _statusButton(
    BuildContext context,
    String tooltip,
    String text,
    VoidCallback? action, {
    IconData? icon,
  }) => Align(
    alignment: AlignmentDirectional.centerStart,
    child: Tooltip(
      message: tooltip,
      child: OutlinedButton(
        onPressed: action,
        style: ackwrapButtonStyle(context, size: AckwrapButtonSize.table),
        child: icon == null
            ? Text(text, maxLines: 1, overflow: TextOverflow.ellipsis)
            : Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 3,
                children: [
                  Icon(icon, size: 12),
                  Flexible(
                    child: Text(
                      text,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
      ),
    ),
  );

  static List<(_NodeView, String, IconData, double)> get _actionLabels => [
    (_NodeView.trace, strings.routeTracking, Icons.route_outlined, 85.0),
    (_NodeView.exit, strings.iP, Icons.language_outlined, 74.0),
    (_NodeView.details, strings.details, Icons.visibility_outlined, 61.0),
  ];

  List<Widget> _actions({bool card = false, bool compactWidth = false}) => [
    for (final (kind, text, icon, width) in _actionLabels)
      _NodeRowAction(
        label: text,
        icon: icon,
        width: compactWidth ? width - 2 : width,
        compactCard: card,
        onPressed: onDetails == null ? null : () => onDetails!(kind),
      ),
  ];

  Widget _tableActions() => LayoutBuilder(
    builder: (context, constraints) {
      final scale = MediaQuery.textScalerOf(context);
      final needed =
          _actionLabels.fold(
            0.0,
            (sum, action) => sum + scale.scale(action.$4),
          ) +
          12;
      final tight = constraints.maxWidth < needed;
      return Wrap(
        spacing: tight ? 4 : 6,
        runSpacing: 4,
        children: _actions(compactWidth: tight),
      );
    },
  );

  List<Widget> cells(BuildContext context) => [
    _checkbox(),
    AckwrapTableText(_nodeName(node)),
    for (final (_, value) in _fields(context)) value,
    _tableActions(),
  ];

  @override
  Widget build(BuildContext context) => AckwrapTableCard(
    selected: selected,
    title: _nodeName(node),
    trailing: _checkbox(card: true),
    fields: [
      AckwrapFormColumns(
        columns: 2,
        minColumnWidth: 90,
        minViewportWidth: 0,
        columnGap: 16,
        children: [
          for (final (label, value) in _fields(context))
            AckwrapTableField(label, value),
        ],
      ),
    ],
    actions: _actions(card: true),
  );
}

class _NodeRowAction extends StatefulWidget {
  const _NodeRowAction({
    required this.label,
    required this.icon,
    required this.width,
    required this.compactCard,
    required this.onPressed,
  });

  final String label;
  final IconData icon;
  final double width;
  final bool compactCard;
  final VoidCallback? onPressed;

  @override
  State<_NodeRowAction> createState() => _NodeRowActionState();
}

class _NodeRowActionState extends State<_NodeRowAction> {
  final _focus = FocusNode();

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final height = t.controlHeight(widget.compactCard ? 32 : 28);
    final width = MediaQuery.textScalerOf(context).scale(widget.width);
    return OutlinedButton(
      focusNode: _focus,
      style: ackwrapButtonStyle(context, size: AckwrapButtonSize.row).copyWith(
        fixedSize: WidgetStatePropertyAll(
          Size(width < height ? height : width, height),
        ),
      ),
      onPressed: widget.onPressed == null
          ? null
          : () {
              _focus.requestFocus();
              widget.onPressed!();
            },
      child: Tooltip(
        message: widget.label,
        excludeFromSemantics: true,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 5,
          children: [
            Icon(widget.icon, size: 13),
            Flexible(
              child: Text(
                widget.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
