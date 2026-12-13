part of 'acktier_page.dart';

class _AckTierDraftRules extends StatefulWidget {
  const _AckTierDraftRules({
    required this.view,
    required this.base,
    required this.mutate,
  });

  final AckTierPolicySource view;
  final AckTierPolicySource? base;
  final tier.PolicyMutator mutate;

  @override
  State<_AckTierDraftRules> createState() => _AckTierDraftRulesState();
}

class _AckTierDraftRulesState extends State<_AckTierDraftRules> {
  String _query = '';

  @override
  Widget build(BuildContext context) => tier.AckTierWorkbenchLayout(
    maxWidth: double.infinity,
    padding: EdgeInsets.zero,
    child: tier.StudioAclTab(
      key: const ValueKey('acktier-rule-table'),
      showExitInfo: false,
      compactWorkbench: true,
      policy: widget.view.policy,
      basePolicy: widget.base?.policy,
      basePolicyLabel: strings.ackTierCurrentAuthorization,
      members: widget.view.members,
      rules: widget.view.rules,
      groups: widget.view.groups,
      hosts: widget.view.hosts,
      query: _query,
      onQueryChanged: (query) => setState(() => _query = query),
      mutatePolicy: widget.mutate,
    ),
  );
}

/// The studio is editable. Published rules are read-only and may have only
/// compiled prefixes and a separate ports column instead of source selectors.
class _AckTierActiveRules extends StatefulWidget {
  const _AckTierActiveRules({
    required this.rules,
    required this.title,
    required this.status,
  });

  final List<(int, tier.Json)> rules;
  final String title, status;

  @override
  State<_AckTierActiveRules> createState() => _AckTierActiveRulesState();
}

class _AckTierActiveRulesState extends State<_AckTierActiveRules> {
  String _query = '';

