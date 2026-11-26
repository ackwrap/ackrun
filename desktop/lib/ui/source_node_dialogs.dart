part of 'source_nodes.dart';

ButtonStyle _nodeDialogButton(BuildContext context, {double width = 52}) =>
    ackwrapButtonStyle(context, size: AckwrapButtonSize.action).copyWith(
      minimumSize: WidgetStatePropertyAll(
        Size(width, AckwrapTokens.of(context).controlHeight(32)),
      ),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      ),
    );

class _NodeViewDialog extends StatelessWidget {
  const _NodeViewDialog({required this.node, required this.view});

  final DesktopNode node;
  final _NodeView view;

  @override
  Widget build(BuildContext context) => switch (view) {
    _NodeView.details => _detail(context),
    _NodeView.trace => _trace(context),
    _NodeView.exit => _exit(context),
  };

  Widget _detail(BuildContext context) {
    final theme = Theme.of(context);
    final t = AckwrapTokens.of(context);
    return AckwrapDialog(
      panelKey: const ValueKey('node-detail-dialog'),
      size: AckwrapDialogSize.large,
      focusClose: true,
      title: const Text('节点详情'),
      headerActions: [
        Tooltip(
          message: '分享链接含连接凭据，请在 WebUI 使用。',
          child: OutlinedButton(
            style: _nodeDialogButton(context, width: 97),
            onPressed: null,
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 6,
              children: [Icon(Icons.share_outlined, size: 13), Text('分享链接')],
            ),
          ),
        ),
      ],
      reserveScrollbarSpace: true,
      content: DefaultTextStyle.merge(
        style: theme.textTheme.bodyMedium,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('名称：${_nodeName(node)}'),
            const SizedBox(height: 12),
            AckwrapFormColumns(
              columns: 2,
              minViewportWidth: 768,
              children: [
                Text('UID：${_shortUid(node)}'),
                const Text('地址：已隐藏'),
                Text('协议：${_nodeProtocol(node)}'),
                Text('订阅：${_nodeSource(node)}'),
              ],
            ),
            const SizedBox(height: 16),
            DecoratedBox(
              decoration: BoxDecoration(
                color: t.base,
                borderRadius: BorderRadius.circular(t.radiusMedium),
              ),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: DefaultTextStyle.merge(
                  style: theme.textTheme.bodySmall?.copyWith(height: 4 / 3),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('配置摘要'),
                      Text('状态：${_nodeStatus(node)}'),
                      Text(
                        '启用：${node.enabled ? '是' : '否'}　首选：${node.preferred ? '是' : '否'}',
                      ),
                      Text('更新：${_nodeUpdated(node)}'),
                      Text(
                        '完整配置含连接信息，桌面端不显示。',
                        style: TextStyle(color: t.secondary),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _trace(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final scale = MediaQuery.textScalerOf(context);
    return AckwrapDialog(
      panelKey: const ValueKey('node-trace-dialog'),
      width: 1540,
      focusClose: true,
      title: Text(
        '路由追踪 · ${_nodeName(node)}',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      content: Column(
        spacing: 12,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LayoutBuilder(
            builder: (context, constraints) => AckwrapFormColumns(
              columns: constraints.maxWidth >= scale.scale(780) ? 4 : 2,
              minViewportWidth: 0,
              minColumnWidth: 130,
              children: [
                for (final (label, value) in const [
                  ('目标', '已隐藏'),
                  ('协议', 'ICMP'),
                  ('状态', '未启用'),
                  ('耗时', '--'),
                ])
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: t.base,
                      borderRadius: BorderRadius.circular(t.radiusLarge),
                      border: Border.all(color: t.line),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(13),
                      child: AckwrapTableField(
                        label,
                        Text(
                          value,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          DecoratedBox(
            decoration: BoxDecoration(
              color: t.base,
              borderRadius: BorderRadius.circular(t.radiusLarge),
              border: Border.all(color: t.line),
            ),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: OverflowBar(
                alignment: MainAxisAlignment.spaceBetween,
                spacing: 8,
                overflowSpacing: 8,
                children: [
                  const Text('路由追踪未启用'),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      const Text('Geo API'),
                      SizedBox(
                        width: scale.scale(151).clamp(151.0, 220.0),
                        child: const AckwrapSelect<String>(
                          label: 'Geo API',
                          showLabel: false,
                          value: 'off',
                          items: [
                            DropdownMenuItem(
                              value: 'off',
                              child: Text('关闭 Geo 查询'),
                            ),
                          ],
                          onChanged: null,
                        ),
                      ),
                      OutlinedButton(
                        style: _nodeDialogButton(context, width: 101),
                        onPressed: null,
                        child: const Text('开始追踪'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const AckwrapNotice(message: '桌面端不执行外部路由追踪。需要追踪时请使用 WebUI。'),
          ClipRRect(
            borderRadius: BorderRadius.circular(t.radiusLarge),
            child: ColoredBox(
              color: t.card,
              child: const AckwrapTable(
                columns: [
                  ('跳', 64),
                  ('IP', 240),
                  ('ASN / 线路', 360),
                  ('地区', 240),
                  ('反向 DNS', 330),
                  ('RTT', 150),
                ],
                minimumWidth: 1384,
                cardViewportWidth: 640,
                cellInset: 12,
                shrinkWrap: true,
                rowCount: 0,
                cells: _emptyCells,
                compactRow: _emptyRow,
                empty: Padding(
                  padding: EdgeInsets.symmetric(vertical: 48),
                  child: Center(child: Text('没有追踪结果')),
                ),
              ),
            ),
          ),
          Text(
            '路由追踪可用于查看 Ackwrap 主机到节点服务器的路径。\n'
            '桌面端不会发送 ICMP 请求，也不会向第三方 Geo API 提交 IP。',
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: t.tertiary),
          ),
        ],
      ),
    );
  }

  Widget _exit(BuildContext context) => AckwrapDialog(
    panelKey: const ValueKey('node-exit-dialog'),
    size: AckwrapDialogSize.large,
    focusClose: true,
    title: Text(
      '出口 IP · ${_nodeName(node)}',
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    ),
    content: Container(
      constraints: const BoxConstraints(minHeight: 126),
      decoration: BoxDecoration(
        color: AckwrapTokens.of(context).inset,
        border: Border.all(color: AckwrapTokens.of(context).border),
        borderRadius: BorderRadius.circular(
          AckwrapTokens.of(context).radiusLarge,
        ),
      ),
      padding: const EdgeInsets.all(16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: 12,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            spacing: 12,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(Icons.info_outline, size: 18),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 4,
                  children: [
                    Text(
                      '出口 IP 检测未启用',
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    const Text('桌面端不会通过节点向外部服务查询出口 IP。'),
                  ],
                ),
              ),
            ],
          ),
          OutlinedButton.icon(
            style: _nodeDialogButton(context, width: 97),
            onPressed: null,
            icon: const Icon(Icons.refresh, size: 13),
            label: const Text('重新检测'),
          ),
        ],
      ),
    ),
    actions: [
      OutlinedButton(
        style: _nodeDialogButton(context),
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('关闭'),
      ),
    ],
  );

  static List<Widget> _emptyCells(BuildContext _, int _) => [];
  static Widget _emptyRow(BuildContext _, int _) => const SizedBox.shrink();
}

typedef _RenameDraft = ({NodeRenameMode mode, String text, String replacement});

class _NodeRenameDialog extends StatefulWidget {
  const _NodeRenameDialog({required this.names});

  final List<String> names;

  @override
  State<_NodeRenameDialog> createState() => _NodeRenameDialogState();
}

class _NodeRenameDialogState extends State<_NodeRenameDialog> {
  final _form = GlobalKey<FormState>();
  final _text = TextEditingController();
  final _replacement = TextEditingController();
  var _mode = NodeRenameMode.prefix;

  @override
  void dispose() {
    _text.dispose();
    _replacement.dispose();
    super.dispose();
  }

  void _save() {
    if (!_form.currentState!.validate()) return;
    Navigator.of(context).pop<_RenameDraft>((
      mode: _mode,
      text: _text.text,
      replacement: _replacement.text,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final byLine = _mode == NodeRenameMode.lines;
    final replacement = _mode == NodeRenameMode.replace;
    final text = TextFormField(
      key: const ValueKey('node-rename-text'),
      controller: _text,
      minLines: byLine ? 8 : 1,
      maxLines: byLine ? 8 : 1,
      autocorrect: false,
      enableIMEPersonalizedLearning: false,
      decoration: InputDecoration(hintText: replacement ? '查找文本' : _mode.label),
      validator: (value) {
        final input = value?.trim() ?? '';
        if (input.isEmpty) return '请输入修改内容。';
        if (byLine) {
          final names = input.split(RegExp(r'\r?\n'));
          if (names.length != widget.names.length ||
              names.any((name) => name.trim().isEmpty)) {
            return '请为每个所选节点输入一行名称。';
          }
        }
        return null;
      },
    );
    return AckwrapDialog(
      panelKey: const ValueKey('node-rename-dialog'),
      title: Text('批量修改名称 (${widget.names.length})'),
      focusClose: true,
      reserveScrollbarSpace: true,
      content: Form(
        key: _form,
        child: Column(
          spacing: 12,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AckwrapSelect<NodeRenameMode>(
              fieldKey: const ValueKey('node-rename-mode'),
              label: '改名方式',
              showLabel: false,
              value: _mode,
              items: [
                for (final mode in NodeRenameMode.values)
                  DropdownMenuItem(value: mode, child: Text(mode.label)),
              ],
              onChanged: (mode) {
                if (mode == null || mode == _mode) return;
                setState(() {
                  _mode = mode;
                  _text.text = mode == NodeRenameMode.lines
                      ? widget.names.join('\n')
                      : '';
                  _replacement.clear();
                });
              },
            ),
            if (replacement)
              AckwrapFormColumns(
                columns: 2,
                minViewportWidth: 768,
                children: [
                  text,
                  TextFormField(
                    controller: _replacement,
                    autocorrect: false,
                    enableIMEPersonalizedLearning: false,
                    decoration: const InputDecoration(hintText: '替换为'),
                  ),
                ],
              )
            else
              text,
          ],
        ),
      ),
      actions: [
        OutlinedButton(
          style: _nodeDialogButton(context),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        OutlinedButton(
          style: _nodeDialogButton(context),
          onPressed: _save,
          child: const Text('保存'),
        ),
      ],
    );
  }
}

class _NodeDeleteDialog extends StatelessWidget {
  const _NodeDeleteDialog({required this.count});
  final int count;

  @override
  Widget build(BuildContext context) => AckwrapDialog(
    size: AckwrapDialogSize.small,
    closable: false,
    title: const Text('批量删除节点'),
    content: Text('确定删除所选的 $count 个节点？同一 UID 的所有条目都会受影响，且无法撤销。订阅节点建议禁用。'),
    actions: [
      OutlinedButton(
        autofocus: true,
        style: _nodeDialogButton(context),
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('取消'),
      ),
      FilledButton(
        style: ackwrapButtonStyle(
          context,
          variant: AckwrapButtonVariant.danger,
        ),
        onPressed: () => Navigator.of(context).pop(true),
        child: const Text('删除'),
      ),
    ],
  );
}
