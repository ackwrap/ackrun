import 'dart:async';

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';

import '../source_filter_rules_api.dart';
import 'source_filter_rule_dialog.dart';
import 'source_widgets.dart';

class SourceFilterRules extends StatefulWidget {
  const SourceFilterRules({
    super.key,
    required this.api,
    required this.active,
    required this.refreshRevision,
  });

  final SourceFilterRulesApi api;
  final bool active;
  final int refreshRevision;

  @override
  State<SourceFilterRules> createState() => _SourceFilterRulesState();
}

class _SourceFilterRulesState extends State<SourceFilterRules> {
  final _dialogs = SourceDialogScope();
  List<SourceFilterRule> _rules = const [];
  int _readVersion = 0;
  bool _loading = true;
  bool _failed = false;
  bool _busy = false;

  bool get _canWrite => widget.active && !_loading && !_failed && !_busy;

  @override
  void initState() {
    super.initState();
    if (widget.active) unawaited(_load());
  }

  @override
  void didUpdateWidget(SourceFilterRules oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active &&
        (!oldWidget.active ||
            oldWidget.refreshRevision != widget.refreshRevision)) {
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    _dialogs.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final version = ++_readVersion;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final rules = await widget.api.list();
      if (mounted && version == _readVersion) {
        setState(() {
          _rules = rules;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted && version == _readVersion) {
        setState(() {
          _loading = false;
          _failed = true;
        });
      }
    }
  }

  Future<void> _edit([SourceFilterRule? rule]) async {
    if (!_canWrite) return;
    setState(() => _busy = true);
    try {
      final saved = await _dialogs.show<bool>(
        context,
        (_) => SourceFilterRuleDialog(
          rule: rule,
          onSave: (draft) {
            if (!mounted || !widget.active) {
              throw StateError('来源页面已切换。');
            }
            return widget.api.save(
              id: rule?.id,
              name: draft.name,
              target: draft.target,
              pattern: draft.pattern,
              enabled: draft.enabled,
            );
          },
        ),
        dismissible: true,
      );
      if (!mounted || saved != true) return;
      AckwrapToastHost.show(
        context,
        rule == null ? '过滤规则已添加。' : '过滤规则已更新。',
        kind: AckwrapToastKind.success,
      );
      if (widget.active) await _load();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _change({
    required String success,
    required Future<void> Function() request,
  }) async {
    if (!_canWrite) return;
    setState(() => _busy = true);
    try {
      await request();
      if (!mounted) return;
      AckwrapToastHost.show(context, success, kind: AckwrapToastKind.success);
      if (widget.active) await _load();
    } catch (_) {
      if (mounted) {
        AckwrapToastHost.show(
          context,
          '无法更新过滤规则，请刷新后重试。',
          kind: AckwrapToastKind.error,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete(SourceFilterRule rule) async {
    if (!_canWrite || _dialogs.isOpen) return;
    final confirmed = await _dialogs.show<bool>(
      context,
      (context) => AckwrapDialog(
        size: AckwrapDialogSize.small,
        title: const Text('删除过滤规则'),
        content: Text('确定删除「${sourceLabel(rule.name, '此规则')}」？'),
        actions: [
          OutlinedButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            style: ackwrapButtonStyle(
              context,
              variant: AckwrapButtonVariant.danger,
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('确认删除'),
          ),
        ],
      ),
    );
    if (mounted && confirmed == true && _rules.contains(rule)) {
      await _change(
        success: '过滤规则已删除。',
        request: () => widget.api.delete(rule.id),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context);
    final narrow = MediaQuery.sizeOf(context).width < 640;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(21),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 16,
          children: [
            Row(
              spacing: 12,
              children: [
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text('节点过滤规则', style: theme.textTheme.titleSmall),
                  ),
                ),
                OutlinedButton.icon(
                  style:
                      ackwrapButtonStyle(
                        context,
                        size: AckwrapButtonSize.action,
                      ).copyWith(
                        minimumSize: WidgetStatePropertyAll(
                          Size(99, t.controlHeight(32)),
                        ),
                      ),
                  onPressed: _canWrite ? _edit : null,
                  icon: const Icon(Icons.add, size: 15),
                  label: const Text('添加规则'),
                ),
              ],
            ),
            if (_failed)
              AckwrapNotice(
                message: '无法读取节点过滤规则。',
                isError: true,
                actionLabel: '重试',
                onAction: _load,
              ),
            if (!_failed || _rules.isNotEmpty)
              AckwrapTable(
                columns: const [
                  ('名称', 2),
                  ('目标字段', 3),
                  ('正则', 2),
                  ('状态', 2),
                  ('操作', 2),
                ],
                rowCount: _rules.length,
                minimumWidth: 680,
                cardViewportWidth: 640,
                cellInset: 12,
                shrinkWrap: true,
                rowKey: (i) => ValueKey(_rules[i].id),
                cells: (context, i) => _row(_rules[i]).cells(context),
                compactRow: (_, i) => _row(_rules[i]),
                empty: Padding(
                  padding: EdgeInsets.symmetric(vertical: narrow ? 24 : 40),
                  child: Center(child: Text(_loading ? '正在读取过滤规则…' : '暂无过滤规则')),
                ),
              ),
          ],
        ),
      ),
    );
  }

  _FilterRuleRow _row(SourceFilterRule rule) => _FilterRuleRow(
    key: ValueKey(rule.id),
    title: sourceLabel(rule.name, '未命名规则'),
    rule: rule,
    onEdit: _canWrite ? () => _edit(rule) : null,
    onDelete: _canWrite ? () => _delete(rule) : null,
    onToggle: _canWrite
        ? () => _change(
            success: rule.enabled ? '过滤规则已停用。' : '过滤规则已启用。',
            request: () => widget.api.setEnabled(rule.id, !rule.enabled),
          )
        : null,
  );
}

class _FilterRuleRow extends StatelessWidget {
  const _FilterRuleRow({
    super.key,
    required this.title,
    required this.rule,
    required this.onToggle,
    required this.onEdit,
    required this.onDelete,
  });

  final String title;
  final SourceFilterRule rule;
  final VoidCallback? onToggle, onEdit, onDelete;

  Widget _button(BuildContext context, String label, VoidCallback? onPressed) =>
      OutlinedButton(
        style: ackwrapButtonStyle(context, size: AckwrapButtonSize.table),
        onPressed: onPressed,
        child: Text(label),
      );

  Widget _status(BuildContext context) => Align(
    alignment: AlignmentDirectional.centerStart,
    child: _button(context, rule.enabled ? '启用' : '停用', onToggle),
  );

  List<Widget> _actions(BuildContext context) => [
    _button(context, '编辑', onEdit),
    _button(context, '删除', onDelete),
  ];

  List<Widget> cells(BuildContext context) => [
    AckwrapTableText(title),
    Text(rule.target.label),
    const Text('已隐藏'),
    _status(context),
    Wrap(spacing: 8, runSpacing: 8, children: _actions(context)),
  ];

  @override
  Widget build(BuildContext context) => AckwrapTableCard(
    title: title,
    fields: [
      AckwrapTableField('目标字段', Text(rule.target.label)),
      const AckwrapTableField('正则', Text('已隐藏')),
      AckwrapTableField('状态', _status(context)),
    ],
    actions: _actions(context),
  );
}
