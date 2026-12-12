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
    final rules = view?.visibleRules ?? active.rules;
    final denied = rules.where((e) => _ackTierIsDrop(e.$2['action'])).length;
    final forwarded = status?['gatewayProxiedPkts'];
    final inbound = status?['aclDroppedIn'];
    final outbound = status?['aclDroppedOut'];
    final dropped = inbound is int && outbound is int
        ? inbound + outbound
        : null;
    const key = ValueKey('acktier-policy-metrics');
    if (view case final policy?) {
      return tier.PolicyTopKpisBar(
        key: key,
        dense: true,
        statusLabel: label,
        statusSubtitle: auth == null
            ? strings.ackTierNotPublished
            : 'v${auth.version}',
        statusTone: expired
            ? tier.PillTone.danger
            : auth == null
            ? tier.PillTone.neutral
            : tier.PillTone.ok,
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
