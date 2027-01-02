part of 'source_nodes.dart';

enum _NodeCommand {
  probe(Icons.bolt_outlined, 98),
  sync(Icons.refresh, 124),
  share(Icons.share_outlined, 98),
  emoji(Icons.sentiment_satisfied_alt, 107),
  rename(Icons.edit_outlined, 98),
  preferred(Icons.label_outline, 98),
  disable(Icons.power_off_outlined, 98),
  delete(Icons.delete_outline, 98, variant: AckwrapButtonVariant.dangerAction),
  enable(Icons.power_settings_new, 98);

  const _NodeCommand(
    this.icon,
    this.width, {
    this.variant = AckwrapButtonVariant.secondary,
  });

  final IconData icon;
  final double width;
  final AckwrapButtonVariant variant;

  String get label => switch (this) {
    probe => strings.nodeSpeed,
    sync => strings.syncExternalSubscriptions,
    share => strings.batchSharing,
    emoji => strings.addEmoji,
    rename => strings.changeName,
    preferred => strings.managePreferred,
    disable => strings.bulkDisable,
    delete => strings.batchRemove,
    enable => strings.batchEnable,
  };
}

String _selectionKey(DesktopNode node) =>
    node.id == null ? 'uid:${node.uid}' : 'id:${node.id}';

extension _NodeCommands on _SourceNodesState {
  List<DesktopNode> get _targets {
    final seen = <String>{};
    return [
      for (final node in _page?.items ?? const <DesktopNode>[])
        if (_selected.contains(_selectionKey(node)) &&
            seen.add(_selectionKey(node)))
          node,
    ];
  }

  bool get _canSelect => _canChange && (_page?.items.isNotEmpty ?? false);

  bool? get _pageSelection {
    final keys = _page?.items.map(_selectionKey).toSet();
    if (keys == null || keys.isEmpty || _selected.isEmpty) return false;
    return _selected.containsAll(keys) ? true : null;
  }

  void _togglePage() {
    if (!_canSelect) return;
    final clear = _pageSelection == true;
    _changeSelection(() {
      _selected.clear();
      if (!clear) _selected.addAll(_page!.items.map(_selectionKey));
    });
  }

  void _toggleNode(DesktopNode node) {
    if (!_canSelect || !_page!.items.contains(node)) return;
    _changeSelection(() {
      final key = _selectionKey(node);
      if (!_selected.remove(key)) _selected.add(key);
    });
  }

  Map<_NodeCommand, VoidCallback?> get _commands {
    final nodes = _targets;
    final selected = _canChange && nodes.isNotEmpty;
    final api = widget.optionsApi?.nodeActions;
    final inspections = widget.optionsApi?.nodeInspections;
    final shareTargets = [
      for (final node in _page?.items ?? const <DesktopNode>[])
        if (_selected.contains(_selectionKey(node)) &&
            node is LibraryNode &&
            node.id != null)
          (id: node.id!, name: _nodeName(node)),
    ];
    final ids = nodes.map((node) => node.id).whereType<int>().toList();
    final batch =
        selected &&
        api != null &&
        (ids.length == nodes.length ||
            (ids.isEmpty &&
                nodes.every(
                  (node) => LibraryNodeActions.supportsUid(node.uid),
                )));
    final selection = ids.isNotEmpty
        ? NodeSelection.ids(ids)
        : NodeSelection.uids([for (final node in nodes) node.uid]);
    return {
      _NodeCommand.probe: selected ? () => _probe(nodes) : null,
      _NodeCommand.sync: _canChange ? _sync : null,
      _NodeCommand.share:
          selected && inspections != null && shareTargets.isNotEmpty
          ? () => _shareNodes(shareTargets, inspections)
          : null,
      _NodeCommand.emoji: batch
          ? () =>
                _batch(nodes, strings.addEmoji, (_) => api.addEmoji(selection))
          : null,
      _NodeCommand.rename: batch ? () => _rename(nodes, selection, api) : null,
      _NodeCommand.preferred: selected
          ? () => _setBatchFlag(
              nodes,
              strings.markPreferred,
              (node) =>
                  widget.api.setNodePreferred(node.uid, true, id: node.id),
            )
          : null,
      _NodeCommand.disable: selected
          ? () => _setBatchFlag(
              nodes,
              strings.bulkDisable,
              (node) => widget.api.setNodeEnabled(node.uid, false, id: node.id),
            )
          : null,
      _NodeCommand.delete: batch
          ? () => _confirmDelete(nodes, selection, api)
          : null,
      _NodeCommand.enable: selected
          ? () => _setBatchFlag(
              nodes,
              strings.batchEnable,
              (node) => widget.api.setNodeEnabled(node.uid, true, id: node.id),
            )
          : null,
    };
  }

