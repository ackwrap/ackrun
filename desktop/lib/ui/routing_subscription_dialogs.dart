part of 'routing_page.dart';

typedef _SubscriptionSaved = ({
  DesktopRouteSubscription item,
  RuleReferenceAction? reference,
});

class _RuleSubscriptionEditor extends StatefulWidget {
  const _RuleSubscriptionEditor({required this.existing, required this.onSave});

  final DesktopRouteSubscription? existing;
  final Future<DesktopRouteSubscription> Function(RuleSubscriptionDraft) onSave;

  @override
  State<_RuleSubscriptionEditor> createState() =>
      _RuleSubscriptionEditorState();
}

class _RuleSubscriptionEditorState extends State<_RuleSubscriptionEditor> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.existing?.name);
  late final _tag = TextEditingController(text: widget.existing?.tag);
  final _url = TextEditingController();
  late final _time = TextEditingController(
    text: switch (widget.existing?.syncTime) {
      null => '04:00:00',
      '—' => '',
      final value => value,
    },
  );
  late final _day = TextEditingController(
    text: '${widget.existing?.syncDay ?? 0}',
  );
  late bool _enabled = widget.existing?.enabled ?? true;
  late bool _useProxy = widget.existing?.useProxy ?? false;
  late String _format = widget.existing?.format ?? 'auto';
  late String _mode = widget.existing?.syncMode ?? 'daily';
  bool _generate = true;
  var _outbound = RuleReferenceAction.proxy;
  bool _saving = false, _requiresRefresh = false;
  String? _error;

  bool get _editing => widget.existing != null;

  @override
  void dispose() {
    for (final field in [_name, _tag, _url, _time, _day]) {
      field.dispose();
    }
    super.dispose();
  }

  Future<void> _submit() async {
    if (_saving || _requiresRefresh || !_form.currentState!.validate()) return;
    final draft = (
      name: _name.text,
      tag: _tag.text,
      url: _url.text,
      enabled: _enabled,
      format: _format,
      useProxy: _useProxy,
      syncMode: _mode,
      syncTime: _time.text,
      syncDay: int.tryParse(_day.text.trim()) ?? 0,
    );
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final item = await widget.onSave(draft);
      if (!mounted) return;
      Navigator.of(context).pop<_SubscriptionSaved>((
        item: item,
        reference: !_editing && _generate ? _outbound : null,
      ));
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _requiresRefresh =
            error is RuleSubscriptionChanged ||
            _subscriptionWriteUncertain(error);
        _error = _ruleSubscriptionError(
          error,
          _requiresRefresh
              ? '未能确认保存结果。请关闭弹窗，按名称或 Tag 核对列表后再试。'
              : '无法保存规则订阅。请核对 Tag 是否已被使用，以及格式、地址和同步计划。',
        );
      });
    }
  }

  Widget _field(
    String id,
    String label,
    TextEditingController controller, {
    String? hint,
    String? Function(String)? validate,
    bool secret = false,
    IconData? icon,
    TextInputType? keyboard,
  }) => AckwrapField(
    label: label,
    labelStyle: _subscriptionLabel(context),
    child: TextFormField(
      key: ValueKey('rule-subscription-$id'),
      controller: controller,
      readOnly: _saving,
      enabled: !_saving,
      obscureText: secret,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      keyboardType: keyboard,
      textInputAction: TextInputAction.next,
      style: _subscriptionLabel(context),
      validator: validate == null ? null : (value) => validate(value ?? ''),
      decoration: InputDecoration(
        hintText: hint,
        errorMaxLines: 2,
        suffixIcon: icon == null ? null : Icon(icon, size: 14),
        suffixIconConstraints: const BoxConstraints(minWidth: 30),
      ),
    ),
  );

  Widget _select(
    String id,
    String label,
    String value,
    List<String> items,
    ValueChanged<String> changed,
  ) => AckwrapField(
    label: label,
    labelStyle: _subscriptionLabel(context),
    child: AckwrapSelect<String>(
      fieldKey: ValueKey('rule-subscription-$id'),
      value: value,
      items: [
        for (final item in items)
          DropdownMenuItem(value: item, child: Text(item)),
      ],
      onChanged: _saving
          ? null
          : (value) {
              if (value != null) setState(() => changed(value));
            },
    ),
  );

  Widget _checkbox(
    String id,
    String label,
    bool value,
    ValueChanged<bool> changed,
  ) => AckwrapCheckbox(
    key: ValueKey('rule-subscription-$id'),
    label: label,
    value: value,
    inline: true,
    inlineGap: 8,
    labelStyle: _subscriptionLabel(context),
    onChanged: _saving ? null : (value) => setState(() => changed(value)),
  );

  @override
  Widget build(BuildContext context) => PopScope<_SubscriptionSaved>(
    canPop: !_saving,
    child: AckwrapDialog(
      size: AckwrapDialogSize.large,
      panelKey: const ValueKey('rule-subscription-form'),
      title: Text(_editing ? '编辑规则订阅' : '新增规则订阅'),
      focusClose: true,
      closable: !_saving,
      reserveScrollbarSpace: true,
      content: Form(
        key: _form,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            AckwrapFormColumns(
              columns: 2,
              children: [
                _field(
                  'name',
                  '名称',
                  _name,
                  hint: '订阅名称',
                  validate: validateRuleSubscriptionName,
                ),
                _field(
                  'tag',
                  '规则集 Tag',
                  _tag,
                  hint: '例如 private',
                  validate: validateRuleSubscriptionTag,
                ),
              ],
            ),
            _field(
              'url',
              '下载地址',
              _url,
              hint: _editing ? '留空保留原地址' : 'https://...',
              secret: true,
              keyboard: TextInputType.url,
              validate: (value) =>
                  validateRuleSubscriptionUrl(value, replacing: _editing),
            ),
            AckwrapFormColumns(
              columns: 2,
              children: [
                _select(
                  'format',
                  '格式',
                  _format,
                  ruleSubscriptionFormats,
                  (value) => _format = value,
                ),
                _select(
                  'cycle',
                  '同步周期',
                  _mode,
                  ruleSubscriptionSyncModes,
                  (value) => _mode = value,
                ),
                _field(
                  'time',
                  '同步时间',
                  _time,
                  hint: '04:00:00',
                  keyboard: TextInputType.datetime,
                  icon: Icons.schedule,
                  validate: (value) => _mode == 'off'
                      ? null
                      : validateRuleSubscriptionTime(value),
                ),
                _field(
                  'day',
                  '星期 / 日期',
                  _day,
                  keyboard: TextInputType.number,
                  validate: (value) => validateRuleSubscriptionDay(
                    _mode,
                    int.tryParse(value.trim()),
                  ),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Wrap(
                spacing: 20,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _checkbox(
                    'enabled',
                    '启用',
                    _enabled,
                    (value) => _enabled = value,
                  ),
                  _checkbox(
                    'use-proxy',
                    '下载走代理',
                    _useProxy,
                    (value) => _useProxy = value,
                  ),
                  if (!_editing) ...[
                    _checkbox(
                      'generate',
                      '同时生成引用规则',
                      _generate,
                      (value) => _generate = value,
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 8,
                      children: [
                        Text('引用动作', style: _subscriptionLabel(context)),
                        SizedBox(
                          width: 112,
                          child: AckwrapSelect<RuleReferenceAction>(
                            fieldKey: const ValueKey(
                              'rule-subscription-outbound',
                            ),
                            label: '引用动作',
                            showLabel: false,
                            value: _outbound,
                            items: [
                              for (final action in RuleReferenceAction.values)
                                DropdownMenuItem(
                                  value: action,
                                  child: Text(action.name),
                                ),
                            ],
                            onChanged: _saving
                                ? null
                                : (value) {
                                    if (value != null) {
                                      setState(() => _outbound = value);
                                    }
                                  },
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            if (_error case final error?)
              AckwrapNotice(message: error, isError: true),
          ],
        ),
      ),
      actions: [
        AckwrapActionButton(
          label: '取消',
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
        ),
        AckwrapActionButton(
          key: const ValueKey('rule-subscription-save'),
          label: _saving ? '保存中…' : (_editing ? '更新订阅' : '添加订阅'),
          icon: Icons.link,
          variant: AckwrapButtonVariant.successAction,
          onPressed: _saving || _requiresRefresh ? null : _submit,
        ),
      ],
    ),
  );
}

sealed class _SubscriptionCommand {
  const _SubscriptionCommand();
}

class _SubscriptionEdit extends _SubscriptionCommand {
  const _SubscriptionEdit();
}

class _SubscriptionDelete extends _SubscriptionCommand {
  const _SubscriptionDelete();
}

class _SubscriptionSync extends _SubscriptionCommand {
  const _SubscriptionSync();
}

class _SubscriptionToggle extends _SubscriptionCommand {
  const _SubscriptionToggle();
}

class _SubscriptionPreview extends _SubscriptionCommand {
  const _SubscriptionPreview();
}

class _SubscriptionReference extends _SubscriptionCommand {
  const _SubscriptionReference(this.action);
  final RuleReferenceAction action;
}

class _RuleSubscriptionActions extends StatelessWidget {
  const _RuleSubscriptionActions({required this.item, required this.syncing});

  final DesktopRouteSubscription item;
  final bool syncing;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final type = Theme.of(context).textTheme;
    Widget action(
      String label,
      _SubscriptionCommand command, {
      IconData? icon,
      bool enabled = true,
      bool danger = false,
    }) => AckwrapActionButton(
      label: label,
      icon: icon,
      variant: danger
          ? AckwrapButtonVariant.dangerAction
          : AckwrapButtonVariant.secondary,
      onPressed: enabled
          ? () => Navigator.of(context).pop<_SubscriptionCommand>(command)
          : null,
    );
    Widget group(String label, IconData icon, List<Widget> buttons) =>
        _SubscriptionBox(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                spacing: 8,
                children: [
                  Icon(icon, size: 15),
                  Flexible(child: Text(label, style: type.titleSmall)),
                ],
              ),
              const SizedBox(height: 12),
              for (final (i, button) in buttons.indexed) ...[
                if (i != 0) const SizedBox(height: 8),
                button,
              ],
            ],
          ),
        );
    final groups = [
      group('生成引用规则', Icons.alt_route, [
        for (final choice in RuleReferenceAction.values)
          action(
            choice.name,
            _SubscriptionReference(choice),
            enabled: item.canEdit,
          ),
      ]),
      group('内容与更新', Icons.data_object, [
        Tooltip(
          message: item.canPreview
              ? '读取后端规则集；本机没有缓存时由后端下载。'
              : '二进制规则集不提供 JSON 预览。',
          child: action(
            '预览 JSON',
            const _SubscriptionPreview(),
            icon: Icons.data_object,
            enabled: item.canPreview,
          ),
        ),
        action(
          '立即同步',
          const _SubscriptionSync(),
          icon: Icons.refresh,
          enabled: !syncing,
        ),
      ]),
      group('订阅管理', Icons.edit_outlined, [
        action(
          item.enabled ? '停用' : '启用',
          const _SubscriptionToggle(),
          icon: Icons.power_settings_new,
          enabled: item.canEdit,
        ),
        action(
          '编辑订阅',
          const _SubscriptionEdit(),
          icon: Icons.edit_outlined,
          enabled: item.canEdit,
        ),
        action(
          '删除订阅',
          const _SubscriptionDelete(),
          icon: Icons.delete_outline,
          enabled: item.canEdit,
          danger: true,
        ),
      ]),
    ];
    return AckwrapDialog(
      panelKey: const ValueKey('rule-subscription-actions'),
      size: AckwrapDialogSize.large,
      title: Row(
        spacing: 8,
        children: [
          const Icon(Icons.cloud_outlined, size: 18),
          Flexible(child: Text(item.name)),
        ],
      ),
      focusClose: true,
      reserveScrollbarSpace: true,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 16,
        children: [
          _SubscriptionBox(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 4,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(item.tag, style: type.titleSmall),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: t.buttonFill,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        child: Text(item.format, style: type.labelSmall),
                      ),
                    ),
                    Text(
                      _ruleSubscriptionSyncLabel(item, waiting: syncing),
                      style: type.labelSmall?.copyWith(color: t.tertiary),
                    ),
                  ],
                ),
                Text(
                  '地址已隐藏',
                  style: _subscriptionLabel(
                    context,
                  )?.copyWith(color: t.secondary),
                ),
                if (item.syncStatus == 'failed' && !syncing)
                  Text(
                    '同步失败，请检查下载地址、格式和代理设置。',
                    style: type.bodySmall?.copyWith(color: t.error),
                  ),
                if (!item.canEdit)
                  Text(
                    '后端未返回完整的可编辑设置，请刷新并检查后端版本。',
                    style: type.bodySmall?.copyWith(color: t.secondary),
                  ),
              ],
            ),
          ),
          LayoutBuilder(
            builder: (context, constraints) {
              final split =
                  MediaQuery.sizeOf(context).width >= 640 &&
                  constraints.maxWidth >=
                      MediaQuery.textScalerOf(context).scale(510);
              if (!split) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 12,
                  children: groups,
                );
              }
              return IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 12,
                  children: [
                    for (final group in groups) Expanded(child: group),
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

class _DeleteRuleSubscription extends StatelessWidget {
  const _DeleteRuleSubscription({required this.item});

  final DesktopRouteSubscription item;

  @override
  Widget build(BuildContext context) => AckwrapDialog(
    panelKey: const ValueKey('rule-subscription-delete'),
    size: AckwrapDialogSize.small,
    title: const Text('删除规则订阅'),
    focusClose: true,
    content: Text('确定删除规则订阅「${item.name}」？已存在的引用规则不会一并删除，当前配置不会重载。'),
    actions: [
      AckwrapActionButton(
        label: '取消',
        onPressed: () => Navigator.of(context).pop(),
      ),
      AckwrapActionButton(
        label: '确认删除',
        variant: AckwrapButtonVariant.dangerAction,
        onPressed: () => Navigator.of(context).pop(true),
      ),
    ],
  );
}

class _RuleSubscriptionContent extends StatefulWidget {
  const _RuleSubscriptionContent({required this.item, required this.read});

  final DesktopRouteSubscription item;
  final Future<RuleSubscriptionPreview> Function() read;

  @override
  State<_RuleSubscriptionContent> createState() =>
      _RuleSubscriptionContentState();
}

class _RuleSubscriptionContentState extends State<_RuleSubscriptionContent> {
  late Future<RuleSubscriptionPreview> _request = widget.read();

  @override
  Widget build(BuildContext context) => AckwrapDialog(
    size: AckwrapDialogSize.large,
    panelKey: const ValueKey('rule-subscription-preview'),
    focusClose: true,
    title: Row(
      spacing: 8,
      children: [
        const Icon(Icons.data_object, size: 18),
        Flexible(child: Text('${widget.item.name} 转换结果')),
      ],
    ),
    content: FutureBuilder<RuleSubscriptionPreview>(
      future: _request,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const LinearProgressIndicator(semanticsLabel: '正在读取规则集 JSON');
        }
        if (snapshot.hasError) {
          return AckwrapNotice(
            message: _ruleSubscriptionError(
              snapshot.error!,
              '无法预览规则集。请检查同步状态、内容格式或大小，再重试。',
            ),
            isError: true,
            actionLabel: '重试',
            onAction: () => setState(() => _request = widget.read()),
          );
        }
        final preview = snapshot.requireData;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 8,
          children: [
            if (preview.partial) const Text('仅显示受支持且已脱敏的规则内容，过长内容已省略。'),
            SizedBox(
              height: 484,
              child: TextFormField(
                key: const ValueKey('rule-subscription-json'),
                initialValue: preview.json,
                readOnly: true,
                expands: true,
                maxLines: null,
                textAlignVertical: TextAlignVertical.top,
                style: _subscriptionLabel(
                  context,
                )?.copyWith(fontFamily: 'monospace', height: 5 / 3),
              ),
            ),
          ],
        );
      },
    ),
  );
}

class _SubscriptionBox extends StatelessWidget {
  const _SubscriptionBox({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: t.base,
        border: Border.all(color: t.border),
        borderRadius: BorderRadius.circular(t.radiusLarge),
      ),
      child: Padding(padding: const EdgeInsets.all(13), child: child),
    );
  }
}

TextStyle? _subscriptionLabel(BuildContext context) =>
    Theme.of(context).textTheme.bodySmall?.copyWith(height: 4 / 3);
