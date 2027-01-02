part of 'routing_page.dart';

String _manualTypeLabel(ManualRouteType type) => switch (type) {
  ManualRouteType.domain => strings.fullDomainName,
  ManualRouteType.domainSuffix => strings.domainSuffix,
  ManualRouteType.domainKeyword => strings.domainNameKeywords,
  ManualRouteType.ipCidr => 'IP CIDR',
  ManualRouteType.processName => strings.processName,
  ManualRouteType.geoIp => 'GeoIP',
  ManualRouteType.geoSite => 'GeoSite',
  ManualRouteType.ruleSet => strings.ruleSets,
  ManualRouteType.mixed => strings.mixedRules,
};

String _ruleName(DesktopRouteRule rule) {
  if (rule.isFinal) return strings.finalStrategy;
  if (rule.isAdBlock) return strings.adBlocking;
  return rule.name;
}

String _ruleTypeLabel(DesktopRouteRule rule) {
  if (rule.isFinal) return strings.finalRules;
  if (ManualRouteType.fromWireName(rule.ruleType) case final type?) {
    return _manualTypeLabel(type);
  }
  return switch (rule.ruleType) {
    'source_ip_cidr' => strings.deviceRulesDnsFollow,
    '' => strings.unknownType,
    final type => type,
  };
}

String _ruleActionLabel(String outbound) => switch (outbound) {
  'direct' => strings.direct3,
  'block' => strings.block,
  'proxy' => strings.policy,
  'bypass' => strings.kernelBypassingBypass,
  'reject' => strings.interrupt,
  '' => strings.unknownActions,
  _ => outbound,
};

// The final rule points to an outbound tag rather than a match action.
String _ruleOutboundLabel(DesktopRouteRule rule) =>
    rule.isFinal ? rule.outbound : _ruleActionLabel(rule.outbound);

String _phoneRuleAction(DesktopRouteRule rule) {
  if (rule.isFinal) return rule.outbound;
  return switch (rule.outbound) {
    'direct' => strings.direct,
    'block' => strings.ruleActionBlock,
    'proxy' => strings.ruleActionProxy,
    'bypass' => strings.ruleActionBypass,
    'reject' => strings.ruleActionReject,
    _ => _ruleActionLabel(rule.outbound),
  };
}

String _readOnlyLabel(DesktopRouteRule rule) {
  if (rule.isProtected) return strings.systemReadOnly;
  if (rule.isDeviceRule) return strings.deviceProtectionReadOnly;
  return strings.advancedReadOnly;
}

final _ruleMac = RegExp(
  r'^(?:[0-9a-f]{2}:){5}[0-9a-f]{2}$|^(?:[0-9a-f]{2}-){5}[0-9a-f]{2}$|^(?:[0-9a-f]{4}\.){2}[0-9a-f]{4}$',
  caseSensitive: false,
);

String _tableRuleType(DesktopRouteRule rule) {
  if (!rule.isDeviceRule) return _ruleTypeLabel(rule);
  final macs = rule.values.any(_ruleMac.hasMatch);
  final ips = rule.values.any((value) => !_ruleMac.hasMatch(value));
  final identity = [if (macs) 'MAC', if (ips) 'IP/CIDR'].join(strings.or);
  return strings.deviceDnsFollow(
    (identity.isEmpty ? '' : ' $identity').toString(),
  );
}

String _matchSummary(DesktopRouteRule rule) {
  if (rule.isFinal) return strings.noFlowMatching;
  if (!rule.isDeviceRule) {
    return rule.values.isEmpty
        ? strings.noMatchingValue
        : rule.values.join(', ');
  }
  final macs = rule.values.where(_ruleMac.hasMatch);
  final ips = rule.values.where((value) => !_ruleMac.hasMatch(value));
  final identity = [
    if (macs.isNotEmpty) 'MAC: ${macs.join(', ')}',
    if (ips.isNotEmpty) 'IP/CIDR: ${ips.join(', ')}',
  ].join(strings.or);
  return [
    identity.isEmpty
        ? strings.noDeviceMatchingValue
        : strings.anyHits(identity.toString()),
    if (rule.directDomains.isNotEmpty)
      strings.directlineStillNeedsToHitDomain(
        rule.directDomains.length.toString(),
      ),
  ].join(' · ');
}

class _RoutingTable extends StatelessWidget {
  const _RoutingTable({
    required this.geo,
    required this.rows,
    required this.message,
    required this.onDetails,
    required this.onShowActions,
    this.sort,
    this.onEdit,
    this.onEditStrategy,
    this.onToggle,
    this.onDelete,
  });

  final List<DesktopGeoRuleSet> geo;
  String _label(DesktopRouteRule rule) {
    if (!rule.enabled) return strings.disable;
    final sets = geo.where((r) => r.ruleIds.contains(rule.id));
    if (sets.any((r) => r.status == 'failed')) return strings.geoErrorShort;
    if (sets.any((r) => r.status == 'stale')) return strings.geoOld;
    if (sets.any((r) => r.pending)) return strings.geoPreparing;
    return strings.enable;
  }

