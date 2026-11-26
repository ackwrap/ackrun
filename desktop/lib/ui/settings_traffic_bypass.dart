part of 'settings_page.dart';

class _TrafficBypassPane extends StatefulWidget {
  const _TrafficBypassPane({
    super.key,
    required this.api,
    required this.coreStopped,
    required this.onOpenNetwork,
  });

  final DesktopSettingsApi? api;
  final bool coreStopped;
  final VoidCallback onOpenNetwork;

  @override
  State<_TrafficBypassPane> createState() => _TrafficBypassPaneState();
}

class _TrafficBypassPaneState extends State<_TrafficBypassPane> {
  final _dialogs = SourceDialogScope();
  List<TrafficBypassRule>? _saved;
  List<TrafficBypassRule> _draft = const [];
  var _reading = false;
  var _saving = false;
  var _needsRead = false;
  String? _error;

  bool get _canEdit => _saved != null && !_reading && !_saving && !_needsRead;

  Set<String> _interfaces(List<TrafficBypassRule> rules) => {
    for (final rule in rules)
      if (rule.kind == TrafficBypassKind.networkInterface) rule.value.trim(),
  };

  bool get _changesInterfaces =>
      _saved != null && !setEquals(_interfaces(_saved!), _interfaces(_draft));

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _dialogs.dispose();
    super.dispose();
  }

  void _useSaved(List<TrafficBypassRule> values) {
    _saved = values;
    _draft = values;
    _needsRead = false;
    _error = null;
  }

  Future<void> _load() async {
    final api = widget.api;
    if (api == null || _reading || _saving) return;
    setState(() => _reading = true);
    try {
      final values = await api.getTrafficBypassRules();
      if (mounted) setState(() => _useSaved(values));
    } catch (_) {
      if (mounted) {
        _fail('无法读取已保存的流量排除，请重试。', needsRead: true);
      }
    } finally {
      if (mounted) setState(() => _reading = false);
    }
  }

  Future<void> _add() async {
    if (!_canEdit || _dialogs.isOpen) return;
    final row = await _dialogs.show<TrafficBypassRule>(
      context,
      (_) => _BypassEditor(existing: _draft),
      dismissible: true,
    );
    if (row == null || !mounted || !_canEdit) return;
    setState(() => _draft = [..._draft, row]);
  }

  void _remove(int index) {
    if (!_canEdit || _dialogs.isOpen) return;
    setState(() => _draft = _draft.toList()..removeAt(index));
  }

  void _fail(String error, {bool needsRead = false}) => setState(() {
    _error = error;
    _needsRead = needsRead;
  });

  Future<void> _save() async {
    final api = widget.api;
    final baseline = _saved;
    if (api == null || baseline == null || !_canEdit || _dialogs.isOpen) return;
    final changesInterfaces = _changesInterfaces;
    if (changesInterfaces && !widget.coreStopped) return;
    final intended = _draft;
    if (listEquals(baseline, intended)) {
      AckwrapToastHost.show(
        context,
        '没有待保存的排除设置。',
        kind: AckwrapToastKind.info,
      );
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    var attempted = false;
    try {
      final latest = await api.getTrafficBypassRules();
      if (!mounted) return;
      // A whole-list PUT must not knowingly overwrite edits made in another
      // client. The existing endpoint has no atomic version precondition.
      if (!listEquals(baseline, latest)) {
        _fail('后端列表已变化，未保存。重新读取将替换本地草稿。', needsRead: true);
        return;
      }
      if (changesInterfaces) {
        final core = await api.getNetworkCoreStatus();
        if (!mounted) return;
        if (core?.permitsChanges != true || !widget.coreStopped) {
          _fail('请先停止核心，再保存接口排除。');
          return;
        }
      }

      var accepted = false;
      try {
        attempted = true;
        await api.setTrafficBypassRules(intended);
        accepted = true;
      } catch (_) {
        // A backend failure may follow a partial save. Verify, never retry
        // the whole-list PUT automatically, and do not echo rule data.
      }
      if (!mounted) return;
      List<TrafficBypassRule>? actual;
      try {
        actual = await api.getTrafficBypassRules();
      } catch (_) {
        // No trustworthy state to base another save on.
      }
      if (!mounted) return;
      if (accepted && actual != null && _matchesSaved(intended, actual)) {
        final confirmed = actual;
        setState(() => _useSaved(confirmed));
        AckwrapToastHost.show(
          context,
          '流量排除设置已保存，配置将自动更新',
          kind: AckwrapToastKind.success,
        );
      } else if (!accepted && listEquals(baseline, actual)) {
        _fail('未能保存流量排除。请检查匹配值和设备规则后重试。');
      } else {
        _fail('无法核验保存结果。重新读取将替换本地草稿。', needsRead: true);
      }
    } catch (_) {
      if (mounted) {
        _fail(
          attempted ? '无法核验保存结果。重新读取将替换本地草稿。' : '无法核对保存前的状态，未发送保存请求。',
          needsRead: true,
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  bool _matchesSaved(
    List<TrafficBypassRule> intended,
    List<TrafficBypassRule> actual,
  ) {
    TrafficBypassRule normalized(TrafficBypassRule rule) => (
      kind: rule.kind,
      value: normalizedTrafficBypassValue(rule.kind, rule.value) ?? rule.value,
      remark: rule.remark.trim(),
    );
    return listEquals(
      intended.map(normalized).toList(),
      actual.map(normalized).toList(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final lockInterface = _changesInterfaces && !widget.coreStopped;
    return _SettingsCard(
      key: const ValueKey('traffic-bypass-card'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 16,
        children: [
          _BypassHeading(
            onOpenNetwork: widget.onOpenNetwork,
            onAdd: _canEdit ? _add : null,
          ),
          if (widget.api == null)
            const AckwrapNotice(message: '连接本机服务后可管理流量排除。'),
          if (_error case final error?)
            AckwrapNotice(
              message: error,
              isError: true,
              actionLabel: _needsRead ? '重新读取' : null,
              onAction: !_reading && _needsRead ? _load : null,
            ),
          if (_reading || _saved != null)
            _BypassList(
              rules: _draft,
              loading: _reading,
              onRemove: _canEdit ? _remove : null,
            ),
          if (lockInterface)
            Text(
              '接口排除有未保存的修改，须先停止核心。',
              style: _settingCaption(
                context,
                color: AckwrapTokens.of(context).warning,
              ),
            ),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 130),
              child: AckwrapActionButton(
                key: const ValueKey('traffic-bypass-save'),
                label: _saving ? '正在保存…' : '保存流量排除设置',
                size: AckwrapButtonSize.toolbar,
                onPressed: _canEdit && !lockInterface ? _save : null,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _BypassHeading extends StatelessWidget {
  const _BypassHeading({required this.onOpenNetwork, required this.onAdd});
  final VoidCallback onOpenNetwork;
  final VoidCallback? onAdd;

  @override
  Widget build(BuildContext context) {
    final caption = _settingCaption(context);
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      spacing: 12,
      runSpacing: 12,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 4,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 8,
              children: [
                Icon(
                  Icons.gpp_bad_outlined,
                  size: 18,
                  color: AckwrapTokens.of(context).accent,
                ),
                Semantics(
                  header: true,
                  child: Text(
                    '流量排除',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
              ],
            ),
            Text('指定哪些流量绕过透明代理；它不为设备选择代理节点，也不等同于系统防火墙放行。', style: caption),
            Text(
              '接口排除也会绕开 IP/CIDR 设备绑定、设备 DNS 接管及常驻阻断； MAC 设备规则不能与接口或来源排除并用。'
              ' 修改接口排除前请停止核心。 设备绑定允许本地网络直连（FakeIP 除外），但不允许外网目标、域名或重叠的来源排除。',
              style: caption.copyWith(height: 20 / 12),
            ),
            _SettingsLink('查看网络与防火墙', onPressed: onOpenNetwork),
          ],
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 111),
          child: AckwrapActionButton(
            key: const ValueKey('traffic-bypass-add'),
            label: '添加排除项',
            icon: Icons.add_rounded,
            size: AckwrapButtonSize.toolbar,
            onPressed: onAdd,
          ),
        ),
      ],
    );
  }
}

class _BypassEditor extends StatefulWidget {
  const _BypassEditor({required this.existing});
  final List<TrafficBypassRule> existing;

  @override
  State<_BypassEditor> createState() => _BypassEditorState();
}

class _BypassEditorState extends State<_BypassEditor> {
  final _form = GlobalKey<FormState>();
  final _value = TextEditingController();
  final _remark = TextEditingController();
  var _kind = TrafficBypassKind.process;

  @override
  void dispose() {
    _value.dispose();
    _remark.dispose();
    super.dispose();
  }

  String? _validateValue(String? input) {
    final text = input?.trim() ?? '';
    if (text.isEmpty) return '请输入排除项的匹配值。';
    final comparable = normalizedTrafficBypassValue(_kind, text)?.toLowerCase();
    if (comparable == null) return _kind.invalid;
    final duplicate = widget.existing.any(
      (rule) =>
          rule.kind == _kind &&
          normalizedTrafficBypassValue(_kind, rule.value)?.toLowerCase() ==
              comparable,
    );
    return duplicate ? '该排除项已存在。' : null;
  }

  void _addDraft() {
    if (!_validateSettings(_form)) return;
    Navigator.of(context).pop<TrafficBypassRule>((
      kind: _kind,
      value: _value.text.trim(),
      remark: _remark.text.trim(),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final label = _settingCaption(context).copyWith(height: 19.5 / 12);
    return AckwrapDialog(
      panelKey: const ValueKey('traffic-bypass-dialog'),
      size: AckwrapDialogSize.small,
      focusClose: true,
      title: const Text('添加排除项'),
      content: Form(
        key: _form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 16,
          children: [
            AckwrapField(
              label: '排除类型',
              labelStyle: label,
              child: AckwrapSelect<TrafficBypassKind>(
                fieldKey: const ValueKey('traffic-bypass-type'),
                value: _kind,
                items: [
                  for (final kind in TrafficBypassKind.values)
                    DropdownMenuItem(value: kind, child: Text(kind.label)),
                ],
                onChanged: (kind) {
                  if (kind != null) setState(() => _kind = kind);
                },
              ),
            ),
            _SettingsField(
              key: const ValueKey('traffic-bypass-value'),
              label: '匹配值',
              labelStyle: label,
              controller: _value,
              enabled: true,
              hint: _kind.example,
              maxLength: 255,
              validator: _validateValue,
            ),
            _SettingsField(
              key: const ValueKey('traffic-bypass-remark'),
              label: '备注（可选）',
              labelStyle: label,
              controller: _remark,
              enabled: true,
              hint: '可留空',
              maxLength: 200,
              validator: (value) =>
                  validTrafficBypassRemark(value?.trim() ?? '')
                  ? null
                  : '请输入 200 字以内的单行备注。',
            ),
          ],
        ),
      ),
      actions: [
        AckwrapActionButton(
          label: '取消',
          size: AckwrapButtonSize.regular,
          onPressed: () => Navigator.of(context).pop(),
        ),
        AckwrapActionButton(
          key: const ValueKey('traffic-bypass-stage'),
          label: '添加',
          size: AckwrapButtonSize.regular,
          variant: AckwrapButtonVariant.primary,
          onPressed: _addDraft,
        ),
      ],
    );
  }
}