  Future<void> _sync() => _change(
    working: strings.submitingSubscriptionSync,
    failure: strings.canNotSubmitSubscriptionSyncTry,
    request: (_) async {
      await widget.api.syncSubscriptions();
      return (
        message: strings.externalSubscriptionSyncRequested,
        isError: false,
      );
    },
  );

  Future<void> _setBatchFlag(
    List<DesktopNode> nodes,
    String action,
    Future<void> Function(DesktopNode) write,
  ) => _batch(nodes, action, (isCurrent) async {
    var success = 0;
    for (final node in nodes) {
      if (!isCurrent() || !_listActive) break;
      try {
        await write(node);
        success++;
      } catch (_) {
        // Continue with the remaining explicitly selected nodes.
      }
    }
    return (success: success, failed: nodes.length - success);
  });

  Future<void> _batch(
    List<DesktopNode> nodes,
    String label,
    Future<NodeBatchResult> Function(bool Function() isCurrent) request, {
    bool refreshFacets = false,
  }) => _change(
    targets: nodes,
    working: strings.iMWorkingOn(label.toString()),
    failure: strings.couldNotFinishRefreshReconciliationResults(
      label.toString(),
    ),
    refreshFacets: refreshFacets,
    request: (isCurrent) async {
      final result = await request(isCurrent);
      return (
        message: strings.successFailed(
          label.toString(),
          result.success.toString(),
          result.failed.toString(),
        ),
        isError: result.failed > 0 || result.success == 0,
      );
    },
  );

  Future<void> _rename(
    List<DesktopNode> nodes,
    NodeSelection selection,
    LibraryNodeActions api,
  ) async {
    final draft = await _dialogs.show<_RenameDraft>(
      context,
      (_) => _NodeRenameDialog(names: nodes.map(_nodeName).toList()),
      dismissible: true,
    );
    if (!mounted || draft == null || widget.optionsApi?.nodeActions != api) {
      return;
    }
    await _batch(
      nodes,
      strings.changeName,
      (isCurrent) => api.rename(
        selection,
        draft.mode,
        text: draft.text,
        replacement: draft.replacement,
        isCurrent: () => isCurrent() && _listActive,
      ),
    );
  }

  void _deleteNode(DesktopNode node) {
    final api = widget.optionsApi?.nodeActions;
    if (api == null || !_canChange || !_canDeleteNode(node)) return;
    final selection = node.id != null
        ? NodeSelection.ids([node.id!])
        : NodeSelection.uids([node.uid]);
    unawaited(
      _confirmDelete([node], selection, api, singleName: _nodeName(node)),
    );
  }

  Future<void> _confirmDelete(
    List<DesktopNode> nodes,
    NodeSelection selection,
    LibraryNodeActions api, {
    String? singleName,
  }) async {
    final confirmed = await _dialogs.show<bool>(
      context,
      (_) => _NodeDeleteDialog(count: nodes.length, singleName: singleName),
    );
    if (!mounted ||
        confirmed != true ||
        widget.optionsApi?.nodeActions != api) {
      return;
    }
    await _batch(
      nodes,
      singleName == null ? strings.batchRemove : strings.delete,
      (_) => api.delete(selection),
      refreshFacets: true,
    );
  }

  void _openNode(DesktopNode node, _NodeView view) {
    if (!_listActive) return;
    final api = widget.optionsApi?.nodeInspections;
    unawaited(
      _dialogs.show<void>(
        context,
        (_) => switch (view) {
          _NodeView.details => _NodeDetailsDialog(
            node: node,
            api: api,
            onPreferred: _canChange ? () => _setPreferred(node) : null,
          ),
          _NodeView.trace => SourceNodeTrace(
            name: _nodeName(node),
            uid: node.uid,
            host: node is LibraryNode ? node.traceHost : '',
            api: api,
            events: widget.realtimeEvents,
            ready: widget.realtimeReady,
          ),
          _NodeView.exit => SourceNodeExit(
            name: _nodeName(node),
            uid: node.uid,
            api: api,
          ),
        },
        dismissible: true,
      ),
    );
  }

  void _shareNodes(List<ShareTarget> targets, NodeInspectionsApi api) {
    if (!_listActive || !_canChange) return;
    unawaited(
      _dialogs.show<void>(
        context,
        (_) => SourceNodeShares(targets: targets, api: api),
        dismissible: true,
      ),
    );
  }
}

class _NodeActionBar extends StatelessWidget {
  const _NodeActionBar({
    required this.total,
    required this.status,
    required this.actions,
  });

  final int total;
  final String? status;
  final Map<_NodeCommand, VoidCallback?> actions;