  final List<(int, DesktopRouteRule)> rows;
  final String message;
  final ValueChanged<DesktopRouteRule> onDetails;
  final void Function(int position, DesktopRouteRule rule) onShowActions;
  final ValueChanged<DesktopRouteRule>? onEdit,
      onEditStrategy,
      onToggle,
      onDelete;
  final TableRowReorder? sort;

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
          TableOrderLock(
            rule.isFinal ? strings.stretchToBottom : strings.stapleInFirst,
          )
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
        if (rule.isProtected)
          DecoratedBox(
            decoration: ShapeDecoration(
              color: t.buttonPrimary,
              shape: const StadiumBorder(),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              child: Text(
                strings.systemDefault,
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
          color: t.glass ? t.panelInset(context, strong: true) : t.buttonFill,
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
          ? strings.disableRule
          : strings.enableRule,
      child: AckwrapActionButton(
        key: rule.canEdit ? ValueKey('routing-toggle:${rule.id}') : null,
        label: _label(rule),
        size: AckwrapButtonSize.row,
        variant: rule.enabled && _label(rule) == strings.enable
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
          label: strings.edit,
          icon: Icons.edit_outlined,
          size: AckwrapButtonSize.row,
          onPressed: onEdit == null ? null : () => onEdit!(rule),
        ),
      if (rule.canEditStrategy)
        AckwrapActionButton(
          key: ValueKey('routing-edit-strategy:${rule.id}'),
          label: strings.editPolicy,
          icon: Icons.tune,
          size: AckwrapButtonSize.row,
          onPressed: onEditStrategy == null
              ? null
              : () => onEditStrategy!(rule),
        ),
      if (rule.canDelete)
        AckwrapActionButton(
          key: ValueKey('routing-delete:${rule.id}'),
          label: strings.delete,
          icon: Icons.delete_outline,
          size: AckwrapButtonSize.row,
          variant: AckwrapButtonVariant.dangerAction,
          onPressed: onDelete == null ? null : () => onDelete!(rule),
        ),
      AckwrapActionButton(
        key: ValueKey('routing-details:${rule.id}'),
        label: strings.view,
        icon: Icons.visibility_outlined,
        size: AckwrapButtonSize.row,
        onPressed: () => onDetails(rule),
      ),
    ],
  );

  Widget _action(DesktopRouteRule rule) =>
      AckwrapTableText(_ruleOutboundLabel(rule));

  Color _mobileActionColor(AckwrapTokens t, DesktopRouteRule rule) =>
      switch (rule.outbound.toLowerCase()) {
        'reject' || 'block' => t.error,
        'direct' => t.secondary,
        _ => t.accent,
      };

  Widget _mobileRank(
    BuildContext context,
    int? position,
    DesktopRouteRule rule,
  ) {
    final t = AckwrapTokens.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      spacing: 1,
      children: [
        if (position != null)
          Text(
            '#${position + 1}',
            maxLines: 1,
            style: TextStyle(fontSize: 10, color: t.tertiary),
          ),
        if (rule.fixedOrder)
          TableOrderLock(
            rule.isFinal ? strings.stretchToBottom : strings.stapleInFirst,
          )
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

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final phone = t.mobile || SystemVpnScope.maybeOf(context) != null;
    if (phone || MediaQuery.sizeOf(context).width < 640) {
      void showActions(int index) {
        final (position, rule) = rows[index];
        onShowActions(position, rule);
      }

      return AckwrapMobileTable(
        key: const ValueKey('routing-table'),
        rowCount: rows.length,
        rowKey: _rowKey,
        onRowTap: phone ? showActions : null,
        wrapRow: sort == null
            ? null
            : (_, index, row) => sort!.dropTarget(rows[index].$2.id, row),
        empty: _RoutingEmptyRow(message),
        columns: [
          AckwrapMobileColumn(
            phone ? '' : '#',
            width: 38,
            align: TextAlign.center,
            cellAlignment: Alignment.center,
            scaleWidth: false,
            horizontalPadding: 2,
          ),
          AckwrapMobileColumn(strings.name),
          AckwrapMobileColumn(
            strings.actions,
            width: phone ? 54 : 60,
            align: TextAlign.center,
            cellAlignment: Alignment.center,
          ),
          AckwrapMobileColumn(
            strings.status,
            width: phone ? 60 : 76,
            align: TextAlign.center,
            cellAlignment: Alignment.center,
          ),
          if (phone)
            const AckwrapMobileColumn(
              '',
              width: 26,
              horizontalPadding: 0,
              scaleWidth: false,
              cellAlignment: Alignment.center,
            ),
        ],
        cells: (context, index, scope) {
          final (position, rule) = rows[index];
          final status = AckwrapMobileStatusChip(
            key: rule.canEdit ? ValueKey('routing-toggle:${rule.id}') : null,
            label: _label(rule),
            active: rule.enabled && _label(rule) == strings.enable,
            tooltip: !rule.canEdit
                ? _readOnlyLabel(rule)
                : (rule.enabled ? strings.disableRule : strings.enableRule),
            onPressed: !rule.canEdit || onToggle == null
                ? null
                : () => onToggle!(rule),
          );
          return [
            _mobileRank(context, phone ? null : position, rule),
            AckwrapMobileTitleCell(
              title: _ruleName(rule),
              dimmed: !rule.enabled,
              badge: phone
                  ? null
                  : AckwrapMobilePill(
                      rule.isProtected
                          ? strings.systemDefault
                          : _tableRuleType(rule),
                      highlight: rule.isProtected,
                    ),
              subtitle: phone
                  ? null
                  : rule.isProtected
                  ? '${_tableRuleType(rule)} · ${_matchSummary(rule)}'
                  : _matchSummary(rule),
            ),
            AckwrapFlagText(
              phone ? _phoneRuleAction(rule) : _ruleOutboundLabel(rule),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              flagSize: 13,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: _mobileActionColor(t, rule),
              ),
            ),
            if (phone) ...[
              status,
              AckwrapMobileIconBtn(
                icon: Icons.chevron_right_rounded,
                label: strings.view,
                onPressed: () => showActions(index),
              ),
            ] else
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Flexible(child: status),
                  AckwrapMobileChevron(
                    expanded: scope.expanded,
                    onTap: scope.toggleExpanded,
                    label: strings.view,
                  ),
                ],
              ),
          ];
        },
        expandedBuilder: phone
            ? null
            : (context, index) {
                final rule = rows[index].$2;
                return AckwrapMobileDetailDrawer(
                  items: [
                    AckwrapMobileDetailItem(
                      strings.typeLabel,
                      Text(_tableRuleType(rule)),
                    ),
                    AckwrapMobileDetailItem(
                      strings.actions,
                      AckwrapFlagText(_ruleOutboundLabel(rule), flagSize: 14),
                    ),
                    AckwrapMobileDetailItem(
                      strings.matchValue,
                      Text(_matchSummary(rule)),
                      fullWidth: true,
                    ),
                  ],
                  actions: [_actions(rule)],
                );
              },
      );
    }
    return AckwrapTable(
      key: const ValueKey('routing-table'),
      // The 1200 px table scrolls instead of compressing cells.
      columns: [
        (strings.sort, 96),
        (strings.name, 176),
        (strings.typeLabel, 144),
        (strings.matchValue, 288),
        (strings.actionAfterHit, 128),
        (strings.status, 80),
        (strings.operation, 288),
      ],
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
}

class _RoutingEmptyRow extends StatelessWidget {
  const _RoutingEmptyRow(this.message);

