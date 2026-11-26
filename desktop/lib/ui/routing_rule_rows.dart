part of 'routing_page.dart';

String _manualTypeLabel(ManualRouteType type) => switch (type) {
  ManualRouteType.domain => '完整域名',
  ManualRouteType.domainSuffix => '域名后缀',
  ManualRouteType.domainKeyword => '域名关键词',
  ManualRouteType.ipCidr => 'IP CIDR',
  ManualRouteType.processName => '进程名称',
  ManualRouteType.geoIp => 'GeoIP',
  ManualRouteType.geoSite => 'GeoSite',
  ManualRouteType.ruleSet => '规则集',
  ManualRouteType.mixed => '混合规则',
};

String _ruleName(DesktopRouteRule rule) => rule.isFinal ? '最终策略' : rule.name;

String _ruleTypeLabel(DesktopRouteRule rule) {
  if (rule.isFinal) return '最终规则';
  if (ManualRouteType.fromWireName(rule.ruleType) case final type?) {
    return _manualTypeLabel(type);
  }
  return switch (rule.ruleType) {
    'source_ip_cidr' => '设备规则（DNS 跟随）',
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

final _ruleMac = RegExp(
  r'^(?:[0-9a-f]{2}:){5}[0-9a-f]{2}$|^(?:[0-9a-f]{2}-){5}[0-9a-f]{2}$|^(?:[0-9a-f]{4}\.){2}[0-9a-f]{4}$',
  caseSensitive: false,
);

String _tableRuleType(DesktopRouteRule rule) {
  if (!rule.isDeviceRule) return rule.isFinal ? '最终规则' : rule.ruleType;
  final macs = rule.values.any(_ruleMac.hasMatch);
  final ips = rule.values.any((value) => !_ruleMac.hasMatch(value));
  final identity = [if (macs) 'MAC', if (ips) 'IP/CIDR'].join(' 或 ');
  return '设备${identity.isEmpty ? '' : ' $identity'} · DNS 跟随';
}

String _matchSummary(DesktopRouteRule rule) {
  if (rule.isFinal) return '未匹配流量';
  if (!rule.isDeviceRule) {
    return rule.values.isEmpty ? '无匹配值' : rule.values.join(', ');
  }
  final macs = rule.values.where(_ruleMac.hasMatch);
  final ips = rule.values.where((value) => !_ruleMac.hasMatch(value));
  final identity = [
    if (macs.isNotEmpty) 'MAC: ${macs.join(', ')}',
    if (ips.isNotEmpty) 'IP/CIDR: ${ips.join(', ')}',
  ].join(' 或 ');
  return [
    identity.isEmpty ? '无设备匹配值' : '$identity（任一命中）',
    if (rule.directDomains.isNotEmpty)
      '直连还需命中域名白名单（${rule.directDomains.length} 项）',
  ].join(' · ');
}

class _RoutingTable extends StatelessWidget {
  const _RoutingTable({
    required this.rows,
    required this.message,
    required this.onDetails,
    this.sort,
    this.onEdit,
    this.onEditStrategy,
    this.onToggle,
    this.onDelete,
  });

  final List<(int, DesktopRouteRule)> rows;
  final String message;
  final ValueChanged<DesktopRouteRule> onDetails;
  final ValueChanged<DesktopRouteRule>? onEdit,
      onEditStrategy,
      onToggle,
      onDelete;
  final TableRowReorder? sort;

  // The deployed fixed-layout column widths sum to 1200 px; a narrower
  // desktop viewport scrolls instead of compressing cells or pinning actions.
  static const _columns = [
    ('排序', 96),
    ('名称', 176),
    ('类型', 144),
    ('匹配值', 288),
    ('命中后动作', 128),
    ('状态', 80),
    ('操作', 288),
  ];

  Key _rowKey(int index) => ValueKey('routing-rule:${rows[index].$2.id}');

  Widget _rank(
    BuildContext context,
    int position,
    DesktopRouteRule rule,
    bool card,
  ) {
    final t = AckwrapTokens.of(context);
    return Flex(
      direction: card ? Axis.vertical : Axis.horizontal,
      mainAxisSize: MainAxisSize.min,
      spacing: 6,
      children: [
        SizedBox(
          width: card ? null : 24,
          child: Text('#${position + 1}', style: TextStyle(color: t.tertiary)),
        ),
        if (rule.fixedOrder)
          TableOrderLock(rule.isFinal ? '固定在末位' : '固定在首位')
        else if (sort case final controller?)
          TableOrderGrip(
            key: ValueKey('routing-order:${rule.id}'),
            sort: controller,
            id: rule.id,
            label: _ruleName(rule),
          ),
      ],
    );
  }

  Widget _name(BuildContext context, DesktopRouteRule rule) {
    final t = AckwrapTokens.of(context);
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 6,
      children: [
        if (rule.canEdit)
          AckwrapTableText(_ruleName(rule), strong: true)
        else
          Tooltip(
            message: _readOnlyLabel(rule),
            child: AckwrapFlagText(
              _ruleName(rule),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: t.text, fontWeight: FontWeight.w500),
            ),
          ),
        if (rule.isSystemRule)
          DecoratedBox(
            decoration: ShapeDecoration(
              color: t.buttonPrimary,
              shape: const StadiumBorder(),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              child: Text(
                '系统默认',
                style: TextStyle(
                  fontSize: 10,
                  height: 1.3,
                  color: t.buttonText,
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _type(
    BuildContext context,
    DesktopRouteRule rule, {
    bool card = false,
  }) {
    final t = AckwrapTokens.of(context);
    return Align(
      alignment: card
          ? AlignmentDirectional.centerEnd
          : AlignmentDirectional.centerStart,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: t.buttonFill,
          borderRadius: BorderRadius.circular(4),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: AckwrapTableText(_tableRuleType(rule)),
        ),
      ),
    );
  }

  Widget _status(DesktopRouteRule rule) => Align(
    alignment: AlignmentDirectional.centerStart,
    child: Tooltip(
      message: !rule.canEdit
          ? _readOnlyLabel(rule)
          : rule.enabled
          ? '停用规则'
          : '启用规则',
      child: AckwrapActionButton(
        key: rule.canEdit ? ValueKey('routing-toggle:${rule.id}') : null,
        label: rule.enabled ? '启用' : '停用',
        size: AckwrapButtonSize.row,
        variant: rule.enabled
            ? AckwrapButtonVariant.successAction
            : AckwrapButtonVariant.secondary,
        onPressed: !rule.canEdit || onToggle == null
            ? null
            : () => onToggle!(rule),
      ),
    ),
  );

  Widget _actions(DesktopRouteRule rule) => Wrap(
    spacing: 8,
    runSpacing: 6,
    children: [
      if (rule.canEdit)
        AckwrapActionButton(
          key: ValueKey('routing-edit:${rule.id}'),
          label: '编辑',
          icon: Icons.edit_outlined,
          size: AckwrapButtonSize.row,
          onPressed: onEdit == null ? null : () => onEdit!(rule),
        ),
      if (rule.canEditStrategy)
        AckwrapActionButton(
          key: ValueKey('routing-edit-strategy:${rule.id}'),
          label: '编辑策略',
          icon: Icons.tune,
          size: AckwrapButtonSize.row,
          onPressed: onEditStrategy == null
              ? null
              : () => onEditStrategy!(rule),
        ),
      if (rule.canDelete)
        AckwrapActionButton(
          key: ValueKey('routing-delete:${rule.id}'),
          label: '删除',
          icon: Icons.delete_outline,
          size: AckwrapButtonSize.row,
          variant: AckwrapButtonVariant.dangerAction,
          onPressed: onDelete == null ? null : () => onDelete!(rule),
        ),
      AckwrapActionButton(
        key: ValueKey('routing-details:${rule.id}'),
        label: '查看',
        icon: Icons.visibility_outlined,
        size: AckwrapButtonSize.row,
        onPressed: () => onDetails(rule),
      ),
    ],
  );

  Widget _action(DesktopRouteRule rule) => AckwrapTableText(
    rule.isFinal ? rule.outbound : _ruleActionLabel(rule.outbound),
  );

  @override
  Widget build(BuildContext context) => AckwrapTable(
    key: const ValueKey('routing-table'),
    columns: _columns,
    minimumWidth: 1200,
    minimumRowHeight: 44,
    cellInset: 12,
    cardViewportWidth: 640,
    shrinkWrap: true,
    rowCount: rows.length,
    rowKey: _rowKey,
    wrapRow: sort == null
        ? null
        : (_, index, row) => sort!.dropTarget(rows[index].$2.id, row),
    empty: _RoutingEmptyRow(message),
    cells: (context, index) {
      final (position, rule) = rows[index];
      return [
        _rank(context, position, rule, false),
        _name(context, rule),
        _type(context, rule),
        AckwrapTableText(_matchSummary(rule)),
        _action(rule),
        _status(rule),
        _actions(rule),
      ];
    },
    compactRow: (context, index) {
      final (position, rule) = rows[index];
      return _RoutingRuleCard(
        key: _rowKey(index),
        rank: _rank(context, position, rule, true),
        name: _name(context, rule),
        type: _type(context, rule, card: true),
        match: AckwrapTableText(_matchSummary(rule)),
        action: _action(rule),
        status: _status(rule),
        actions: _actions(rule),
      );
    },
  );
}

class _RoutingEmptyRow extends StatelessWidget {
  const _RoutingEmptyRow(this.message);

  final String message;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 32),
    child: Text(
      message,
      textAlign: TextAlign.center,
      style: Theme.of(context).textTheme.bodySmall,
    ),
  );
}

class _RoutingRuleCard extends StatelessWidget {
  const _RoutingRuleCard({
    super.key,
    required this.rank,
    required this.name,
    required this.type,
    required this.match,
    required this.action,
    required this.status,
    required this.actions,
  });

  final Widget rank, name, type, match, action, status, actions;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final scale = MediaQuery.textScalerOf(context);
    Widget label(String text) =>
        Text(text, style: TextStyle(fontSize: 10, color: t.tertiary));
    return DecoratedBox(
      decoration: BoxDecoration(
        color: t.inset,
        borderRadius: BorderRadius.circular(t.radiusLarge),
        border: Border.all(color: t.line),
      ),
      child: Padding(
        padding: const EdgeInsets.all(13),
        child: DefaultTextStyle.merge(
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(color: t.secondary),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 8,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 12,
                children: [
                  SizedBox(
                    width: t.controlHeight(scale.scale(32)),
                    child: rank,
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: 8,
                      children: [
                        Row(
                          spacing: 8,
                          children: [
                            Expanded(child: name),
                            ConstrainedBox(
                              constraints: BoxConstraints(
                                maxWidth: scale.scale(124),
                              ),
                              child: type,
                            ),
                          ],
                        ),
                        Row(
                          spacing: 7,
                          children: [
                            label('匹配'),
                            Expanded(child: match),
                          ],
                        ),
                        Row(
                          spacing: 7,
                          children: [
                            label('动作'),
                            Expanded(child: action),
                            label('状态'),
                            status,
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              DecoratedBox(
                decoration: BoxDecoration(
                  border: Border(top: BorderSide(color: t.line)),
                ),
                child: Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: actions,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RuleDetails extends StatelessWidget {
  const _RuleDetails({required this.rule});

  final DesktopRouteRule rule;

  @override
  Widget build(BuildContext context) {
    final values = rule.isFinal
        ? '未匹配流量'
        : rule.values.isEmpty
        ? '—'
        : rule.values.join('\n');
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context);
    final style = theme.textTheme.bodyMedium;
    Widget field(
      String label,
      String value, {
      bool mono = false,
      bool long = false,
    }) => DecoratedBox(
      decoration: BoxDecoration(
        color: t.base,
        borderRadius: BorderRadius.circular(t.radiusSmall),
        border: long ? Border.all(color: t.border) : null,
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: long ? 8 : 4,
          children: [
            Text(label, style: style?.copyWith(color: t.tertiary)),
            SelectableText(
              value,
              key: long ? ValueKey(label) : null,
              style: (long ? theme.textTheme.bodySmall : style)?.copyWith(
                fontFamily: mono ? 'monospace' : null,
                height: long ? 5 / 3 : null,
              ),
            ),
          ],
        ),
      ),
    );
    return AckwrapDialog(
      size: AckwrapDialogSize.large,
      panelKey: const ValueKey('routing-rule-detail-panel'),
      title: AckwrapFlagText(
        '规则详情：${_ruleName(rule)}',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      focusClose: true,
      reserveScrollbarSpace: true,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 16,
        children: [
          AckwrapFormColumns(
            columns: 2,
            minViewportWidth: 768,
            columnGap: 16,
            rowGap: 16,
            children: [
              field('类型', rule.isFinal ? '最终规则' : rule.ruleType, mono: true),
              field('命中后动作', rule.outbound, mono: true),
              field('状态', rule.enabled ? '启用' : '停用'),
              field('排序 / 反向', '${rule.priority} / ${rule.invert ? '是' : '否'}'),
            ],
          ),
          field('匹配值', values, mono: true, long: true),
          if (rule.directDomains.isNotEmpty)
            field(
              '直连域名白名单',
              rule.directDomains.join('\n'),
              mono: true,
              long: true,
            ),
          if (!rule.canEdit)
            Text(
              '${_readOnlyLabel(rule)}，在桌面端不可修改。',
              style: theme.textTheme.bodySmall?.copyWith(color: t.tertiary),
            ),
        ],
      ),
    );
  }
}
