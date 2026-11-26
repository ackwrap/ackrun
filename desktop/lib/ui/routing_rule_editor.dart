part of 'routing_page.dart';

class _RuleEditor extends StatefulWidget {
  const _RuleEditor({required this.existing, required this.onSave});

  final DesktopRouteRule? existing;
  final Future<String?> Function(RouteRuleDraft) onSave;

  @override
  State<_RuleEditor> createState() => _RuleEditorState();
}

class _RuleEditorState extends State<_RuleEditor> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _name;
  late final TextEditingController _values;
  late ManualRouteType _type;
  late ManualRouteAction _action;
  late bool _enabled, _invert;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final rule = widget.existing;
    _name = TextEditingController(text: rule?.name);
    _values = TextEditingController(text: rule?.values.join('\n'));
    _type = rule?.manualType ?? ManualRouteType.domainSuffix;
    _action = rule?.manualAction ?? ManualRouteAction.direct;
    _enabled = rule?.enabled ?? true;
    _invert = rule?.invert ?? false;
  }

  @override
  void dispose() {
    _name.dispose();
    _values.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving || !_form.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    final error = await widget.onSave(
      RouteRuleDraft(
        name: _name.text,
        type: _type,
        values: _values.text.split('\n'),
        action: _action,
        enabled: _enabled,
        invert: _invert,
      ),
    );
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    if (error == null) {
      Navigator.of(context).pop(true);
      return;
    }
    setState(() {
      _saving = false;
      _error = error;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PopScope<bool>(
      canPop: !_saving,
      child: AckwrapDialog(
        closable: !_saving,
        title: Text(widget.existing == null ? '添加路由规则' : '编辑路由规则'),
        content: SizedBox(
          width: 440,
          child: Form(
            key: _form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AckwrapField(
                  label: '规则名称',
                  child: TextFormField(
                    key: const ValueKey('routing-rule-name'),
                    controller: _name,
                    autofocus: true,
                    enabled: !_saving,
                    textInputAction: TextInputAction.next,
                    validator: RouteRuleDraft.validateName,
                    decoration: const InputDecoration(errorMaxLines: 2),
                  ),
                ),
                const SizedBox(height: 10),
                AckwrapSelect<ManualRouteType>(
                  fieldKey: const ValueKey('routing-rule-type'),
                  value: _type,
                  label: '匹配类型',
                  items: [
                    for (final item in ManualRouteType.values)
                      DropdownMenuItem(
                        value: item,
                        child: Text(_manualTypeLabel(item)),
                      ),
                  ],
                  onChanged: _saving
                      ? null
                      : (type) {
                          if (type != null) setState(() => _type = type);
                        },
                ),
                const SizedBox(height: 10),
                AckwrapSelect<ManualRouteAction>(
                  fieldKey: const ValueKey('routing-rule-action'),
                  value: _action,
                  label: '命中后动作',
                  items: [
                    for (final item in ManualRouteAction.values)
                      DropdownMenuItem(
                        value: item,
                        child: Text(_ruleActionLabel(item.wireName)),
                      ),
                  ],
                  onChanged: _saving
                      ? null
                      : (action) {
                          if (action != null) setState(() => _action = action);
                        },
                ),
                const SizedBox(height: 10),
                AckwrapField(
                  label: '匹配值',
                  child: TextFormField(
                    key: const ValueKey('routing-rule-values'),
                    controller: _values,
                    minLines: 3,
                    maxLines: 6,
                    enabled: !_saving,
                    autocorrect: false,
                    enableSuggestions: false,
                    enableIMEPersonalizedLearning: false,
                    keyboardType: TextInputType.multiline,
                    validator: (text) => RouteRuleDraft.validateValues(
                      _type,
                      (text ?? '').split('\n'),
                    ),
                    decoration: InputDecoration(
                      hintText: switch (_type) {
                        ManualRouteType.domain => 'www.example.com',
                        ManualRouteType.domainSuffix => 'example.com',
                        ManualRouteType.domainKeyword => 'example',
                        ManualRouteType.ipCidr => '192.0.2.0/24\n2001:db8::/32',
                      },
                      helperText: '每行一个值，空行和重复项会自动移除。',
                      helperMaxLines: 2,
                      errorMaxLines: 3,
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                AckwrapCheckbox(
                  key: const ValueKey('routing-rule-enabled'),
                  label: '启用规则',
                  value: _enabled,
                  onChanged: _saving
                      ? null
                      : (value) => setState(() => _enabled = value),
                ),
                AckwrapCheckbox(
                  key: const ValueKey('routing-rule-invert'),
                  label: '反向匹配',
                  value: _invert,
                  onChanged: _saving
                      ? null
                      : (value) => setState(() => _invert = value),
                ),
                Text(
                  '保存只更新草稿，不会应用到当前核心。',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                if (_error case final error?) ...[
                  const SizedBox(height: 8),
                  AckwrapNotice(message: error, isError: true),
                ],
              ],
            ),
          ),
        ),
        actions: [
          OutlinedButton(
            onPressed: _saving ? null : () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: _saving ? null : _save,
            child: Text(_saving ? '正在保存…' : '保存规则草稿'),
          ),
        ],
      ),
    );
  }
}

class _DeleteRuleDialog extends StatelessWidget {
  const _DeleteRuleDialog({required this.rule});

  final DesktopRouteRule rule;

  @override
  Widget build(BuildContext context) {
    return AckwrapDialog(
      size: AckwrapDialogSize.small,
      title: const Text('删除路由规则？'),
      content: Text('删除「${_ruleName(rule)}」？这只会从草稿中移除规则，当前配置不受影响。'),
      actions: [
        OutlinedButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          style: ackwrapButtonStyle(
            context,
            variant: AckwrapButtonVariant.danger,
          ),
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('删除草稿规则'),
        ),
      ],
    );
  }
}