  final String message;

  @override
  Widget build(BuildContext context) => AckwrapEmptyState.table(
    message: message,
    verticalPadding: 32,
    style: Theme.of(context).textTheme.bodySmall,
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
        color: t.panelInset(context),
        borderRadius: BorderRadius.circular(t.radiusLarge),
        border: Border.all(color: t.line),
      ),
      child: Padding(
        padding: const EdgeInsets.all(13),
        child: DefaultTextStyle.merge(
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(color: t.secondary),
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
                            label(strings.match),
                            Expanded(child: match),
                          ],
                        ),
                        Row(
                          spacing: 7,
                          children: [
                            label(strings.actions),
                            Expanded(child: action),
                            label(strings.status),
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
  const _RuleDetails({
    required this.rule,
    required this.geo,
    required this.onRetry,
  });
  final ValueNotifier<List<DesktopGeoRuleSet>> geo;
  final ValueChanged<DesktopGeoRuleSet> onRetry;

  final DesktopRouteRule rule;

  @override
  Widget build(BuildContext context) {
    final values = rule.isFinal
        ? strings.noFlowMatching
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
        strings.detailsOfRules((_ruleName(rule)).toString()),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      focusClose: true,
      reserveScrollbarSpace: true,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 16,
        children: [
          if (rule.enabled && rule.manualType?.isGeoOrMixed == true)
            ValueListenableBuilder(
              valueListenable: geo,
              builder: (context, sets, child) => _GeoSetList(
                sets: sets.where((r) => r.ruleIds.contains(rule.id)).toList(),
                onRetry: onRetry,
              ),
            ),
          AckwrapFormColumns(
            columns: 2,
            minViewportWidth: 768,
            columnGap: 16,
            rowGap: 16,
            children: [
              field(strings.typeLabel, _ruleTypeLabel(rule)),
              field(strings.actionAfterHit, _ruleOutboundLabel(rule)),
              field(
                strings.status,
                rule.enabled ? strings.enable : strings.disable,
              ),
              field(
                strings.sortReverse,
                '${rule.priority} / ${rule.invert ? strings.yes : strings.no}',
              ),
            ],
          ),
          field(strings.matchValue, values, mono: true, long: true),
          if (rule.directDomains.isNotEmpty)
            field(
              strings.directDomainNameWhiteList,
              rule.directDomains.join('\n'),
              mono: true,
              long: true,
            ),
          if (!rule.canEdit)
            Text(
              strings.whichCannotBeModifiedOnDesktop(
                (_readOnlyLabel(rule)).toString(),
              ),
              style: theme.textTheme.bodySmall?.copyWith(color: t.tertiary),
            ),
        ],
      ),
    );
  }
}
