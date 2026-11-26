part of 'routing_page.dart';

String _manualTypeLabel(ManualRouteType type) => switch (type) {
  ManualRouteType.domain => '完整域名',
  ManualRouteType.domainSuffix => '域名后缀',
  ManualRouteType.domainKeyword => '域名关键词',
  ManualRouteType.ipCidr => 'IP CIDR',
};

String _ruleName(DesktopRouteRule rule) => rule.isFinal ? '最终策略' : rule.name;

String _ruleTypeLabel(DesktopRouteRule rule) {
  if (rule.isFinal) return '最终规则';
  if (rule.manualType case final type?) return _manualTypeLabel(type);
  return switch (rule.ruleType) {
    'source_ip_cidr' => '设备规则（DNS 跟随）',
    'process_name' => '进程名称',
    'geoip' => 'GeoIP',
    'geosite' => 'GeoSite',
    'rule_set' => '规则集',
    'mixed' => '混合规则',
    '' => '未知类型',
    final type => type,
  };
}

String _ruleActionLabel(String outbound) => switch (outbound) {
  'direct' => '直连 direct',
  'block' => '阻断 block',
  'proxy' => '策略 proxy',
  'bypass' => '内核绕过 bypass',
  'reject' => '阻断 reject',
  '' => '未知动作',
  _ => outbound,
};

String _readOnlyLabel(DesktopRouteRule rule) {
  if (rule.isSystemRule) return '系统 · 只读';
  if (rule.isDeviceRule) return '设备保护 · 只读';
  return '高级 · 只读';
}

class _RuleRow extends StatelessWidget {
  const _RuleRow({
    super.key,
    required this.position,
    required this.rule,
    this.onDetails,
    this.onEdit,
    this.onToggle,
    this.onDelete,
  });

  final int position;
  final DesktopRouteRule rule;
  final VoidCallback? onDetails, onEdit, onToggle, onDelete;

  String get _matchSummary {
    if (rule.isFinal) return '未匹配流量';
    if (rule.values.isEmpty) return '无匹配值';
    final first = rule.values.take(3).join('、');
    final remaining = rule.values.length - 3;
    return remaining > 0 ? '$first 等 ${rule.values.length} 项' : first;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final identity = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('#$position', style: muted),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                _ruleName(rule),
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        if (!rule.canEdit) ...[
          const SizedBox(height: 4),
          StatusPill(label: _readOnlyLabel(rule), icon: Icons.lock_outline),
        ],
      ],
    );
    final summary = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '${_ruleTypeLabel(rule)} · ${_ruleActionLabel(rule.outbound)}'
          '${rule.invert ? ' · 反向匹配' : ''}',
          style: muted,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: 3),
        Text('匹配：$_matchSummary', maxLines: 2, overflow: TextOverflow.ellipsis),
      ],
    );
    return Card(
      margin: const EdgeInsets.only(bottom: 6),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final wide =
                constraints.maxWidth >=
                MediaQuery.textScalerOf(context).scale(730);
            final controls = Wrap(
              alignment: wide ? WrapAlignment.end : WrapAlignment.start,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 2,
              children: [
                StatusPill(
                  label: rule.enabled ? '已启用' : '已停用',
                  icon: rule.enabled
                      ? Icons.check_circle_outline
                      : Icons.remove_circle_outline,
                  highlight: rule.enabled,
                ),
                if (rule.canEdit)
                  TextButton(
                    key: ValueKey('routing-toggle:${rule.id}'),
                    onPressed: onToggle,
                    child: Text(rule.enabled ? '停用' : '启用'),
                  ),
                _RoutingIconButton(
                  key: ValueKey('routing-details:${rule.id}'),
                  tooltip: '查看规则',
                  icon: Icons.visibility_outlined,
                  onPressed: onDetails,
                ),
                if (rule.canEdit) ...[
                  _RoutingIconButton(
                    key: ValueKey('routing-edit:${rule.id}'),
                    tooltip: '编辑规则',
                    icon: Icons.edit_outlined,
                    onPressed: onEdit,
                  ),
                  _RoutingIconButton(
                    key: ValueKey('routing-delete:${rule.id}'),
                    tooltip: '删除规则',
                    icon: Icons.delete_outline,
                    onPressed: onDelete,
                  ),
                ],
              ],
            );
            if (!wide) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  identity,
                  const SizedBox(height: 5),
                  summary,
                  const SizedBox(height: 4),
                  controls,
                ],
              );
            }
            return Row(
              children: [
                Expanded(flex: 2, child: identity),
                const SizedBox(width: 12),
                Expanded(flex: 3, child: summary),
                const SizedBox(width: 12),
                controls,
              ],
            );
          },
        ),
      ),
    );
  }
}

class _RoutingIconButton extends StatelessWidget {
  const _RoutingIconButton({
    super.key,
    required this.tooltip,
    required this.icon,
    this.onPressed,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    visualDensity: VisualDensity.compact,
    onPressed: onPressed,
    icon: Icon(icon, size: 19),
  );
}

class _RuleDetails extends StatelessWidget {
  const _RuleDetails({required this.rule});

  final DesktopRouteRule rule;

  @override
  Widget build(BuildContext context) {
    final values = rule.isFinal
        ? '未匹配流量'
        : rule.values.isEmpty
        ? '无匹配值'
        : rule.values.join('\n');
    return AlertDialog(
      scrollable: true,
      title: const Text('规则详情'),
      content: SizedBox(
        width: 480,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            SelectableText(
              _ruleName(rule),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text('匹配类型：${_ruleTypeLabel(rule)}'),
            Text('命中后动作：${_ruleActionLabel(rule.outbound)}'),
            Text('草稿状态：${rule.enabled ? '已启用' : '已停用'}'),
            Text('优先级：${rule.priority} · 反向：${rule.invert ? '是' : '否'}'),
            if (!rule.canEdit) Text('${_readOnlyLabel(rule)}，在桌面端不可修改。'),
            const Divider(height: 20),
            const Text('匹配值'),
            const SizedBox(height: 4),
            SelectableText(values),
            if (rule.directDomains.isNotEmpty) ...[
              const Divider(height: 20),
              const Text('直连域名白名单'),
              const SizedBox(height: 4),
              SelectableText(rule.directDomains.join('\n')),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}
