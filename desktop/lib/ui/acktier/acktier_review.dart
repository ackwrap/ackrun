part of 'acktier_page.dart';

class _AckTierAnalysisView extends StatelessWidget {
  const _AckTierAnalysisView({required this.analysis});

  final AckTierPolicyAnalysis analysis;

  @override
  Widget build(BuildContext context) => Column(
    spacing: 6,
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      AckwrapStatusPill(
        label: analysis.valid
            ? strings.ackTierPolicyValid
            : strings.ackTierPolicyInvalid,
        highlight: analysis.valid,
        isError: !analysis.valid,
      ),
      _AckTierReview(review: analysis.review),
    ],
  );
}

class _AckTierReview extends StatelessWidget {
  const _AckTierReview({required this.review, this.expandDiff = false});

  final AckTierPolicyReview review;
  final bool expandDiff;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 6,
    children: [
      for (final issue in review.issues)
        AckwrapNotice(
          message: _ackTierText(issue['message']),
          isError: issue['level'] == 'error',
        ),
      if (review.diff case final diff?)
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          initiallyExpanded: expandDiff,
          title: Text(strings.ackTierDiff),
          expandedCrossAxisAlignment: CrossAxisAlignment.start,
          children: _diffLines(diff)
              .map(
                (line) => Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(line),
                ),
              )
              .toList(),
        ),
      ExpansionTile(
        tilePadding: EdgeInsets.zero,
        title: Text('${strings.ackTierCompiledRules} (${review.rules.length})'),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (review.rules.isEmpty) Text(strings.ackTierNoCompiledRules),
          for (final (index, rule) in review.rules.indexed)
            _AckTierItem(
              title: '${index + 1}. ${_ackTierRuleTitle(rule)}',
              lines: _ackTierRuleLines(rule),
            ),
        ],
      ),
    ],
  );

  List<String> _diffLines(AckTierPolicyDiff diff) {
    final lines = [
      for (final member in diff.added)
        '${strings.ackTierAdded}: ${_memberName(member)}',
      for (final member in diff.removed)
        '${strings.ackTierRemoved}: ${_memberName(member)}',
      for (final change in diff.changed)
        '${strings.ackTierChanged}: ${_memberName(change['member'])} (${_ackTierList(change['fields']).join(', ')})',
      if (!diff.rulesSame)
        '${strings.ackTierCompiledRules}: ${diff.rulesBefore} → ${diff.rulesAfter}',
      if (diff.dnsChanged) strings.ackTierDnsChanged,
      if (diff.stunChanged) strings.ackTierStunChanged,
    ];
    return lines.isEmpty ? [strings.ackTierNoDiff] : lines;
  }

  String _memberName(Object? member) => switch (member) {
    final Map<String, Object?> fields => _ackTierName(
      _ackTierText(fields['name']),
      _ackTierText(fields['nodeKey']),
    ),
    _ => strings.unknown,
  };
}

String _ackTierText(Object? value) => value is String ? value : '';

List<String> _ackTierList(Object? value) =>
    value is List<Object?> ? value.whereType<String>().toList() : const [];

bool _ackTierIsDrop(Object? value) =>
    const {'drop', 'deny'}.contains(_ackTierText(value).trim().toLowerCase());

String _ackTierRuleTitle(Map<String, Object?> rule) {
  final action = _ackTierIsDrop(rule['action'])
      ? strings.ackTierDrop
      : strings.ackTierAllow;
  return '$action · ${_ackTierName(_ackTierText(rule['proto']), strings.ackTierAny)}';
}

// The center renders wildcard prefixes with a localized suffix. Keep the
// address family visible without presenting them as routes to configure.
List<String> _ackTierRuleTargets(Object? value) => [
  for (final token in _ackTierList(value))
    if (token == '0.0.0.0/0' || token.startsWith('0.0.0.0/0（'))
      '${strings.ackTierAny} IPv4'
    else if (token == '::/0' || token.startsWith('::/0（'))
      '${strings.ackTierAny} IPv6'
    else
      token,
];

List<String> _ackTierRuleLines(Map<String, Object?> rule) {
  final src = _ackTierRuleTargets(rule['src']);
  final dst = _ackTierRuleTargets(rule['dst']);
  final ports = _ackTierText(rule['ports']);
  return [
    '${strings.source}: ${src.isEmpty ? strings.ackTierAny : src.join(', ')}',
    '${strings.ackTierDestinations}: ${dst.isEmpty ? strings.ackTierAny : dst.join(', ')}',
    if (ports.isNotEmpty) '${strings.port}: $ports',
  ];
}

String _ackTierAuthorizationLabel(
  BuildContext context,
  AckTierAuthorization? authorization,
) {
  if (authorization == null) return strings.ackTierNotPublished;
  final expiration = authorization.isExpired
      ? strings.ackTierExpired
      : '${strings.ackTierExpires}: ${_ackTierTime(context, authorization.expiresAt)}';
  return 'v${authorization.version} · $expiration';
}
