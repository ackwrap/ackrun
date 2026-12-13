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

class _MobileNodeTable extends StatefulWidget {
  const _MobileNodeTable({
    super.key,
    required this.items,
    this.offset = 0,
    required this.selected,
    required this.testing,
    required this.pageSelection,
    required this.onTogglePage,
    required this.onToggleNode,
    required this.onEnabled,
    required this.onPreferred,
    required this.onProbe,
    required this.onDetails,
    required this.empty,
  });

  final List<DesktopNode> items;
  final int offset;
  final Set<String> selected;
  final Set<String> testing;
  final bool? pageSelection;
  final ValueChanged<bool?>? onTogglePage;
  final ValueChanged<DesktopNode>? onToggleNode;
  final ValueChanged<DesktopNode>? onEnabled;
  final ValueChanged<DesktopNode>? onPreferred;
  final ValueChanged<DesktopNode>? onProbe;
  final void Function(DesktopNode node, _NodeView view)? onDetails;
  final Widget empty;

  @override
  State<_MobileNodeTable> createState() => _MobileNodeTableState();
}

class _MobileNodeTableState extends State<_MobileNodeTable> {
  static const _checkColWidth = 34.0;
  static const _delayColWidth = 58.0;
  static const _actionColWidth = 64.0;

  DesktopNode? _expanded;

  static bool _sameNode(DesktopNode a, DesktopNode b) {
    if (identical(a, b)) return true;
    if (a is LibraryNode && b is LibraryNode) {
      if (a.id != null || b.id != null) return a.id == b.id;
      if (a.subscriptionId != null || b.subscriptionId != null) {
        return a.uid == b.uid && a.subscriptionId == b.subscriptionId;
      }
    }
    return a.uid == b.uid && a.source == b.source;
  }

  bool _isExpanded(DesktopNode node) {
    final current = _expanded;
    if (current == null) return false;
    if (identical(current, node)) return true;
    return !widget.items.any((item) => identical(item, current)) &&
        _sameNode(current, node);
  }

