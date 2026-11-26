import 'dart:async';

import 'package:flutter/material.dart';

import '../ackwrap_api.dart' show ApiException;
import '../routing_api.dart';
import 'shared.dart';

part 'routing_rule_editor.dart';
part 'routing_rule_rows.dart';
part 'routing_subscriptions.dart';

class RoutingPage extends StatefulWidget {
  const RoutingPage({
    super.key,
    required this.api,
    this.refreshRevision = 0,
    this.onOpenConfiguration,
  });

  final RoutingApi api;
  final int refreshRevision;
  final VoidCallback? onOpenConfiguration;

  @override
  State<RoutingPage> createState() => _RoutingPageState();
}

enum _RuleStatus {
  all('全部状态'),
  enabled('已启用'),
  disabled('已停用');

  const _RuleStatus(this.label);
  final String label;
}

typedef _RoutingNotice = ({String message, bool isError});

class _RoutingPageState extends State<RoutingPage> {
  List<DesktopRouteRule>? _rules;
  String? _loadError;
  _RoutingNotice? _notice;
  String _keyword = '';
  String _typeFilter = '';
  _RuleStatus _statusFilter = _RuleStatus.all;
  bool _reading = false;
  bool _writing = false;
  bool _dialogOpen = false;
  bool _refreshQueued = false;
  int _connectionRevision = 0;
  Route<Object?>? _dialogRoute;

  bool get _busy => _reading || _writing || _dialogOpen;
  bool get _canWrite => !_busy && _rules != null && _loadError == null;

  @override
  void initState() {
    super.initState();
    _requestRefresh();
  }

