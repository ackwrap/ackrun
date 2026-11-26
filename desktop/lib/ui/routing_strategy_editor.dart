part of 'routing_page.dart';

typedef _RuleStrategyForm = ({
  String name,
  String title,
  RuleReferenceOptions options,
  RuleReferenceStrategy? initial,
  bool devicePolicy,
  Future<void> Function(RuleReferenceStrategy) save,
});

typedef _PickStrategyNodes =
    Future<void> Function(
      Set<String> selected,
      ValueChanged<Set<String>> onChanged, {
      required bool single,
    });

class _RuleStrategyDialog extends StatefulWidget {
  const _RuleStrategyDialog._(this.load, this.pick, {required this.existing});

  factory _RuleStrategyDialog.forNewRule({
    required String name,
    required Future<RuleReferenceOptions> Function() load,
    required Future<void> Function(RuleReferenceStrategy, RuleReferenceOptions)
    onSave,
    required Future<void> Function(Set<String>, ValueChanged<Set<String>>) pick,
  }) => _RuleStrategyDialog._(
    () async {
      final options = await load();
      return (
        name: name,
        title: '配置代理策略',
        options: options,
        initial: null,
        devicePolicy: false,
        save: (draft) => onSave(draft, options),
      );
    },
    (selected, onChanged, {required single}) => pick(selected, onChanged),
    existing: false,
  );

  factory _RuleStrategyDialog.forExistingRule({
    required Future<RuleStrategyEdit> Function() load,
    required Future<void> Function(RuleStrategyEdit, RuleReferenceStrategy)
    onSave,
    required _PickStrategyNodes pick,
  }) => _RuleStrategyDialog._(
    () async {
      final edit = await load();
      return (
        name: edit.name,
        title: edit.values == null ? '配置代理策略' : '编辑代理策略',
        options: edit.options,
        initial: edit.values,
        devicePolicy: edit.devicePolicy,
        save: (draft) => onSave(edit, draft),
      );
    },
    pick,
    existing: true,
  );

  final Future<_RuleStrategyForm> Function() load;
  final _PickStrategyNodes pick;
  final bool existing;

  @override
  State<_RuleStrategyDialog> createState() => _RuleStrategyDialogState();
}

class _RuleStrategyDialogState extends State<_RuleStrategyDialog> {
  final _form = GlobalKey<FormState>();
  final _tolerance = TextEditingController(text: '100');
  final _groups = <int>{};
  Set<String> _nodes = {};
  late Future<_RuleStrategyForm> _options = _load();
  String _search = '';
  var _kind = NodeGroupKind.selector;
  var _source = RuleStrategySource.nodeGroups;
  bool _enabled = true, _includeDirect = false, _saving = false;
  bool _requiresRefresh = false;
  String? _error;

  bool get _auto => _kind == NodeGroupKind.urltest;
  bool get _manual => _source == RuleStrategySource.manual;
  bool get _direct => !_auto && _includeDirect;
  bool get _editable => !_saving && !_requiresRefresh;
  bool _canSave(_RuleStrategyForm form) =>
      _editable &&
      (form.devicePolicy
          ? _nodes.length == 1
          : _direct || (_manual ? _nodes.isNotEmpty : _groups.isNotEmpty));

  Future<_RuleStrategyForm> _load() async {
    final form = await widget.load();
    if (!mounted) return form;
    final initial = form.initial;
    _kind = form.devicePolicy
        ? NodeGroupKind.selector
        : initial?.kind ?? NodeGroupKind.selector;
    _source = form.devicePolicy
        ? RuleStrategySource.manual
        : initial?.source ?? RuleStrategySource.nodeGroups;
    _enabled = form.devicePolicy || (initial?.enabled ?? true);
    _includeDirect = !form.devicePolicy && (initial?.includeDirect ?? false);
    _groups
      ..clear()
      ..addAll(initial?.groupIds ?? const {});
    _nodes = {...?initial?.nodeUids};
    _tolerance.text = '${initial?.tolerance ?? 100}';
    return form;
  }

  @override
  void dispose() {
    _tolerance.dispose();
    super.dispose();
  }

