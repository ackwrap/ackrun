import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';

import '../source_filter_rules_api.dart';
import 'source_widgets.dart';

typedef SourceFilterDraft = ({
  String name,
  SourceFilterTarget target,
  String? pattern,
  bool enabled,
});

class SourceFilterRuleDialog extends StatefulWidget {
  const SourceFilterRuleDialog({super.key, this.rule, required this.onSave});

  final SourceFilterRule? rule;
  final Future<void> Function(SourceFilterDraft) onSave;

  @override
  State<SourceFilterRuleDialog> createState() => _SourceFilterRuleDialogState();
}

class _SourceFilterRuleDialogState extends State<SourceFilterRuleDialog> {
  final _form = GlobalKey<FormState>();
  final _pattern = TextEditingController();
  late final _name = TextEditingController(
    text: sourceLabel(widget.rule?.name ?? '', ''),
  );
  late var _target = widget.rule?.target ?? SourceFilterTarget.name;
  late var _enabled = widget.rule?.enabled ?? true;
  bool _saving = false;
  bool _failed = false;

  bool get _preservePattern => widget.rule?.target == _target;

  @override
  void dispose() {
    _name.dispose();
    _pattern.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving || !_form.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _failed = false;
    });
    final pattern = _pattern.text.trim();
    try {
      await widget.onSave((
        name: _name.text.trim(),
        target: _target,
        pattern: pattern.isEmpty ? null : pattern,
        enabled: _enabled,
      ));
      if (mounted) Navigator.of(context).pop(true);
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _failed = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: AckwrapDialog(
      title: Text(widget.rule == null ? '添加过滤规则' : '编辑过滤规则'),
      closable: !_saving,
      focusClose: true,
      content: Form(
        key: _form,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 16,
          children: [
            AckwrapField(
              label: '规则名称',
              child: TextFormField(
                key: const ValueKey('source-filter-name'),
                controller: _name,
                enabled: !_saving,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(hintText: '规则名称'),
                validator: (value) =>
                    (value?.trim().isEmpty ?? true) ? '请输入规则名称。' : null,
              ),
            ),
            AckwrapSelect<SourceFilterTarget>(
              label: '目标字段',
              fieldKey: const ValueKey('source-filter-target'),
              value: _target,
              items: [
                for (final field in SourceFilterTarget.values)
                  DropdownMenuItem(value: field, child: Text(field.label)),
              ],
              onChanged: _saving
                  ? null
                  : (target) => setState(() => _target = target ?? _target),
            ),
            AckwrapField(
              label: '正则表达式',
              child: TextFormField(
                key: const ValueKey('source-filter-pattern'),
                controller: _pattern,
                enabled: !_saving,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                textInputAction: TextInputAction.done,
                onFieldSubmitted: (_) => _save(),
                decoration: InputDecoration(
                  hintText: _preservePattern ? '已隐藏，留空保留原表达式' : 'Go 正则表达式',
                ),
                validator: (value) =>
                    !_preservePattern && (value?.trim().isEmpty ?? true)
                    ? '请输入正则表达式。'
                    : null,
              ),
            ),
            AckwrapCheckbox(
              label: '启用',
              value: _enabled,
              onChanged: _saving
                  ? null
                  : (value) => setState(() => _enabled = value),
            ),
            if (_failed)
              const AckwrapNotice(
                message: '无法保存过滤规则。请检查 Go 正则语法或刷新后重试。',
                isError: true,
              ),
          ],
        ),
      ),
      actions: [
        OutlinedButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        OutlinedButton(
          onPressed: _saving ? null : _save,
          child: Text(
            _saving
                ? '保存中…'
                : widget.rule == null
                ? '导入规则'
                : '保存',
          ),
        ),
      ],
    ),
  );
}
