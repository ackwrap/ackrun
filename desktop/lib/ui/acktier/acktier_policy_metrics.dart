part of 'acktier_page.dart';

/// Status describes the published authorization. Counts follow the selected
/// policy, including changes staged locally in the editor.
class _AckTierPolicyMetrics extends StatelessWidget {
  const _AckTierPolicyMetrics({
    required this.view,
    required this.status,
    required this.active,
  });

  final AckTierPolicySource? view;
  final tier.Json? status;
  final AckTierActivePolicy active;

  @override
  Widget build(BuildContext context) {
    final auth = active.authorization;
    final expired = auth?.isExpired == true;
    final label = expired
        ? strings.ackTierExpired
        : active.hasActive && auth != null
        ? strings.ackTierActive
        : strings.ackTierUnsigned;
    final tone = expired
        ? tier.PillTone.danger
        : auth == null
        ? tier.PillTone.neutral
        : tier.PillTone.ok;
    final rules = view?.visibleRules ?? active.rules;
    final denied = rules.where((e) => _ackTierIsDrop(e.$2['action'])).length;
    final forwarded = status?['gatewayProxiedPkts'];
    final inbound = status?['aclDroppedIn'];
    final outbound = status?['aclDroppedOut'];
    final dropped = inbound is int && outbound is int
        ? inbound + outbound
        : null;
    const key = ValueKey('acktier-policy-metrics');

    if (_ackTierCompact(context)) {
      final t = AckwrapTokens.of(context);
      final subStyle = Theme.of(context).textTheme.bodySmall
          ?.copyWith(fontSize: 11.5, color: t.secondary);
      return Container(
        key: key,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: t.panelInset(context),
          borderRadius: BorderRadius.circular(t.radiusMedium),
          border: Border.all(color: t.border),
        ),
        child: Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            tier.CockpitStatusPill(
              compact: true,
              dot: true,
              label: label,
              tone: tone,
            ),
            AckwrapMobilePill(
              auth == null ? strings.ackTierNotPublished : 'v${auth.version}',
              highlight: auth != null && !expired,
            ),
            Text(
              '${strings.ackTierRuleCount}: ${rules.length} (${strings.ackTierAllow} ${rules.length - denied} · ${strings.ackTierDrop} $denied)',
              style: subStyle,
            ),
            if (view case final policy?)
              Text(
                '${strings.ackTierDraftMembers}: ${policy.members.length}',
                style: subStyle,
              ),
          ],
        ),
      );
    }

    if (view case final policy?) {
      return tier.PolicyTopKpisBar(
        key: key,
        dense: true,
        statusLabel: label,
        statusSubtitle: auth == null
            ? strings.ackTierNotPublished
            : 'v${auth.version}',
        statusTone: tone,
        ruleCount: rules.length,
        allowCount: rules.length - denied,
        denyCount: denied,
        groupCount: policy.groups.length,
        hostCount: policy.visibleHostCount,
        memberCount: policy.members.length,
        totalHits: forwarded is int ? forwarded : null,
        dropHits: dropped,
      );
    }
    // The standard bar requires known counts. A compiled snapshot does not
    // say how many groups or aliases produced those rules.
    return tier.CockpitResponsiveGrid(
      key: key,
      minItemWidth: 188,
      maxColumns: 5,
      equalHeight: true,
      spacing: 10,
      children: [
        for (final (icon, title, value, subtitle) in [
          (
            Icons.verified_user_outlined,
            strings.ackTierPolicyStatus,
            label,
            null,
          ),
          (
            Icons.inventory_2_outlined,
            strings.ackTierRuleCount,
            '${rules.length}',
            '${strings.ackTierAllow} ${rules.length - denied} · ${strings.ackTierDrop} $denied',
          ),
          (Icons.groups_outlined, strings.ackTierGroupsHosts, '—', null),
          (
            Icons.swap_horiz_rounded,
            strings.ackTierForwarded,
            forwarded is int ? '$forwarded' : '—',
            dropped == null ? null : '${strings.ackTierDrop} $dropped',
          ),
          (Icons.shield_outlined, strings.ackTierBlockRate, '—', null),
        ])
          tier.CockpitKpiCard(
            dense: true,
            icon: icon,
            label: title,
            value: value,
            subtitle: subtitle,
          ),
      ],
    );
  }
}