  @override
  void didUpdateWidget(RoutingPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.api, widget.api)) {
      _connectionRevision++;
      _rules = null;
      _loadError = null;
      _notice = null;
      _reading = false;
      _writing = false;
      _dismissDialog();
      _requestRefresh();
    } else if (oldWidget.refreshRevision != widget.refreshRevision) {
      _requestRefresh();
    }
  }

  @override
  void dispose() {
    _dismissDialog();
    super.dispose();
  }

  bool _isCurrent(int revision) => mounted && revision == _connectionRevision;

  void _requestRefresh() {
    _refreshQueued = true;
    _flushRefresh();
  }

  void _flushRefresh() {
    if (!_refreshQueued || _busy) return;
    _refreshQueued = false;
    setState(() => _reading = true);
    unawaited(_load(widget.api, _connectionRevision));
  }

  Future<void> _load(RoutingApi api, int revision) async {
    List<DesktopRouteRule>? rules;
    String? error;
    try {
      rules = await api.listRules();
    } catch (failure) {
      error = _safeRoutingError(failure, '无法读取路由规则，请刷新重试。');
    }
    if (!_isCurrent(revision)) return;
    setState(() {
      if (rules != null) _rules = rules;
      _loadError = error;
      _reading = false;
    });
    _flushRefresh();
  }

  Future<void> _withDialog<T>(
    Widget Function(BuildContext, int) builder, {
    bool barrierDismissible = true,
    Future<void> Function(int, T?)? onClose,
  }) async {
    if (_dialogOpen) return;
    final revision = _connectionRevision;
    final navigator = Navigator.of(context, rootNavigator: true);
    final route = DialogRoute<T>(
      context: context,
      themes: InheritedTheme.capture(from: context, to: navigator.context),
      barrierDismissible: barrierDismissible,
      builder: (context) => builder(context, revision),
    );
    _dialogRoute = route;
    setState(() => _dialogOpen = true);
    try {
      final result = await navigator.push(route);
      if (_isCurrent(revision)) await onClose?.call(revision, result);
    } finally {
      if (identical(_dialogRoute, route)) _dialogRoute = null;
      if (mounted) {
        setState(() => _dialogOpen = false);
        _flushRefresh();
      }
    }
  }

  void _dismissDialog() {
    final route = _dialogRoute;
    _dialogRoute = null;
    if (route == null) return;
    // A route may belong to the old API even when the workbench is rebuilt
    // in place. Remove its match values and unsaved edits from view.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final navigator = route.navigator;
      if (navigator != null && navigator.mounted && route.isActive) {
        navigator.removeRoute(route);
      }
    });
  }

  Future<String?> _write(
    int revision,
    Future<void> Function() action, {
    required String success,
    required String failure,
  }) async {
    if (!_isCurrent(revision)) return '连接已切换，请关闭窗口后重试。';
    if (_writing) return '上一项操作尚未完成。';
    setState(() {
      _writing = true;
      _notice = null;
    });
    try {
      await action();
      if (!_isCurrent(revision)) return '连接已切换，请关闭窗口后重试。';
      setState(() => _notice = (message: success, isError: false));
      return null;
    } catch (error) {
      return _safeRoutingError(error, failure);
    } finally {
      if (_isCurrent(revision)) {
        setState(() => _writing = false);
        // The server may renumber priorities, even for rows we didn't edit.
        // On uncertain outcomes, read back rather than retrying a write.
        _requestRefresh();
      }
    }
  }

  Future<void> _edit([DesktopRouteRule? rule]) async {
    if (!_canWrite || (rule != null && !rule.canEdit)) return;
    final api = widget.api;
    await _withDialog<bool>(
      (_, revision) => _RuleEditor(
        existing: rule,
        onSave: (draft) => _write(
          revision,
          () => rule == null
              ? api.createRule(draft)
              : api.updateRule(rule, draft),
          success: rule == null ? '规则草稿已添加，尚未生效。' : '规则草稿已更新，尚未生效。',
          failure: '未能确认规则已保存，请检查名称和匹配值，或关闭后刷新列表。',
        ),
      ),
      barrierDismissible: false,
    );
  }

  Future<void> _toggle(DesktopRouteRule rule) async {
    if (!_canWrite || !rule.canEdit) return;
    final api = widget.api;
    final revision = _connectionRevision;
    final enabled = !rule.enabled;
    final error = await _write(
      revision,
      () => api.setEnabled(rule, enabled),
      success: enabled ? '已在草稿中启用规则，尚未生效。' : '已在草稿中停用规则，尚未生效。',
      failure: '未能确认规则状态已更新，请刷新后重试。',
    );
    _showWriteError(revision, error);
  }

  Future<void> _delete(DesktopRouteRule rule) async {
    if (!_canWrite || !rule.canEdit) return;
    final api = widget.api;
    await _withDialog<bool>(
      (_, _) => _DeleteRuleDialog(rule: rule),
      onClose: (revision, confirmed) async {
        if (confirmed != true) return;
        final error = await _write(
          revision,
          () => api.deleteRule(rule),
          success: '规则已从草稿中删除，当前配置未改变。',
          failure: '未能确认规则已删除，请刷新列表后重试。',
        );
        _showWriteError(revision, error);
      },
    );
  }

  void _showWriteError(int revision, String? error) {
    if (error != null && _isCurrent(revision)) {
      setState(() => _notice = (message: error, isError: true));
    }
  }

  Future<void> _details(DesktopRouteRule rule) =>
      _withDialog<void>((_, _) => _RuleDetails(rule: rule));

  Future<void> _subscriptions() {
    final api = widget.api;
    return _withDialog<void>((_, _) => _RuleSubscriptionsDialog(api: api));
  }

  bool _matches(DesktopRouteRule rule) {
    if (_statusFilter != _RuleStatus.all &&
        rule.enabled != (_statusFilter == _RuleStatus.enabled)) {
      return false;
    }
    if (_typeFilter == 'other'
        ? rule.manualType != null
        : _typeFilter.isNotEmpty && rule.ruleType != _typeFilter) {
      return false;
    }
    if (_keyword.isEmpty) return true;
    bool contains(String value) => value.toLowerCase().contains(_keyword);
    return [
          rule.name,
          _ruleName(rule),
          rule.ruleType,
          _ruleTypeLabel(rule),
          rule.outbound,
          _ruleActionLabel(rule.outbound),
        ].any(contains) ||
        rule.values.any(contains) ||
        rule.directDomains.any(contains);
  }

  @override
  Widget build(BuildContext context) {
    final rules = _rules;
    final visible =
        rules?.indexed.where((entry) => _matches(entry.$2)).toList() ?? [];
    final error = _loadError;
    return Column(
      children: [
        SizedBox(
          height: 3,
          child: _reading || _writing
              ? LinearProgressIndicator(
                  semanticsLabel: _writing ? '正在保存规则草稿' : '正在读取路由规则',
                )
              : null,
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final inset = constraints.maxWidth >= 720 ? 24.0 : 12.0;
              return CustomScrollView(
                key: const ValueKey('routing-scroll'),
                slivers: [
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(inset, 13, inset, 10),
                    sliver: SliverToBoxAdapter(
                      child: _RoutingHeader(
                        onOpenConfiguration: widget.onOpenConfiguration,
                        busy: _writing || _dialogOpen,
                      ),
                    ),
                  ),
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(inset, 0, inset, 10),
                    sliver: SliverToBoxAdapter(
                      child: _RoutingToolbar(
                        visibleCount: rules == null ? null : visible.length,
                        totalCount: rules?.length,
                        status: _statusFilter,
                        type: _typeFilter,
                        onSearch: (text) => setState(() {
                          _keyword = text.trim().toLowerCase();
                        }),
                        onStatusChanged: (value) =>
                            setState(() => _statusFilter = value),
                        onTypeChanged: (value) =>
                            setState(() => _typeFilter = value),
                        onRefresh: _busy ? null : _requestRefresh,
                        onCreate: _canWrite ? _edit : null,
                        onSubscriptions: _writing || _dialogOpen
                            ? null
                            : _subscriptions,
                      ),
                    ),
                  ),
                  if (error != null)
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(inset, 0, inset, 10),
                      sliver: SliverToBoxAdapter(
                        child: InlineNotice(
                          message: rules == null
                              ? error
                              : '$error 下方为上次结果，暂不可修改。',
                          isError: true,
                        ),
                      ),
                    ),
                  if (rules == null && error == null)
                    const SliverToBoxAdapter(
                      child: PagePlaceholder(message: '正在读取路由规则…'),
                    )
                  else if (rules != null && visible.isEmpty)
                    SliverToBoxAdapter(
                      child: PagePlaceholder(
                        icon: rules.isEmpty
                            ? Icons.alt_route_rounded
                            : Icons.search_off,
                        message: rules.isEmpty ? '暂无路由规则' : '没有符合当前筛选条件的规则',
                      ),
                    ),
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(inset, 0, inset, 12),
                    sliver: SliverList.builder(
                      itemCount: visible.length,
                      itemBuilder: (_, index) {
                        final (position, rule) = visible[index];
                        final editable = _canWrite && rule.canEdit;
                        return _RuleRow(
                          key: ValueKey('routing-rule:${rule.id}'),
                          position: position + 1,
                          rule: rule,
                          onDetails: _dialogOpen ? null : () => _details(rule),
                          onEdit: editable ? () => _edit(rule) : null,
                          onToggle: editable ? () => _toggle(rule) : null,
                          onDelete: editable ? () => _delete(rule) : null,
                        );
                      },
                    ),
                  ),
                ],
              );
            },
          ),
        ),
        if (_notice case final notice?)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: InlineNotice(
              message: notice.message,
              isError: notice.isError,
              onDismiss: () => setState(() => _notice = null),
            ),
          ),
      ],
    );
  }
}

