part of 'source_nodes.dart';

String _nodeName(DesktopNode node) =>
    sourceLabel(node.name, strings.unnamedNode);
String _nodeProtocol(DesktopNode node) =>
    sourceLabel(node.protocol, strings.unknownProtocol);
String _nodeSource(DesktopNode node) =>
    nodeSubscriptionLabel(node.source, strings.unknownSource);
String _nodeStatus(DesktopNode node, {bool mobile = false}) => switch (node) {
  LibraryNode(status: LibraryNodeStatus.available) => strings.available2,
  LibraryNode(status: LibraryNodeStatus.unavailable) => strings.notAvailable5,
  LibraryNode() => mobile ? strings.notTested : strings.unknown,
  _ => mobile ? strings.notTested : '--',
};
String _nodeAddress(DesktopNode node) {
  if (node is! LibraryNode || node.traceHost.isEmpty) return '--';
  final host = node.traceHost;
  final port = node.serverPort;
  if (port == null) return host;
  return host.contains(':') ? '[$host]:$port' : '$host:$port';
}

bool _canDeleteNode(DesktopNode node) =>
    node.id != null || LibraryNodeActions.supportsUid(node.uid);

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

class _NodeRow extends StatelessWidget {
  const _NodeRow({
    super.key,
    required this.node,
    required this.flagCode,
    required this.selected,
    required this.testing,
    this.onSelect,
    this.onEnabled,
    this.onDelete,
    this.onProbe,
    this.onDetails,
  });

  final DesktopNode node;
  final String? flagCode;
  final bool selected, testing;
  final ValueChanged<bool?>? onSelect;
  final VoidCallback? onEnabled, onDelete, onProbe;
  final ValueChanged<_NodeView>? onDetails;

  Widget _checkbox({bool card = false}) => AckwrapTableCheckbox(
    density: AckwrapCheckboxDensity.compact,
    label: strings.selection2((_nodeName(node)).toString()),
    value: selected,
    onChanged: onSelect,
    large: card,
  );

  List<(String, Widget)> _fields(BuildContext context) => [
    (strings.agreement, AckwrapTableText(_nodeProtocol(node))),
    (strings.address, AckwrapTableText(_nodeAddress(node))),
    (strings.subscriptions5, AckwrapTableText(_nodeSource(node))),
    (
      strings.delay,
      _statusButton(
        context,
        _SourceNodesState._probeLabel,
        testing
            ? strings.testingLatency
            : node.latencyMs == null
            ? '--'
            : '${node.latencyMs} ms',
        onProbe,
      ),
    ),
    (strings.status, Text(_nodeStatus(node))),
    (
      _english ? strings.enabled : strings.enable,
      _statusButton(
        context,
        node.enabled ? strings.disableNode : strings.enableNode,
        node.enabled
            ? (_english ? strings.enabled : strings.enable)
            : (_english ? strings.disabledStatus : strings.disableAction),
        onEnabled,
      ),
    ),
    (
      strings.updateTime,
      _english
          ? Text(_nodeUpdated(node))
          : AckwrapTableText(_nodeUpdated(node)),
    ),
  ];