  Future<void> _save(_RuleStrategyForm form) async {
    if (!_canSave(form) || !_form.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final parsed = int.tryParse(_tolerance.text.trim());
      final tolerance = parsed != null && parsed >= 0 && parsed <= 1000
          ? parsed
          : form.initial?.tolerance ?? 100;
      await form.save((
        kind: _kind,
        source: _source,
        groupIds: {..._groups},
        nodeUids: {..._nodes},
        includeDirect: _direct,
        enabled: _enabled,
        tolerance: _auto || widget.existing ? tolerance : 100,
      ));
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop(true);
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _requiresRefresh =
            error is RuleSubscriptionChanged ||
            error is RouteRuleChanged ||
            error is RouteRuleWriteUnconfirmed ||
            _subscriptionWriteUncertain(error) ||
            (widget.existing &&
                (error is TimeoutException ||
                    error is ApiException &&
                        const {404, 409}.contains(error.statusCode)));
        _error = widget.existing
            ? _ruleStrategyError(
                error,
                _requiresRefresh
                    ? '未能确认保存结果，请关闭弹窗后重新读取策略。'
                    : '代理策略保存失败，请检查节点选择和切换容差后重试。',
              )
            : _ruleSubscriptionError(
                error,
                _requiresRefresh
                    ? '未能确认保存结果，请关闭弹窗并核对规则列表。'
                    : '无法保存规则与代理策略，请检查名称、匹配值和所选节点。',
              );
      });
    }
  }

  Widget _groupChoices(RuleReferenceOptions options) {
    final theme = Theme.of(context).textTheme;
    final t = AckwrapTokens.of(context);
    final visible = options.groups
        .where(
          (group) =>
              (group.count > 0 || _groups.contains(group.id)) &&
              group.values.name.toLowerCase().contains(_search),
        )
        .toList();
    final hint = _source == RuleStrategySource.nodeGroupsAndNodes
        ? '同时包含节点组入口和组内全部匹配节点'
        : '仅包含节点组入口';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 2,
              children: [
                Text('选择引用的节点组', style: theme.titleSmall),
                Text(
                  '$hint；已选择 ${_groups.length} 个',
                  style: theme.labelSmall?.copyWith(color: t.tertiary),
                ),
              ],
            ),
            Wrap(
              spacing: 8,
              children: [
                AckwrapActionButton(
                  label: '全选当前',
                  onPressed: !_editable || visible.isEmpty
                      ? null
                      : () => setState(() {
                          _groups
                            ..clear()
                            ..addAll(visible.map((group) => group.id));
                        }),
                ),
                AckwrapActionButton(
                  label: '清空',
                  onPressed: !_editable || _groups.isEmpty
                      ? null
                      : () => setState(_groups.clear),
                ),
              ],
            ),
          ],
        ),
        TextField(
          key: const ValueKey('reference-strategy-search'),
          enabled: _editable,
          onChanged: (value) =>
              setState(() => _search = value.trim().toLowerCase()),
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
          decoration: const InputDecoration(hintText: '搜索节点组'),
        ),
        _SubscriptionBox(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 230),
            child: SingleChildScrollView(
              primary: false,
              child: visible.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.symmetric(vertical: 24),
                      child: Center(
                        child: Text(
                          '没有匹配的可用节点组',
                          style: theme.bodySmall?.copyWith(color: t.tertiary),
                        ),
                      ),
                    )
                  : AckwrapFormColumns(
                      columns: 2,
                      columnGap: 8,
                      rowGap: 8,
                      children: [
                        for (final group in visible)
                          SourceGroupChoice(
                            key: ValueKey(
                              'reference-strategy-group:${group.id}',
                            ),
                            label: group.values.name,
                            count: group.count,
                            checked: _groups.contains(group.id),
                            onChanged: !_editable
                                ? null
                                : () => setState(() {
                                    if (!_groups.remove(group.id)) {
                                      _groups.add(group.id);
                                    }
                                  }),
                          ),
                      ],
                    ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _fields(BuildContext context, _RuleStrategyForm form) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context).textTheme;
    final hint = theme.labelSmall?.copyWith(color: t.tertiary);
    return Form(
      key: _form,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 16,
        children: [
          if (form.devicePolicy)
            Text(
              '为设备选择一个固定代理节点。默认流量和 DNS 跟随此节点，设备规则中的直连域名白名单除外；'
              '节点不可用时不会自动切换到直连。仅在规则模式下生效。',
              style: theme.bodySmall?.copyWith(color: t.secondary),
            ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 6,
            children: [
              Text('业务规则 / 策略组名称', style: _subscriptionLabel(context)),
              _SubscriptionBox(child: AckwrapFlagText(form.name)),
              Text('名称与规则绑定固定，保存时由后端再次校正', style: hint),
            ],
          ),
          if (!form.devicePolicy)
            AckwrapFormColumns(
              columns: 2,
              minViewportWidth: 768,
              columnGap: 16,
              children: [
                AckwrapSelect<NodeGroupKind>(
                  fieldKey: const ValueKey('reference-strategy-kind'),
                  label: '切换方式',
                  value: _kind,
                  items: [
                    for (final kind in NodeGroupKind.values)
                      DropdownMenuItem(value: kind, child: Text(kind.option)),
                  ],
                  onChanged: !_editable
                      ? null
                      : (kind) {
                          if (kind != null) setState(() => _kind = kind);
                        },
                ),
                AckwrapSelect<RuleStrategySource>(
                  fieldKey: const ValueKey('reference-strategy-source'),
                  label: '节点来源',
                  value: _source,
                  items: [
                    for (final source in RuleStrategySource.values)
                      DropdownMenuItem(
                        value: source,
                        child: Text(source.label),
                      ),
                  ],
                  onChanged: !_editable
                      ? null
                      : (source) {
                          if (source != null) setState(() => _source = source);
                        },
                ),
                SourceGroupChoice(
                  key: const ValueKey('reference-strategy-enabled'),
                  label: '启用此代理策略',
                  checked: _enabled,
                  highlight: false,
                  onChanged: !_editable
                      ? null
                      : () => setState(() => _enabled = !_enabled),
                ),
              ],
            ),
          if (_auto) ...[
            DecoratedBox(
              decoration: BoxDecoration(
                color: t.accentWash,
                borderRadius: BorderRadius.circular(t.radiusMedium),
              ),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(
                  '测速地址与间隔统一使用“设置 → 常规功能 → 连通性测速”。',
                  style: theme.bodySmall?.copyWith(color: t.secondary),
                ),
              ),
            ),
            AckwrapField(
              label: '切换容差（ms）',
              child: TextFormField(
                key: const ValueKey('reference-strategy-tolerance'),
                controller: _tolerance,
                enabled: _editable,
                keyboardType: TextInputType.number,
                validator: (value) {
                  final tolerance = int.tryParse(value?.trim() ?? '');
                  return tolerance != null &&
                          tolerance >= 0 &&
                          tolerance <= 1000
                      ? null
                      : '请输入 0–1000 毫秒。';
                },
              ),
            ),
          ],
          if (!form.devicePolicy)
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 6,
              children: [
                Text('内置节点组', style: theme.titleSmall),
                SourceGroupChoice(
                  key: const ValueKey('reference-strategy-direct'),
                  label: '全球直连（DIRECT）  固定直连出口 · 仅限手动选择',
                  checked: _direct,
                  onChanged: !_editable || _auto
                      ? null
                      : () => setState(() => _includeDirect = !_includeDirect),
                ),
                Text('勾选后可在此业务策略中切换到直连；直连使用本机公网出口 IP，不参与自动测速。', style: hint),
              ],
            ),
          if (_manual) ...[
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: AckwrapActionButton(
                key: const ValueKey('reference-strategy-pick'),
                label: '手动选择节点（已选择 ${_nodes.length} 个）',
                onPressed: !_editable
                    ? null
                    : () => widget.pick(_nodes, (nodes) {
                        if (mounted) setState(() => _nodes = nodes);
                      }, single: form.devicePolicy),
              ),
            ),
            if (form.devicePolicy && _nodes.length != 1)
              Text('请只选择一个节点后保存。', style: hint),
          ] else
            _groupChoices(form.options),
          if (_error case final error?)
            AckwrapNotice(message: error, isError: true),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<_RuleStrategyForm>(
    future: _options,
    builder: (context, snapshot) {
      final loaded = snapshot.connectionState == ConnectionState.done;
      final options = loaded ? snapshot.data : null;
      return PopScope<bool>(
        canPop: !_saving,
        child: AckwrapDialog(
          size: AckwrapDialogSize.large,
          panelKey: const ValueKey('reference-strategy-dialog'),
          title: Text(
            options?.title ?? (widget.existing ? '编辑代理策略' : '配置代理策略'),
          ),
          focusClose: true,
          reserveScrollbarSpace: true,
          closable: !_saving,
          content: switch (options) {
            final value? => _fields(context, value),
            _ when !loaded => LinearProgressIndicator(
              semanticsLabel: widget.existing ? '正在读取代理策略' : '正在读取节点组和连通性测速设置',
            ),
            _ => AckwrapNotice(
              message: widget.existing
                  ? _ruleStrategyError(snapshot.error, '无法读取代理策略，请重试。')
                  : '无法读取节点组或连通性测速设置，请重试。',
              isError: true,
            ),
          },
          actions: [
            AckwrapActionButton(
              label: widget.existing && _requiresRefresh ? '关闭' : '取消',
              onPressed: _saving ? null : () => Navigator.of(context).pop(),
            ),
            if (options != null)
              AckwrapActionButton(
                key: const ValueKey('reference-strategy-save'),
                label: _saving ? '保存中…' : '保存',
                onPressed: _canSave(options) ? () => _save(options) : null,
              )
            else if (loaded)
              AckwrapActionButton(
                label: '重试',
                onPressed: () => setState(() => _options = _load()),
              ),
          ],
        ),
      );
    },
  );
}

String _ruleStrategyError(Object? error, String fallback) => switch (error) {
  RouteRuleChanged() ||
  ApiException(statusCode: 404 || 409) => '代理策略或绑定已变化，请关闭弹窗后重新打开。',
  RouteRuleWriteUnconfirmed() => '已提交，但未能读回确认代理策略。请关闭弹窗后核对草稿，不要重复提交。',
  ApiException(statusCode: 401 || 403) => '访问被拒绝，请检查连接设置中的 Token 或权限。',
  _ => fallback,
};