  @override
  void didUpdateWidget(_AckTierActiveRules oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.rules.isEmpty) _query = '';
  }

  String _protocol(tier.Json rule) =>
      switch (_ackTierText(rule['proto']).trim().toUpperCase()) {
        '' || '*' || 'ANY' => 'ALL',
        final value => value,
      };

  @override
  Widget build(BuildContext context) {
    final terms = _query.trim().toLowerCase().split(RegExp(r'\s+'));
    final visible = widget.rules.where((entry) {
      if (_query.trim().isEmpty) return true;
      final (index, rule) = entry;
      final text = [
        '#${index + 1}',
        rule['action'] ?? 'accept',
        _ackTierRuleTitle(rule),
        _protocol(rule),
        ..._ackTierRuleLines(rule),
      ].join(' ').toLowerCase();
      return terms.every(text.contains);
    }).toList();
    final t = AckwrapTokens.of(context);
    final mobile =
        AckwrapTokens.of(context).mobile ||
        SystemVpnScope.maybeOf(context) != null;
    final theme = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        tier.CockpitToolbar(
          leading: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 4,
            children: [
              Text(
                '${widget.title} (${widget.rules.length})',
                style: theme.titleSmall,
              ),
              Text(strings.ackTierFromActive, style: theme.bodySmall),
            ],
          ),
          trailing: [
            if (widget.rules.isNotEmpty)
              tier.CockpitSearchField(
                value: _query,
                width: 210,
                hint: strings.ackTierRuleSearch,
                onChanged: (text) => setState(() => _query = text),
              ),
          ],
        ),
        if (visible.isEmpty)
          Text(
            widget.rules.isEmpty
                ? strings.ackTierNoCompiledRules
                : strings.ackTierNoRuleMatch,
          )
        else if (mobile || MediaQuery.sizeOf(context).width < 640)
          AckwrapMobileTable(
            key: const ValueKey('acktier-rule-table'),
            rowCount: visible.length,
            rowIdentity: (row) => visible[row].$1,
            columns: [
              const AckwrapMobileColumn(
                '#',
                width: 32,
                align: TextAlign.center,
                cellAlignment: Alignment.center,
                scaleWidth: false,
              ),
              AckwrapMobileColumn(strings.actions),
              AckwrapMobileColumn(
                strings.status,
                width: 58,
                align: TextAlign.center,
                cellAlignment: Alignment.center,
              ),
              const AckwrapMobileColumn(
                '',
                width: 28,
                cellAlignment: Alignment.center,
                scaleWidth: false,
                horizontalPadding: 0,
              ),
            ],
            cells: (context, row, scope) {
              final (index, rule) = visible[row];
              final drop = _ackTierIsDrop(rule['action']);
              return [
                Text(
                  '#${index + 1}',
                  style: TextStyle(fontSize: 10.5, color: t.tertiary),
                ),
                AckwrapMobileTitleCell(
                  title: _ackTierRuleTitle(rule),
                  badge: AckwrapMobilePill(
                    drop ? strings.ackTierDrop : strings.ackTierAllow,
                    color: drop ? t.error : t.success,
                  ),
                  subtitle: _protocol(rule),
                ),
                Text(
                  widget.status,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 10.5),
                ),
                AckwrapMobileChevron(
                  expanded: scope.expanded,
                  onTap: scope.toggleExpanded,
                  label: strings.details,
                ),
              ];
            },
            expandedBuilder: (context, row) {
              final (_, rule) = visible[row];
              return AckwrapMobileDetailDrawer(
                items: [
                  for (final line in _ackTierRuleLines(rule))
                    switch (line.indexOf(': ')) {
                      final sep when sep > 0 => AckwrapMobileDetailItem(
                        line.substring(0, sep),
                        Text(line.substring(sep + 2)),
                        fullWidth: true,
                      ),
                      _ => AckwrapMobileDetailItem(
                        strings.details,
                        Text(line),
                        fullWidth: true,
                      ),
                    },
                ],
              );
            },
          )
        else
          AckwrapTable(
            key: const ValueKey('acktier-rule-table'),
            outlined: true,
            outlineRadius: BorderRadius.circular(
              AckwrapTokens.of(context).radiusMedium,
            ),
            shrinkWrap: true,
            cardViewportWidth: 680,
            minimumWidth: 820,
            rowCount: visible.length,
            columns: [
              (strings.actions, 12),
              (strings.ackTierProtocol, 8),
              (strings.ackTierRuleSource, 18),
              (strings.ackTierRuleDestination, 20),
              (strings.ackTierRuleScope, 9),
              (strings.ackTierRuleHits, 10),
              (strings.status, 11),
            ],
            cells: (context, row) {
              final (index, rule) = visible[row];
              final drop = _ackTierIsDrop(rule['action']);
              return [
                Wrap(
                  spacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text('#${index + 1}'),
                    tier.CockpitStatusPill(
                      compact: true,
                      dot: true,
                      label: drop ? strings.ackTierDrop : strings.ackTierAllow,
                      tone: drop ? tier.PillTone.danger : tier.PillTone.ok,
                    ),
                  ],
                ),
                Text(_protocol(rule)),
                _tokens(_ackTierRuleTargets(rule['src'])),
                _tokens([
                  ..._ackTierRuleTargets(rule['dst']),
                  if (_ackTierText(rule['ports']).isNotEmpty)
                    '${strings.port}: ${rule['ports']}',
                ]),
                const Text('—'),
                const Text('—'),
                Text(widget.status),
              ];
            },
            compactRow: (context, row) {
              final (index, rule) = visible[row];
              return _AckTierItem(
                title: '#${index + 1} · ${_ackTierRuleTitle(rule)}',
                lines: [..._ackTierRuleLines(rule), widget.status],
              );
            },
          ),
      ],
    );
  }

  Widget _tokens(List<String> values) {
    final t = AckwrapTokens.of(context);
    return Wrap(
      spacing: 4,
      runSpacing: 4,
      children: [
        for (final value in values)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            decoration: BoxDecoration(
              color: t.inset,
              borderRadius: BorderRadius.circular(t.radiusSmall),
            ),
            child: Text(value, style: TextStyle(color: t.text)),
          ),
      ],
    );
  }
}
