part of 'routing_page.dart';

class _NewRuleStrategy extends StatefulWidget {
  const _NewRuleStrategy({
    required this.name,
    required this.load,
    required this.onSave,
    required this.pick,
  });

  final String name;
  final Future<RuleReferenceOptions> Function() load;
  final Future<void> Function(RuleReferenceStrategy, RuleReferenceOptions)
  onSave;
  final Future<void> Function(Set<String>, ValueChanged<Set<String>>) pick;

  @override
  State<_NewRuleStrategy> createState() => _NewRuleStrategyState();
}

class _NewRuleStrategyState extends State<_NewRuleStrategy> {
  final _form = GlobalKey<FormState>();
  final _tolerance = TextEditingController(text: '100');
  final _groups = <int>{};
  Set<String> _nodes = {};
  late Future<RuleReferenceOptions> _options = widget.load();
  String _search = '';
  var _kind = NodeGroupKind.selector;
  var _source = RuleStrategySource.nodeGroups;
  bool _enabled = true, _includeDirect = false, _saving = false;
  bool _requiresRefresh = false;
  String? _error;

  bool get _auto => _kind == NodeGroupKind.urltest;
  bool get _manual => _source == RuleStrategySource.manual;
  bool get _direct => !_auto && _includeDirect;
  bool get _canSave =>
      !_saving &&
      !_requiresRefresh &&
      (_direct || (_manual ? _nodes.isNotEmpty : _groups.isNotEmpty));

  @override
  void dispose() {
    _tolerance.dispose();
    super.dispose();
  }

  Future<void> _save(RuleReferenceOptions options) async {
    if (!_canSave || !_form.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.onSave((
        kind: _kind,
        source: _source,
        groupIds: {..._groups},
        nodeUids: {..._nodes},
        includeDirect: _direct,
        enabled: _enabled,
        tolerance: _auto ? int.parse(_tolerance.text.trim()) : 100,
      ), options);
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _requiresRefresh =
            error is RuleSubscriptionChanged ||
            error is RouteRuleChanged ||
            error is RouteRuleWriteUnconfirmed ||
            _subscriptionWriteUncertain(error);
        _error = _ruleSubscriptionError(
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
        .where((group) => group.values.name.toLowerCase().contains(_search))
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
                  onPressed: _saving || visible.isEmpty
                      ? null
                      : () => setState(() {
                          _groups
                            ..clear()
                            ..addAll(visible.map((group) => group.id));
                        }),
                ),
                AckwrapActionButton(
                  label: '清空',
                  onPressed: _saving || _groups.isEmpty
                      ? null
                      : () => setState(_groups.clear),
                ),
              ],
            ),
          ],
        ),
        TextField(
          key: const ValueKey('reference-strategy-search'),
          enabled: !_saving,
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
                            onChanged: _saving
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

  Widget _fields(BuildContext context, RuleReferenceOptions options) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context).textTheme;
    final hint = theme.labelSmall?.copyWith(color: t.tertiary);
    return Form(
      key: _form,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 16,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 6,
            children: [
              Text('业务规则 / 策略组名称', style: _subscriptionLabel(context)),
              _SubscriptionBox(child: Text(widget.name)),
              Text('名称与规则绑定固定，保存时由后端再次校正', style: hint),
            ],
          ),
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
                onChanged: _saving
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
                    DropdownMenuItem(value: source, child: Text(source.label)),
                ],
                onChanged: _saving
                    ? null
                    : (source) {
                        if (source != null) setState(() => _source = source);
                      },
              ),
              SourceGroupChoice(
                label: '启用此代理策略',
                checked: _enabled,
                highlight: false,
                onChanged: _saving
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
                enabled: !_saving,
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
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 6,
            children: [
              Text('内置节点组', style: theme.titleSmall),
              SourceGroupChoice(
                label: '全球直连（DIRECT）  固定直连出口 · 仅限手动选择',
                checked: _direct,
                onChanged: _saving || _auto
                    ? null
                    : () => setState(() => _includeDirect = !_includeDirect),
              ),
              Text('勾选后可在此业务策略中切换到直连；直连使用本机公网出口 IP，不参与自动测速。', style: hint),
            ],
          ),
          if (_manual)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: AckwrapActionButton(
                key: const ValueKey('reference-strategy-pick'),
                label: '手动选择节点（已选择 ${_nodes.length} 个）',
                onPressed: _saving
                    ? null
                    : () => widget.pick(_nodes, (nodes) {
                        if (mounted) setState(() => _nodes = nodes);
                      }),
              ),
            )
          else
            _groupChoices(options),
          if (_error case final error?)
            AckwrapNotice(message: error, isError: true),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<RuleReferenceOptions>(
    future: _options,
    builder: (context, snapshot) {
      final loaded = snapshot.connectionState == ConnectionState.done;
      final options = loaded ? snapshot.data : null;
      return PopScope<bool>(
        canPop: !_saving,
        child: AckwrapDialog(
          size: AckwrapDialogSize.large,
          panelKey: const ValueKey('reference-strategy-dialog'),
          title: const Text('配置代理策略'),
          focusClose: true,
          reserveScrollbarSpace: true,
          closable: !_saving,
          content: switch (options) {
            final value? => _fields(context, value),
            _ when !loaded => const LinearProgressIndicator(
              semanticsLabel: '正在读取节点组和连通性测速设置',
            ),
            _ => const AckwrapNotice(
              message: '无法读取节点组或连通性测速设置，请重试。',
              isError: true,
            ),
          },
          actions: [
            AckwrapActionButton(
              label: '取消',
              onPressed: _saving ? null : () => Navigator.of(context).pop(),
            ),
            if (options != null)
              AckwrapActionButton(
                key: const ValueKey('reference-strategy-save'),
                label: _saving ? '保存中…' : '保存',
                onPressed: _canSave ? () => _save(options) : null,
              )
            else if (loaded)
              AckwrapActionButton(
                label: '重试',
                onPressed: () => setState(() => _options = widget.load()),
              ),
          ],
        ),
      );
    },
  );
}
