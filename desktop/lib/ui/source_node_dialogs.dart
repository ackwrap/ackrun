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

class _NodeDetailsDialog extends StatefulWidget {
  const _NodeDetailsDialog({required this.node, required this.api});

  final DesktopNode node;
  final NodeInspectionsApi? api;

  @override
  State<_NodeDetailsDialog> createState() => _NodeDetailsDialogState();
}

class _NodeDetailsDialogState extends State<_NodeDetailsDialog> {
  bool _copying = false;

  Future<void> _copy(NodeInspectionsApi api, int id) async {
    if (_copying || ModalRoute.of(context)?.isCurrent != true) return;
    setState(() => _copying = true);
    try {
      final link = await api.share(id);
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      await Clipboard.setData(ClipboardData(text: link));
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      AckwrapToastHost.show(
        context,
        '分享链接已复制，请仅发送给可信任的人。',
        kind: AckwrapToastKind.success,
      );
    } catch (_) {
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        AckwrapToastHost.show(
          context,
          '无法复制节点分享链接。',
          kind: AckwrapToastKind.error,
        );
      }
    } finally {
      if (mounted) setState(() => _copying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final node = widget.node;
    final api = widget.api;
    final id = node is LibraryNode ? node.id : null;
    final canShare = id != null && api != null;
    final theme = Theme.of(context);
    final t = AckwrapTokens.of(context);
    return AckwrapDialog(
      panelKey: const ValueKey('node-detail-dialog'),
      size: AckwrapDialogSize.large,
      focusClose: !canShare,
      title: const Text('节点详情'),
      headerActions: [
        Tooltip(
          message: '复制含连接凭据的分享链接，请仅发送给可信任的人。',
          child: OutlinedButton(
            style: _nodeDialogButton(context, width: 97),
            autofocus: canShare,
            onPressed: canShare && !_copying ? () => _copy(api, id) : null,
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
            AckwrapFlagText('名称：${_nodeName(node)}'),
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