  @override
  void didUpdateWidget(_MobileNodeTable oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.offset != widget.offset) {
      _expanded = null;
      return;
    }
    final current = _expanded;
    if (current != null) {
      _expanded =
          widget.items.where((item) => identical(item, current)).firstOrNull ??
          widget.items.where((item) => _sameNode(item, current)).firstOrNull;
    }
  }

  void _toggleRow(DesktopNode node) {
    setState(() {
      _expanded = _isExpanded(node) ? null : node;
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context);
    final scale = MediaQuery.textScalerOf(context);
    final headerHeight = math.max(34.0, scale.scale(30));
    final delayColWidth = math.max(_delayColWidth, scale.scale(_delayColWidth));
    final actionColWidth = math.max(
      _actionColWidth,
      scale.scale(_actionColWidth),
    );
    final zh = desktopLocale.languageCode == 'zh';
    final headStyle = theme.textTheme.labelSmall?.copyWith(
      color: t.secondary,
      fontSize: 11.5,
      fontWeight: FontWeight.w600,
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(t.radiusMedium),
        border: Border.all(color: t.line),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(t.radiusMedium),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ColoredBox(
              color: t.inset,
              child: SizedBox(
                height: headerHeight,
                child: Row(
                  children: [
                    SizedBox(
                      width: _checkColWidth,
                      child: Center(
                        child: _NodeCheckbox(
                          caption: strings.selectCurrentPage,
                          checked: widget.pageSelection,
                          onChanged: widget.items.isEmpty
                              ? null
                              : widget.onTogglePage,
                        ),
                      ),
                    ),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Text(
                          zh ? '节点' : 'Nodes',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: headStyle,
                        ),
                      ),
                    ),
                    SizedBox(
                      width: delayColWidth,
                      child: Text(
                        strings.delay,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: headStyle,
                      ),
                    ),
                    SizedBox(
                      width: actionColWidth,
                      child: Text(
                        strings.operation,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: headStyle,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Divider(height: 1, color: t.line),
            if (widget.items.isEmpty)
              widget.empty
            else
              for (final (index, node) in widget.items.indexed) ...[
                if (index > 0) Divider(height: 1, color: t.line),
                _buildRow(
                  context,
                  node,
                  zh: zh,
                  delayColWidth: delayColWidth,
                  actionColWidth: actionColWidth,
                ),
              ],
          ],
        ),
      ),
    );
  }

  Widget _buildRow(
    BuildContext context,
    DesktopNode node, {
    required bool zh,
    required double delayColWidth,
    required double actionColWidth,
  }) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context);
    final isSelected = widget.selected.contains(_selectionKey(node));
    final isTesting = widget.testing.contains(node.uid);
    final isExpanded = _isExpanded(node);
    final canProbe = !isTesting && widget.onProbe != null;
    final canPreferred = widget.onPreferred != null;
    final status = _nodeStatus(node);
    final unavailable = status == 'unavailable';
    final name = _nodeName(node);
    final latencyText = isTesting
        ? strings.speeding
        : node.latencyMs != null && node.latencyMs! > 0
        ? '${node.latencyMs} ms'
        : unavailable
        ? (zh ? '失败' : 'Fail')
        : (zh ? '测速' : 'Ping');
    final latencyColor = isTesting
        ? t.secondary
        : widget.onProbe == null
        ? t.disabled
        : unavailable
        ? t.error
        : (node.latencyMs != null &&
                  node.latencyMs! > 0 &&
                  node.latencyMs! < 250)
        ? t.success
        : t.accent;

    return Column(
      key: ObjectKey(node),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ColoredBox(
          color: isSelected
              ? t.amberSoft.withValues(alpha: t.dark ? .14 : .28)
              : Colors.transparent,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Row(
              children: [
                SizedBox(
                  width: _checkColWidth,
                  child: Center(
                    child: _NodeCheckbox(
                      caption: strings.selection2(name),
                      checked: isSelected,
                      onChanged: widget.onToggleNode == null
                          ? null
                          : (_) => widget.onToggleNode!(node),
                    ),
                  ),
                ),
                Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => _toggleRow(node),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: 5,
                        horizontal: 4,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 1.5,
                        children: [
                          AckwrapFlagText(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: node.enabled ? t.text : t.tertiary,
                              height: 1.25,
                            ),
                          ),
                          Text.rich(
                            TextSpan(
                              children: [
                                if (!node.enabled)
                                  TextSpan(
                                    text: '${strings.disableAction} · ',
                                    style: TextStyle(color: t.error),
                                  ),
                                TextSpan(
                                  text:
                                      '${_nodeProtocol(node)} · ${_nodeSource(node)}',
                                ),
                              ],
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontSize: 11,
                              color: t.secondary,
                              height: 1.2,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                SizedBox(
                  width: delayColWidth,
                  child: Semantics(
                    button: true,
                    enabled: canProbe,
                    label: '${_SourceNodesState._probeLabel} $name',
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: canProbe ? () => widget.onProbe!(node) : null,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          vertical: 10,
                          horizontal: 2,
                        ),
                        child: Text(
                          latencyText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: latencyColor,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                SizedBox(
                  width: actionColWidth,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Semantics(
                        button: true,
                        enabled: canPreferred,
                        toggled: node.preferred,
                        label: node.preferred
                            ? strings.undoPriority
                            : strings.setPriority,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: canPreferred
                              ? () => widget.onPreferred!(node)
                              : null,
                          child: SizedBox(
                            width: 30,
                            height: 38,
                            child: Icon(
                              node.preferred
                                  ? Icons.star_rounded
                                  : Icons.star_border_rounded,
                              size: 17,
                              color: !canPreferred
                                  ? t.disabled
                                  : (node.preferred ? t.accent : t.tertiary),
                            ),
                          ),
                        ),
                      ),
                      Semantics(
                        button: true,
                        expanded: isExpanded,
                        label: strings.details,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => _toggleRow(node),
                          child: SizedBox(
                            width: 30,
                            height: 38,
                            child: Icon(
                              isExpanded
                                  ? Icons.keyboard_arrow_up_rounded
                                  : Icons.keyboard_arrow_down_rounded,
                              size: 18,
                              color: isExpanded ? t.text : t.secondary,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        if (isExpanded) ...[
          Divider(height: 1, color: t.line),
          ColoredBox(
            color: t.inset,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 4,
                children: [
                  AckwrapFlagText(
                    name,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: t.text,
                    ),
                  ),
                  Text(
                    '${_nodeProtocol(node)} · ${strings.hidden} · $status',
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontSize: 11,
                      color: t.secondary,
                    ),
                  ),
                  Text(
                    '${strings.subscriptions5}：${_nodeSource(node)} · UID：${_shortUid(node)}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontSize: 11,
                      color: t.secondary,
                    ),
                  ),
                  Text(
                    '${strings.updateTime} · ${_nodeUpdated(node)}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontSize: 11,
                      color: t.tertiary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      _mobileDetailChip(
                        context,
                        icon: Icons.power_settings_new_rounded,
                        label: node.enabled
                            ? strings.disableAction
                            : strings.enable,
                        onPressed: widget.onEnabled == null
                            ? null
                            : () => widget.onEnabled!(node),
                      ),
                      for (final (kind, label, icon, _)
                          in _NodeRow._actionLabels)
                        _mobileDetailChip(
                          context,
                          icon: icon,
                          label: label,
                          onPressed: widget.onDetails == null
                              ? null
                              : () => widget.onDetails!(node, kind),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _mobileDetailChip(
    BuildContext context, {
    required IconData icon,
    required String label,
    required VoidCallback? onPressed,
  }) => OutlinedButton(
    onPressed: onPressed,
    style: ackwrapButtonStyle(context, size: AckwrapButtonSize.table).copyWith(
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      ),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 4,
      children: [
        Icon(icon, size: 13),
        Text(label, style: const TextStyle(fontSize: 11.5)),
      ],
    ),
  );
}
