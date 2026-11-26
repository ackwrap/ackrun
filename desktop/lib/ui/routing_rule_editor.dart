part of 'routing_page.dart';

class _RuleEditor extends StatefulWidget {
  const _RuleEditor({
    required this.api,
    required this.existing,
    required this.newGeo,
    required this.onSave,
    required this.configureProxy,
  });

  final RoutingApi api;
  final DesktopRouteRule? existing;
  final bool newGeo;
  final Future<String?> Function(RouteRuleDraft) onSave;
  final Future<bool> Function(RouteRuleDraft) configureProxy;

  @override
  State<_RuleEditor> createState() => _RuleEditorState();
}

class _RuleEditorState extends State<_RuleEditor> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _name;
  late final TextEditingController _values;
  final _mixed = <_MixedConditionDraft>[];
  static const _emojis = [
    '🌐',
    '🤖',
    '🎬',
    '📺',
    '🎮',
    '💬',
    '🛡️',
    '🚫',
    '⚡',
    '🎯',
    '🧩',
    '🛠️',
  ];
  String _emoji = '';
  late ManualRouteType _type;
  late ManualRouteAction _action;
  late bool _enabled, _invert;
  bool _saving = false;
  String? _error;

  bool get _boundProxy => widget.existing?.outbound == 'proxy';

  Iterable<String> get _mixedValues => _mixed.map(
    (row) => formatMixedRouteCondition(row.condition.type, row.condition.value),
  );

  RouteRuleDraft get _draft => RouteRuleDraft(
    name: _boundProxy
        ? widget.existing!.name
        : _emoji.isEmpty
        ? _name.text
        : '$_emoji ${_name.text.trim()}',
    type: _type,
    values: _type == ManualRouteType.mixed
        ? _mixedValues
        : _values.text.split('\n'),
    action: _action,
    enabled: _enabled,
    invert: _invert,
  );

  @override
  void initState() {
    super.initState();
    final rule = widget.existing;
    var name = rule?.name ?? (widget.newGeo ? 'GeoSite 规则' : '');
    // Split the prefix we set ourselves. Names using another emoji or a
    // joined emoji sequence stay intact in the normal editable field.
    _emoji =
        _emojis.where((item) => name.startsWith('$item ')).firstOrNull ?? '';
    if (_emoji.isNotEmpty) name = name.substring(_emoji.length + 1).trimLeft();
    _name = TextEditingController(text: name);
    _values = TextEditingController(text: rule?.values.join('\n'));
    _type =
        rule?.manualType ??
        (widget.newGeo
            ? ManualRouteType.geoSite
            : ManualRouteType.domainSuffix);
    _action =
        rule?.manualAction ??
        (widget.newGeo ? ManualRouteAction.proxy : ManualRouteAction.direct);
    _enabled = rule?.enabled ?? true;
    _invert = rule?.invert ?? false;
    if (_type == ManualRouteType.mixed) {
      _mixed.addAll(
        rule!.values.map(
          (value) => _MixedConditionDraft(parseMixedRouteCondition(value)!),
        ),
      );
      if (_mixed.isEmpty) _mixed.add(_MixedConditionDraft.empty());
    }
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
    final draft = _draft;
    final isNewProxy =
        widget.existing == null && draft.action == ManualRouteAction.proxy;
    final saved = isNewProxy ? await widget.configureProxy(draft) : false;
    final error = isNewProxy ? null : await widget.onSave(draft);
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    if (saved || (!isNewProxy && error == null)) {
      Navigator.of(context).pop(true);
      return;
    }
    setState(() {
      _saving = false;
      _error = error;
    });
  }

  void _addGeoTag(String tag) {
    final values = _draft.values;
    if (values.any((value) => value.toLowerCase() == tag.toLowerCase())) return;
    final next = [...values, tag].join('\n');
    setState(() {
      _values.value = TextEditingValue(
        text: next,
        selection: TextSelection.collapsed(offset: next.length),
      );
    });
  }

  void _changeType(ManualRouteType? value) {
    if (value == null || value == _type) return;
    setState(() {
      if (value == ManualRouteType.mixed) {
        for (final raw in _values.text.split('\n')) {
          final text = raw.trim();
          if (text.isNotEmpty) {
            _mixed.add(_MixedConditionDraft((type: _type, value: text)));
          }
        }
        if (_mixed.isEmpty) _mixed.add(_MixedConditionDraft.empty());
      } else if (_type == ManualRouteType.mixed) {
        _values.text = _mixed
            .map((row) => row.condition.value.trim())
            .where((text) => text.isNotEmpty)
            .join('\n');
        _mixed.clear();
      }
      _type = value;
      if (!value.supportsAdvancedActions && !_action.isSimple) {
        _action = ManualRouteAction.direct;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context);
    final narrow = MediaQuery.sizeOf(context).width < 640;
    final labelStyle = theme.textTheme.bodySmall?.copyWith(
      height: 4 / 3,
      fontWeight: FontWeight.w500,
    );
    Widget field(String label, Widget child) =>
        AckwrapField(label: label, labelStyle: labelStyle, child: child);
    final fields = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: [
        field(
          '规则名称',
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 8,
            children: [
              PopupMenuButton<String>(
                tooltip: '选择名称图标',
                requestFocus: true,
                enabled: !_saving && !_boundProxy,
                initialValue: _emoji,
                padding: EdgeInsets.zero,
                style: ackwrapButtonStyle(context).copyWith(
                  shape: WidgetStatePropertyAll(
                    RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(t.radiusMedium),
                    ),
                  ),
                  minimumSize: WidgetStatePropertyAll(Size(48, t.fieldHeight)),
                ),
                child: SizedBox(
                  width: 48,
                  height: t.fieldHeight,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: t.buttonFill,
                      borderRadius: BorderRadius.circular(t.radiusMedium),
                      border: Border.all(color: t.border),
                    ),
                    child: Center(
                      child: Text(
                        _emoji.isEmpty ? '无' : _emoji,
                        style: labelStyle,
                      ),
                    ),
                  ),
                ),
                itemBuilder: (context) => [
                  PopupMenuItem(
                    value: '',
                    height: t.controlHeight(34),
                    child: const Text('无'),
                  ),
                  for (final emoji in _emojis)
                    PopupMenuItem(
                      value: emoji,
                      height: t.controlHeight(34),
                      child: Text(emoji),
                    ),
                ],
                onSelected: (value) => setState(() => _emoji = value),
              ),
              Expanded(
                child: TextFormField(
                  key: const ValueKey('routing-rule-name'),
                  controller: _name,
                  enabled: !_saving && !_boundProxy,
                  textInputAction: TextInputAction.next,
                  validator: RouteRuleDraft.validateName,
                  autocorrect: false,
                  enableSuggestions: false,
                  enableIMEPersonalizedLearning: false,
                  decoration: const InputDecoration(
                    hintText: '例如：🤖 OpenAI 代理',
                    errorMaxLines: 2,
                  ),
                ),
              ),
            ],
          ),
        ),
        AckwrapFormColumns(
          columns: 2,
          rowGap: 12,
          children: [
            field(
              '匹配类型',
              AckwrapSelect<ManualRouteType>(
                fieldKey: const ValueKey('routing-rule-type'),
                value: _type,
                items: [
                  for (final item in ManualRouteType.values)
                    if (item.supportsStandaloneEditor &&
                        (!_boundProxy || item.supportsAdvancedActions))
                      DropdownMenuItem(
                        value: item,
                        child: Text(_manualTypeLabel(item)),
                      ),
                ],
                onChanged: _saving ? null : _changeType,
              ),
            ),
            field(
              '命中后动作',
              AckwrapSelect<ManualRouteAction>(
                fieldKey: const ValueKey('routing-rule-action'),
                value: _action,
                items: [
                  for (final item in ManualRouteAction.values)
                    if (item.isSimple ||
                        (_type.supportsAdvancedActions &&
                            item == ManualRouteAction.bypass) ||
                        (_type.supportsAdvancedActions &&
                            item == ManualRouteAction.proxy &&
                            (widget.existing == null || _boundProxy)))
                      DropdownMenuItem(
                        value: item,
                        child: Text(_ruleActionLabel(item.wireName)),
                      ),
                ],
                onChanged: _saving || _boundProxy
                    ? null
                    : (value) {
                        if (value != null) setState(() => _action = value);
                      },
              ),
            ),
          ],
        ),
        if (_boundProxy)
          Text(
            '仅修改匹配条件和规则状态；名称、出站和已有代理策略保留。',
            style: theme.textTheme.labelSmall?.copyWith(color: t.tertiary),
          ),
        if (_action == ManualRouteAction.bypass)
          Text(
            'OpenWrt 的 TUN 自动重定向下，仅在目标仍为 IP 且条件已可判定时优先绕过代理；GeoSite/域名依赖已有 DNS 映射。',
            style: theme.textTheme.labelSmall?.copyWith(color: t.tertiary),
          ),
        if (_type == ManualRouteType.mixed)
          _MixedRuleConditions(
            rows: _mixed,
            api: widget.api,
            enabled: !_saving,
            onAdd: () =>
                setState(() => _mixed.add(_MixedConditionDraft.empty())),
            onDelete: (row) => setState(() => _mixed.remove(row)),
            onChange: (row, value) => setState(() => row.condition = value),
          )
        else
          field(
            '匹配值',
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 6,
              children: [
                SizedBox(
                  height: 210,
                  child: TextFormField(
                    key: const ValueKey('routing-rule-values'),
                    controller: _values,
                    expands: true,
                    maxLines: null,
                    textAlignVertical: TextAlignVertical.top,
                    enabled: !_saving,
                    autocorrect: false,
                    enableSuggestions: false,
                    enableIMEPersonalizedLearning: false,
                    keyboardType: TextInputType.multiline,
                    onChanged: (_) => setState(() {}),
                    validator: (text) => RouteRuleDraft.validateValues(
                      _type,
                      (text ?? '').split('\n'),
                    ),
                    style: theme.textTheme.bodyLarge?.copyWith(
                      fontFamily: 'monospace',
                    ),
                    decoration: InputDecoration(
                      hintText: switch (_type) {
                        ManualRouteType.geoIp => 'cn\nprivate\nus',
                        ManualRouteType.geoSite =>
                          'geolocation-!cn\nyoutube\ngoogle',
                        ManualRouteType.ipCidr => '192.0.2.0/24\n2001:db8::/32',
                        _ => 'google.com\ntelegram.org\ngithub.com',
                      },
                      errorMaxLines: 3,
                      enabledBorder: t.dark
                          ? t.fieldBorder.copyWith(borderSide: BorderSide.none)
                          : null,
                    ),
                  ),
                ),
                Text(
                  switch (_type) {
                    ManualRouteType.geoSite =>
                      '填写或搜索 GeoSite 分类名；geolocation-!cn 中的 ! 是官方分类名的一部分，其他排除请使用“反向匹配”。',
                    ManualRouteType.geoIp =>
                      '填写 GeoIP 区域代码，例如 cn、private、us；不要添加 !，排除请使用“反向匹配”。',
                    _ => '每行一个值，保存时自动清理空行和重复项。',
                  },
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: t.tertiary,
                    fontWeight: FontWeight.w400,
                  ),
                ),
              ],
            ),
          ),
        if (_type.isGeo)
          _GeoTagSearch(
            key: ValueKey(_type),
            api: widget.api,
            type: _type,
            enabled: !_saving,
            onAdd: _addGeoTag,
          ),
        DecoratedBox(
          decoration: BoxDecoration(
            color: t.base,
            border: Border.all(color: t.border),
            borderRadius: BorderRadius.circular(t.radiusLarge),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
            child: Wrap(
              spacing: 20,
              runSpacing: 8,
              children: [
                AckwrapCheckbox(
                  key: const ValueKey('routing-rule-enabled'),
                  label: '启用规则',
                  value: _enabled,
                  inline: true,
                  onChanged: _saving
                      ? null
                      : (value) => setState(() => _enabled = value),
                ),
                AckwrapCheckbox(
                  key: const ValueKey('routing-rule-invert'),
                  label: '反向匹配',
                  value: _invert,
                  inline: true,
                  onChanged: _saving
                      ? null
                      : (value) => setState(() => _invert = value),
                ),
              ],
            ),
          ),
        ),
        if (_error case final error?)
          AckwrapNotice(message: error, isError: true),
      ],
    );
    final preview = _RulePreview(
      draft: _draft,
      mixedValues: _type == ManualRouteType.mixed ? _mixedValues : null,
      key: const ValueKey('routing-draft-preview'),
    );
    return PopScope<bool>(
      canPop: !_saving,
      child: AckwrapDialog(
        size: AckwrapDialogSize.wide,
        panelKey: const ValueKey('routing-rule-editor-panel'),
        closable: !_saving,
        focusClose: true,
        reserveScrollbarSpace: narrow,
        title: Row(
          spacing: 8,
          children: [
            const Icon(Icons.alt_route, size: 18),
            Flexible(
              child: Text(widget.existing == null ? '添加路由规则' : '编辑路由规则'),
            ),
          ],
        ),
        content: Form(
          key: _form,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final twoColumns =
                  MediaQuery.sizeOf(context).width >= 1024 &&
                  constraints.maxWidth >=
                      MediaQuery.textScalerOf(context).scale(740);
              if (!twoColumns) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 20,
                  children: [fields, preview],
                );
              }
              final formWidth = (constraints.maxWidth - 20) / 1.9;
              return Stack(
                children: [
                  SizedBox(width: formWidth, child: fields),
                  Positioned(
                    top: 0,
                    bottom: 0,
                    right: 0,
                    width: constraints.maxWidth - 20 - formWidth,
                    child: preview,
                  ),
                ],
              );
            },
          ),
        ),
        actions: [
          AckwrapActionButton(
            label: '取消',
            onPressed: _saving ? null : () => Navigator.of(context).pop(),
          ),
          AckwrapActionButton(
            key: const ValueKey('routing-rule-save'),
            label: _saving ? '正在保存…' : '保存规则',
            icon: Icons.save_outlined,
            variant: AckwrapButtonVariant.successAction,
            onPressed: _saving ? null : _save,
          ),
        ],
      ),
    );
  }
}