  String _tooltip(_NodeCommand action) => switch (action) {
    _NodeCommand.probe => strings.selectSpeedAfterNodeYouCan,
    _NodeCommand.share => strings.shareLinksWithLinksSendThem,
    _ => action.label,
  };

  Widget _label(_NodeCommand action, {TextStyle? style}) => Row(
    mainAxisSize: MainAxisSize.min,
    spacing: 6,
    children: [
      Icon(action.icon, size: 14),
      Flexible(
        child: Text(
          action.label,
          style: style,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context);
    final mobile = SystemVpnScope.maybeOf(context) != null;
    final scale = MediaQuery.textScalerOf(context);
    const size = AckwrapButtonSize.action;
    final english = desktopLocale.languageCode == 'en';
    final style = ackwrapButtonStyle(
      context,
      size: size,
    ).textStyle?.resolve({});
    final widths = {
      for (final action in actions.keys)
        action: english
            ? TextPainter.computeWidth(
                    text: TextSpan(text: action.label, style: style),
                    textDirection: Directionality.of(context),
                    textScaler: scale,
                  ).ceilToDouble() +
                  2 * size.inset +
                  20 // icon and gap
            : scale.scale(action.width),
    };
    final toolbarWidth = widths.values.fold<double>(0, (sum, w) => sum + w + 8);
    final menuWidth = english
        ? widths.values.fold<double>(0, math.max) + 16
        : scale.scale(142).clamp(142.0, 280.0);
    final title = Semantics(
      header: true,
      child: Text(
        strings.listOfNodes(total.toString()),
        style: theme.textTheme.titleSmall,
      ),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final inline =
            constraints.maxWidth >= toolbarWidth + scale.scale(292) + 12;
        return Row(
          spacing: 12,
          children: [
            Expanded(
              child: mobile && status == null
                  ? title
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        title,
                        Text(
                          status ??
                              strings.managesPostSubscriptionNodesAndControls,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: t.secondary,
                            height: 4 / 3,
                          ),
                        ),
                      ],
                    ),
            ),
            if (inline)
              Row(
                spacing: 8,
                children: [
                  for (final entry in actions.entries)
                    Tooltip(
                      message: _tooltip(entry.key),
                      excludeFromSemantics: true,
                      child: Opacity(
                        opacity: !t.dark && entry.value == null ? .5 : 1,
                        child: OutlinedButton(
                          style:
                              ackwrapButtonStyle(
                                context,
                                variant: entry.key.variant,
                                size: AckwrapButtonSize.action,
                              ).copyWith(
                                fixedSize: WidgetStatePropertyAll(
                                  Size(widths[entry.key]!, t.controlHeight(32)),
                                ),
                              ),
                          onPressed: entry.value,
                          child: _label(entry.key),
                        ),
                      ),
                    ),
                ],
              )
            else
              PopupMenuButton<_NodeCommand>(
                tooltip: strings.expandNodeOperations,
                requestFocus: true,
                padding: EdgeInsets.zero,
                icon: const Icon(Icons.more_horiz, size: 16),
                style:
                    ackwrapButtonStyle(
                      context,
                      size: AckwrapButtonSize.action,
                    ).copyWith(
                      minimumSize: WidgetStatePropertyAll(
                        Size.square(t.controlHeight(32)),
                      ),
                      padding: const WidgetStatePropertyAll(EdgeInsets.zero),
                    ),
                color: t.elevated,
                surfaceTintColor: Colors.transparent,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(t.radiusLarge),
                  side: BorderSide(color: t.border),
                ),
                menuPadding: const EdgeInsets.all(8),
                position: PopupMenuPosition.under,
                offset: const Offset(0, 8),
                constraints: BoxConstraints.tightFor(width: menuWidth),
                onSelected: (action) => actions[action]?.call(),
                itemBuilder: (_) => [
                  for (final entry in actions.entries)
                    PopupMenuItem(
                      value: entry.key,
                      enabled: entry.value != null,
                      height: t.controlHeight(40),
                      padding: EdgeInsets.zero,
                      child: Tooltip(
                        message: _tooltip(entry.key),
                        excludeFromSemantics: true,
                        child: Container(
                          height: t.controlHeight(32),
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          decoration: BoxDecoration(
                            color: entry.value == null
                                ? t.buttonFill.withValues(alpha: .5)
                                : entry.key.variant ==
                                      AckwrapButtonVariant.dangerAction
                                ? t.errorWash
                                : t.buttonFill,
                            borderRadius: BorderRadius.circular(t.radiusButton),
                          ),
                          child: Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: _label(
                              entry.key,
                              style: english ? style : null,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
          ],
        );
      },
    );
  }
}