String _safeRoutingError(Object error, String fallback) => switch (error) {
  RouteRuleChanged() => '规则已变化或不可修改，请关闭对话框（如有）并刷新列表。',
  ApiException(statusCode: 401) => '访问被拒绝，请检查连接设置中的 Token。',
  ApiException(statusCode: 403) => '服务拒绝了此操作，请检查连接权限或规则是否受保护。',
  ApiException(statusCode: 404) => '服务未找到对应功能或规则，请刷新列表并检查后端版本。',
  ApiException(statusCode: 409) => '规则名称与已有规则或策略冲突，请换一个名称。',
  TimeoutException() => '本机服务响应超时。$fallback',
  _ => fallback,
};

class _RoutingHeader extends StatelessWidget {
  const _RoutingHeader({required this.busy, this.onOpenConfiguration});

  final bool busy;
  final VoidCallback? onOpenConfiguration;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      color: Color.alphaBlend(
        colors.primary.withValues(alpha: 0.07),
        colors.surface,
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.primaryContainer,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(9),
                    child: Icon(
                      Icons.alt_route_rounded,
                      color: colors.onPrimaryContainer,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    '草稿与生效',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              '规则修改只保存为草稿，不改变当前流量和防泄漏范围。请在「配置生成」中生成并保存，再「重载配置」才会应用。',
              style: TextStyle(color: colors.onSurfaceVariant),
            ),
            if (onOpenConfiguration case final open?) ...[
              const SizedBox(height: 4),
              TextButton.icon(
                onPressed: busy ? null : open,
                icon: const Icon(Icons.description_outlined),
                label: const Text('前往配置生成'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _RoutingToolbar extends StatelessWidget {
  const _RoutingToolbar({
    required this.visibleCount,
    required this.totalCount,
    required this.status,
    required this.type,
    required this.onSearch,
    required this.onStatusChanged,
    required this.onTypeChanged,
    this.onRefresh,
    this.onCreate,
    this.onSubscriptions,
  });

  final int? visibleCount, totalCount;
  final _RuleStatus status;
  final String type;
  final ValueChanged<String> onSearch, onTypeChanged;
  final ValueChanged<_RuleStatus> onStatusChanged;
  final VoidCallback? onRefresh, onCreate, onSubscriptions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('代理路由与设备规则', style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              '可编辑普通直连或阻断规则。系统、设备及高级规则仅供查看，可按需在 Ackwrap WebUI 管理。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                FilledButton.icon(
                  onPressed: onCreate,
                  icon: const Icon(Icons.add_rounded),
                  label: const Text('自定义规则'),
                ),
                OutlinedButton.icon(
                  onPressed: onRefresh,
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('刷新规则'),
                ),
                OutlinedButton.icon(
                  onPressed: onSubscriptions,
                  icon: const Icon(Icons.cloud_outlined),
                  label: const Text('规则订阅'),
                ),
              ],
            ),
            const SizedBox(height: 10),
            LayoutBuilder(
              builder: (context, constraints) {
                final width = constraints.maxWidth;
                final filterWidth = width >= 308 ? 150.0 : width;
                return Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    SizedBox(
                      width: width >= 560
                          ? width - 2 * (filterWidth + 8)
                          : width,
                      child: TextField(
                        key: const ValueKey('routing-search'),
                        onChanged: onSearch,
                        autocorrect: false,
                        enableSuggestions: false,
                        enableIMEPersonalizedLearning: false,
                        decoration: const InputDecoration(
                          labelText: '搜索名称或匹配值',
                          prefixIcon: Icon(Icons.search_rounded),
                        ),
                      ),
                    ),
                    SizedBox(
                      width: filterWidth,
                      child: DropdownButtonFormField<_RuleStatus>(
                        key: const ValueKey('routing-status-filter'),
                        initialValue: status,
                        isExpanded: true,
                        decoration: const InputDecoration(labelText: '状态'),
                        items: [
                          for (final item in _RuleStatus.values)
                            DropdownMenuItem(
                              value: item,
                              child: Text(item.label),
                            ),
                        ],
                        onChanged: (value) {
                          if (value != null) onStatusChanged(value);
                        },
                      ),
                    ),
                    SizedBox(
                      width: filterWidth,
                      child: DropdownButtonFormField<String>(
                        key: const ValueKey('routing-type-filter'),
                        initialValue: type,
                        isExpanded: true,
                        decoration: const InputDecoration(labelText: '匹配类型'),
                        items: [
                          const DropdownMenuItem(
                            value: '',
                            child: Text('全部类型'),
                          ),
                          for (final item in ManualRouteType.values)
                            DropdownMenuItem(
                              value: item.wireName,
                              child: Text(_manualTypeLabel(item)),
                            ),
                          const DropdownMenuItem(
                            value: 'other',
                            child: Text('其他类型'),
                          ),
                        ],
                        onChanged: (value) {
                          if (value != null) onTypeChanged(value);
                        },
                      ),
                    ),
                  ],
                );
              },
            ),
            if (visibleCount != null) ...[
              const SizedBox(height: 8),
              Text(
                '显示 $visibleCount / $totalCount 条',
                style: theme.textTheme.bodySmall,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
