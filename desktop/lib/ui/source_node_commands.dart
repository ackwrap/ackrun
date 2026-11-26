part of 'source_nodes.dart';

enum _NodeCommand {
  probe('节点测速', Icons.bolt_outlined, 98),
  sync('同步外部订阅', Icons.refresh, 124),
  share('批量分享', Icons.share_outlined, 98),
  emoji('添加 emoji', Icons.sentiment_satisfied_alt, 107),
  rename('修改名称', Icons.edit_outlined, 98),
  preferred('管理首选', Icons.label_outline, 98),
  disable('批量禁用', Icons.power_off_outlined, 98),
  delete(
    '批量删除',
    Icons.delete_outline,
    98,
    variant: AckwrapButtonVariant.dangerAction,
  ),
  enable('批量启用', Icons.power_settings_new, 98);

  const _NodeCommand(
    this.label,
    this.icon,
    this.width, {
    this.variant = AckwrapButtonVariant.secondary,
  });
  final String label;
  final IconData icon;
  final double width;
  final AckwrapButtonVariant variant;
}

extension _NodeCommands on _SourceNodesState {
  List<DesktopNode> get _targets {
    final seen = <String>{};
    return [
      for (final node in _page?.items ?? const <DesktopNode>[])
        if (_selected.contains(node.uid) && seen.add(node.uid)) node,
    ];
  }

  bool get _canSelect => _canChange && (_page?.items.isNotEmpty ?? false);

  bool? get _pageSelection {
    final uids = _page?.items.map((node) => node.uid).toSet();
    if (uids == null || uids.isEmpty || _selected.isEmpty) return false;
    return _selected.containsAll(uids) ? true : null;
  }

  void _togglePage() {
    if (!_canSelect) return;
    final clear = _pageSelection == true;
    _changeSelection(() {
      _selected.clear();
      if (!clear) _selected.addAll(_page!.items.map((node) => node.uid));
    });
  }

  void _toggleNode(DesktopNode node) {
    if (!_canSelect || !_page!.items.contains(node)) return;
    _changeSelection(() {
      if (!_selected.remove(node.uid)) _selected.add(node.uid);
    });
  }

  Map<_NodeCommand, VoidCallback?> get _commands {
    final nodes = _targets;
    final selected = _canChange && nodes.isNotEmpty;
    final api = widget.optionsApi?.nodeActions;
    final inspections = widget.optionsApi?.nodeInspections;
    final shareTargets = [
      for (final node in _page?.items ?? const <DesktopNode>[])
        if (_selected.contains(node.uid) &&
            node is LibraryNode &&
            node.id != null)
          (id: node.id!, name: _nodeName(node)),
    ];
    final batch =
        selected &&
        api != null &&
        nodes.every((node) => LibraryNodeActions.supportsUid(node.uid));
    final uids = [for (final node in nodes) node.uid];
    return {
      _NodeCommand.probe: selected ? () => _probe(nodes) : null,
      _NodeCommand.sync: _canChange ? _sync : null,
      _NodeCommand.share:
          selected && inspections != null && shareTargets.isNotEmpty
          ? () => _shareNodes(shareTargets, inspections)
          : null,
      _NodeCommand.emoji: batch
          ? () => _batch(nodes, '添加 emoji', (_) => api.addEmoji(uids))
          : null,
      _NodeCommand.rename: batch ? () => _rename(nodes, uids, api) : null,
      _NodeCommand.preferred: selected
          ? () => _setBatchFlag(
              nodes,
              '标记首选',
              (node) => widget.api.setNodePreferred(node.uid, true),
            )
          : null,
      _NodeCommand.disable: selected
          ? () => _setBatchFlag(
              nodes,
              '批量禁用',
              (node) => widget.api.setNodeEnabled(node.uid, false),
            )
          : null,
      _NodeCommand.delete: batch
          ? () => _confirmDelete(nodes, uids, api)
          : null,
      _NodeCommand.enable: selected
          ? () => _setBatchFlag(
              nodes,
              '批量启用',
              (node) => widget.api.setNodeEnabled(node.uid, true),
            )
          : null,
    };
  }

  Future<void> _sync() => _change(
    working: '正在提交订阅同步…',
    failure: '无法提交订阅同步，请稍后重试。',
    request: (_) async {
      await widget.api.syncSubscriptions();
      return (message: '已提交外部订阅同步，可在订阅管理查看进度。', isError: false);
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
    working: '正在$label…',
    failure: '无法完成$label，请刷新后核对结果。',
    refreshFacets: refreshFacets,
    request: (isCurrent) async {
      final result = await request(isCurrent);
      return (
        message: '$label：成功 ${result.success}，失败 ${result.failed}。',
        isError: result.failed > 0 || result.success == 0,
      );
    },
  );

  Future<void> _rename(
    List<DesktopNode> nodes,
    List<String> uids,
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
      '修改名称',
      (isCurrent) => api.rename(
        uids,
        draft.mode,
        text: draft.text,
        replacement: draft.replacement,
        isCurrent: () => isCurrent() && _listActive,
      ),
    );
  }

  Future<void> _confirmDelete(
    List<DesktopNode> nodes,
    List<String> uids,
    LibraryNodeActions api,
  ) async {
    final confirmed = await _dialogs.show<bool>(
      context,
      (_) => _NodeDeleteDialog(count: nodes.length),
    );
    if (!mounted ||
        confirmed != true ||
        widget.optionsApi?.nodeActions != api) {
      return;
    }
    await _batch(nodes, '批量删除', (_) => api.delete(uids), refreshFacets: true);
  }

  void _openNode(DesktopNode node, _NodeView view) {
    if (!_listActive) return;
    final api = widget.optionsApi?.nodeInspections;
    unawaited(
      _dialogs.show<void>(
        context,
        (_) => switch (view) {
          _NodeView.details => _NodeDetailsDialog(node: node, api: api),
          _NodeView.trace => SourceNodeTrace(
            name: _nodeName(node),
            uid: node.uid,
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
    _NodeCommand.probe => '选择节点后测速；也可单独点击每行的延迟。',
    _NodeCommand.share => '分享链接含连接凭据，请仅发送给可信任的人。',
    _ => action.label,
  };

  Widget _label(_NodeCommand action) => Row(
    mainAxisSize: MainAxisSize.min,
    spacing: 6,
    children: [
      Icon(action.icon, size: 14),
      Flexible(
        child: Text(action.label, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context);
    final scale = MediaQuery.textScalerOf(context);
    final toolbarWidth = actions.keys.fold<double>(
      0,
      (sum, action) => sum + scale.scale(action.width) + 8,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final inline =
            constraints.maxWidth >= toolbarWidth + scale.scale(292) + 12;
        return Row(
          spacing: 12,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Semantics(
                    header: true,
                    child: Text(
                      '节点列表 ($total)',
                      style: theme.textTheme.titleSmall,
                    ),
                  ),
                  Text(
                    status ?? '管理订阅解析后的节点，控制是否参与后续配置生成。',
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
                                  Size(
                                    scale.scale(entry.key.width),
                                    t.controlHeight(32),
                                  ),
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
                tooltip: '展开节点操作',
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
                constraints: BoxConstraints.tightFor(
                  width: scale.scale(142).clamp(142.0, 280.0),
                ),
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
                            child: _label(entry.key),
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