  Widget _statusButton(
    BuildContext context,
    String tooltip,
    String text,
    VoidCallback? action,
  ) => Align(
    alignment: AlignmentDirectional.centerStart,
    child: Tooltip(
      message: tooltip,
      child: OutlinedButton(
        onPressed: action,
        style: ackwrapButtonStyle(context, size: AckwrapButtonSize.table),
        child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
    ),
  );

  static bool get _english => desktopLocale.languageCode == 'en';
  static int get actionColumnWidth => _english ? 356 : 304;
  static double get _shortActionWidth => _english ? 76 : 61;

  static List<(_NodeView, String, IconData, double)> get _actionLabels => [
    (
      _NodeView.trace,
      strings.routeTracking,
      Icons.route_outlined,
      _english ? 105.0 : 85.0,
    ),
    (_NodeView.exit, strings.iP, Icons.language_outlined, 74.0),
    (
      _NodeView.details,
      strings.details,
      Icons.visibility_outlined,
      _shortActionWidth,
    ),
  ];

  List<Widget> _actions({bool card = false, bool compactWidth = false}) => [
    for (final (kind, text, icon, width) in _actionLabels)
      _NodeRowAction(
        label: text,
        icon: compactWidth && _english ? null : icon,
        width: _actionWidth(width, compactWidth),
        compactCard: card,
        onPressed: onDetails == null ? null : () => onDetails!(kind),
      ),
    _NodeRowAction(
      label: strings.delete,
      icon: compactWidth && _english ? null : Icons.delete_outline,
      width: _actionWidth(_shortActionWidth, compactWidth),
      variant: AckwrapButtonVariant.dangerAction,
      compactCard: card,
      onPressed: onDelete,
    ),
  ];

  double _actionWidth(double width, bool compact) {
    if (!compact) return width;
    // Compact English actions omit the 13 px icon and its 5 px gap.
    return width - 2 - (_english ? 18 : 0);
  }

  Widget _tableActions() => LayoutBuilder(
    builder: (context, constraints) {
      final scale = MediaQuery.textScalerOf(context);
      final needed =
          _actionLabels.fold(
            scale.scale(_shortActionWidth),
            (sum, action) => sum + scale.scale(action.$4),
          ) +
          18;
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
    Row(
      spacing: 5,
      children: [
        if (flagCode case final code?) AckwrapCountryFlag(code),
        Expanded(child: AckwrapTableText(_nodeName(node))),
      ],
    ),
    for (final (_, value) in _fields(context)) value,
    _tableActions(),
  ];

  @override
  Widget build(BuildContext context) => AckwrapTableCard(
    selected: selected,
    leading: flagCode == null ? null : AckwrapCountryFlag(flagCode!),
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

class _NodeRowAction extends StatelessWidget {
  const _NodeRowAction({
    required this.label,
    required this.icon,
    required this.width,
    this.variant = AckwrapButtonVariant.secondary,
    required this.compactCard,
    required this.onPressed,
  });

  final String label;
  final IconData? icon;
  final double width;
  final AckwrapButtonVariant variant;
  final bool compactCard;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final height = AckwrapTokens.of(context)
        .controlHeight(compactCard ? 32 : 28);
    final scaledWidth = MediaQuery.textScalerOf(context).scale(width);
    return AckwrapActionButton(
      label: label,
      tooltip: label,
      icon: icon,
      variant: variant,
      size: AckwrapButtonSize.row,
      spacing: 5,
      onPressed: onPressed,
      style: ButtonStyle(
        fixedSize: WidgetStatePropertyAll(
          Size(scaledWidth < height ? height : scaledWidth, height),
        ),
      ),
    );
  }
}

/// A swipe only reveals actions. Even a full-width swipe never commits a write.
class _NodeSwipeActions extends StatefulWidget {
  const _NodeSwipeActions({
    required this.child,
    required this.trailingWidth,
    this.onProbe,
    this.onDelete,
  });

  final Widget child;
  final double trailingWidth;
  final VoidCallback? onProbe, onDelete;

  @override
  State<_NodeSwipeActions> createState() => _NodeSwipeActionsState();
}

class _NodeSwipeActionsState extends State<_NodeSwipeActions>
    with SingleTickerProviderStateMixin {
  late final _slide = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 170),
  );

  @override
  void dispose() {
    _slide.dispose();
    super.dispose();
  }

  void _close() => _slide.reverse();

  @override
  Widget build(BuildContext context) {
    if (widget.onProbe == null && widget.onDelete == null) return widget.child;
    final t = AckwrapTokens.of(context);
    // Slide over the trailing controls only, keeping the node identity visible.
    final width = widget.trailingWidth;
    final probe = desktopLocale.languageCode == 'zh' ? '探测' : 'Probe';
    Widget action(String label, Color fill, Color text, VoidCallback run) =>
        Expanded(
          child: Material(
            color: fill,
            child: InkWell(
              onTap: () {
                _close();
                run();
              },
              child: Center(
                child: Text(
                  label,
                  style: TextStyle(
                    color: text,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ),
        );
    return AnimatedBuilder(
      animation: _slide,
      child: widget.child,
      builder: (context, child) {
        final offset = width * _slide.value;
        return TapRegion(
          enabled: offset > 0,
          onTapOutside: (_) => _close(),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: offset > 0 ? _close : null,
            onHorizontalDragStart: (_) => _slide.stop(),
            onHorizontalDragUpdate: (event) =>
                _slide.value -= event.delta.dx / width,
            onHorizontalDragCancel: _close,
            onHorizontalDragEnd: (event) {
              final speed = event.velocity.pixelsPerSecond.dx;
              if (speed < -350 || (speed.abs() <= 350 && _slide.value >= .45)) {
                _slide.forward();
              } else {
                _close();
              }
            },
            child: ClipRect(
              child: Stack(
                children: [
                  ExcludeSemantics(
                    excluding: offset > 0,
                    child: IgnorePointer(ignoring: offset > 0, child: child),
                  ),
                  if (offset > 0)
                    Positioned(
                      right: offset - width,
                      top: 0,
                      bottom: 0,
                      width: width,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (widget.onProbe case final callback?)
                            action(
                              probe,
                              t.buttonPrimary,
                              t.buttonText,
                              callback,
                            ),
                          if (widget.onDelete case final callback?)
                            action(
                              strings.delete,
                              const Color(0xffcf252e),
                              Colors.white,
                              callback,
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _MobileNodeTable extends StatefulWidget {
  const _MobileNodeTable({
    super.key,
    required this.mobileDialogs,
    required this.swipeActions,
    required this.flagCodes,
    required this.onDelete,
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

  final SourceDialogScope? mobileDialogs;
  final bool swipeActions;
  final Map<String, String> flagCodes;
  final ValueChanged<DesktopNode>? onDelete;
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
    if (widget.mobileDialogs case final dialogs?) {
      unawaited(_showActions(node, dialogs));
      return;
    }
    setState(() {
      _expanded = _isExpanded(node) ? null : node;
    });
  }

  Future<void> _showActions(DesktopNode node, SourceDialogScope dialogs) async {
    if (dialogs.isOpen) return;
    final navigator = Navigator.of(context, rootNavigator: true);
    final flag = widget.flagCodes[node.name];
    final route = mobileActionSheetRoute<ValueChanged<DesktopNode>>(
      context,
      sheetKey: const ValueKey('node-action-sheet'),
      title: _nodeName(node),
      subtitle: '${_nodeProtocol(node)} · ${_nodeSource(node)}',
      leading: flag == null ? null : AckwrapCountryFlag(flag, size: 25),
      builder: (context) {
        final theme = Theme.of(context);
        Widget action(
          IconData icon,
          String label,
          ValueChanged<DesktopNode>? select,
        ) => ListTile(
          leading: Icon(icon, size: 21),
          title: Text(label, style: theme.textTheme.bodyLarge),
          enabled: select != null,
          onTap: select == null ? null : () => Navigator.pop(context, select),
        );
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (kind, label, icon, _) in _NodeRow._actionLabels)
              action(
                icon,
                label,
                widget.onDetails == null
                    ? null
                    : (current) => widget.onDetails?.call(current, kind),
              ),
            action(
              Icons.power_settings_new_rounded,
              node.enabled ? strings.disableAction : strings.enable,
              widget.onEnabled == null
                  ? null
                  : (current) {
                      if (current.enabled == node.enabled) {
                        widget.onEnabled?.call(current);
                      }
                    },
            ),
          ],
        );
      },
    );
    dialogs.track(route);
    final selected = await navigator.push(route);
    if (!mounted || selected == null || dialogs != widget.mobileDialogs) return;
    // A refresh may have replaced this row while the sheet was open.
    final current = widget.items
        .where((item) => _sameNode(node, item))
        .firstOrNull;
    if (current != null) selected(current);
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context);
    final scale = MediaQuery.textScalerOf(context);
    final headerHeight = math.max(34.0, scale.scale(30));
    final delayColWidth = math.max(_delayColWidth, scale.scale(_delayColWidth));
    final actions = widget.mobileDialogs == null ? 34.0 : _actionColWidth;
    final actionColWidth = math.max(actions, scale.scale(actions));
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
                        child: AckwrapTableCheckbox(
                          density: AckwrapCheckboxDensity.compact,
                          label: strings.selectCurrentPage,
                          value: widget.pageSelection,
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
    final unavailable =
        node is LibraryNode && node.status == LibraryNodeStatus.unavailable;
    final name = _nodeName(node);
    final flag = widget.flagCodes[node.name];
    final delete = widget.onDelete != null && _canDeleteNode(node)
        ? () => widget.onDelete!(node)
        : null;
    final latencyText = isTesting
        ? strings.testingLatency
        : node.latencyMs != null && node.latencyMs! > 0
        ? '${node.latencyMs} ms'
        : unavailable
        ? (zh ? '失败' : 'Failed')
        : (zh ? '测速' : 'Test');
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
        _NodeSwipeActions(
          trailingWidth: delayColWidth + actionColWidth,
          onProbe: widget.swipeActions && canProbe
              ? () => widget.onProbe!(node)
              : null,
          onDelete: widget.swipeActions ? delete : null,
          child: ColoredBox(
            color: isSelected
                ? t.amberSoft.withValues(alpha: t.dark ? .14 : .28)
                : Colors.transparent,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: widget.swipeActions ? 48 : 44,
              ),
              child: Row(
                children: [
                  SizedBox(
                    width: _checkColWidth,
                    child: Center(
                      child: AckwrapTableCheckbox(
                        density: AckwrapCheckboxDensity.compact,
                        label: strings.selection2(name),
                        value: isSelected,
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
                            Row(
                              children: [
                                if (flag != null) ...[
                                  AckwrapCountryFlag(flag, size: 18),
                                  const SizedBox(width: 5),
                                ],
                                Expanded(
                                  child: AckwrapFlagText(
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
                                ),
                              ],
                            ),
                            Text.rich(
                              TextSpan(
                                children: [
                                  if (!node.enabled)
                                    TextSpan(
                                      text:
                                          '${zh ? strings.disableAction : strings.disabledStatus} · ',
                                      style: TextStyle(color: t.error),
                                    ),
                                  TextSpan(
                                    text:
                                        '${_nodeProtocol(node)} · ${_nodeSource(node)}',
                                  ),
                                ],
                              ),
                              maxLines: zh ? 1 : 2,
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
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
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
                        if (widget.mobileDialogs != null)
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
                                      : (node.preferred
                                            ? t.accent
                                            : t.tertiary),
                                ),
                              ),
                            ),
                          ),
                        Semantics(
                          button: true,
                          expanded: widget.mobileDialogs == null
                              ? isExpanded
                              : null,
                          label: strings.details,
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () => _toggleRow(node),
                            child: SizedBox(
                              width: 30,
                              height: 38,
                              child: Icon(
                                widget.mobileDialogs != null
                                    ? Icons.chevron_right_rounded
                                    : isExpanded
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
        ),
        if (isExpanded) ...[
          Divider(height: 1, color: t.line),
          ColoredBox(
            color: t.inset,
            child: AckwrapMobileDetailDrawer(
              items: [
                AckwrapMobileDetailItem(
                  '${strings.agreement} / ${strings.status}',
                  Text('${_nodeProtocol(node)} · $status'),
                ),
                AckwrapMobileDetailItem(
                  strings.subscriptions5,
                  AckwrapFlagText(_nodeSource(node)),
                ),
                AckwrapMobileDetailItem(
                  strings.address,
                  Text(_nodeAddress(node)),
                ),
                AckwrapMobileDetailItem(
                  strings.updateTime,
                  Text(_nodeUpdated(node)),
                ),
              ],
              actions: [
                _mobileDetailChip(
                  context,
                  icon: Icons.power_settings_new_rounded,
                  label: node.enabled ? strings.disableAction : strings.enable,
                  onPressed: widget.onEnabled == null
                      ? null
                      : () => widget.onEnabled!(node),
                ),
                for (final (kind, label, icon, _) in _NodeRow._actionLabels)
                  _mobileDetailChip(
                    context,
                    icon: icon,
                    label: label,
                    onPressed: widget.onDetails == null
                        ? null
                        : () => widget.onDetails!(node, kind),
                  ),
                AckwrapActionButton(
                  label: strings.delete,
                  icon: Icons.delete_outline,
                  variant: AckwrapButtonVariant.dangerAction,
                  size: AckwrapButtonSize.table,
                  onPressed: delete,
                ),
              ],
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