/// Only previews the currently supported local draft, not the full config,
/// and never calls the backend while the user types.
class _RulePreview extends StatelessWidget {
  const _RulePreview({super.key, required this.draft, this.mixedValues});

  final RouteRuleDraft draft;
  final Iterable<String>? mixedValues;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final type = Theme.of(context).textTheme;
    final json = const JsonEncoder.withIndent(
      '  ',
    ).convert(previewRouteRuleDraft(draft, mixedValues: mixedValues));
    return Container(
      decoration: BoxDecoration(
        color: t.base,
        border: Border.all(color: t.border),
        borderRadius: BorderRadius.circular(t.radiusLarge),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Row(
              spacing: 8,
              children: [
                Icon(Icons.data_object, size: 16, color: t.text),
                Expanded(child: Text('sing-box 规则预览', style: type.titleSmall)),
              ],
            ),
          ),
          Divider(height: 1, color: t.line),
          Flexible(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 480),
              child: SingleChildScrollView(
                primary: false,
                padding: const EdgeInsets.all(16),
                child: SelectableText(
                  json,
                  style: type.bodySmall?.copyWith(
                    fontFamily: 'monospace',
                    color: t.secondary,
                    height: 2,
                  ),
                ),
              ),
            ),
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
      focusClose: true,
      title: const Text('删除规则'),
      content: Text('删除「${_ruleName(rule)}」？这只会从草稿中移除规则，当前配置不受影响。'),
      actions: [
        AckwrapActionButton(
          label: '取消',
          onPressed: () => Navigator.of(context).pop(false),
        ),
        AckwrapActionButton(
          label: '确认删除',
          variant: AckwrapButtonVariant.danger,
          onPressed: () => Navigator.of(context).pop(true),
        ),
      ],
    );
  }
}
