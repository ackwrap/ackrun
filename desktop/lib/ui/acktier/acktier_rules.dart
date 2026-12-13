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
  Widget build(BuildContext context) {
    if (_ackTierCompact(context)) {
      return ListView(
        padding: const EdgeInsets.only(top: 10, bottom: 12),
        children: [
          _AckTierCompactAclEditor(
            tableKey: const ValueKey('acktier-rule-table'),
            view: widget.view,
            base: widget.base,
            mutate: widget.mutate,
          ),
        ],
      );
    }
    return tier.AckTierWorkbenchLayout(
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
}

class _AckTierCompactAclEditor extends StatefulWidget {
  const _AckTierCompactAclEditor({
    required this.tableKey,
    required this.view,
    required this.base,
    required this.mutate,
  });

  final Key tableKey;
  final AckTierPolicySource view;
  final AckTierPolicySource? base;
  final tier.PolicyMutator mutate;

  @override
  State<_AckTierCompactAclEditor> createState() =>
      _AckTierCompactAclEditorState();
}

class _AckTierCompactAclEditorState extends State<_AckTierCompactAclEditor> {
  final _dialogs = SourceDialogScope();
  String _query = '';

  @override
  void dispose() {
    _dialogs.dispose();
    super.dispose();
  }

  Map<String, Object?> _ensureAcl(tier.Json policy) {
    final existing = policy['acl'];
    if (existing is Map<String, Object?>) return existing;
    final created = <String, Object?>{
      'groups': <String, Object?>{},
      'hosts': <String, Object?>{},
      'acls': <Object?>[],
    };
    policy['acl'] = created;
    return created;
  }

  List<tier.Json> _cloneRules(tier.Json policy) {
    final acl = _ensureAcl(policy);
    final raw = acl['acls'];
    if (raw is! List) return <tier.Json>[];
    return [
      for (final item in raw)
        if (item is Map<String, Object?>)
          jsonDecode(jsonEncode(item)) as Map<String, Object?>,
    ];
  }

  String _formatProto(tier.Json rule) =>
      switch (_ackTierText(rule['proto']).trim().toUpperCase()) {
        '' || '*' || 'ANY' => '*',
        final value => value,
      };

  String _formatSelectors(Object? raw) {
    final list = _ackTierList(raw);
    return list.isEmpty ? '*' : list.join(', ');
  }

  Future<void> _openQuickWizard() async {
    final plan = await _dialogs
        .show<({List<tier.Json> prepend, List<tier.Json> append})>(
          context,
          (_) => _AckTierQuickWizardDialog(
            view: widget.view,
            active: () => mounted,
          ),
        );
    if (!mounted || plan == null) return;
    if (plan.prepend.isEmpty && plan.append.isEmpty) return;
    widget.mutate((policy) {
      final acl = _ensureAcl(policy);
      final list = _cloneRules(policy);
      if (plan.prepend.isNotEmpty) list.insertAll(0, plan.prepend);
      if (plan.append.isNotEmpty) list.addAll(plan.append);
      acl['acls'] = list;
    });
  }

  Future<void> _openConnectivityTest() async {
    await _dialogs.show<void>(
      context,
      (dialogContext) => _AckTierConnectivityDialog(
        view: widget.view,
        onClose: () => Navigator.of(dialogContext).pop(),
      ),
    );
  }

  Future<void> _openRuleDialog({tier.Json? existing, int? editIndex}) async {
    final saved = await _dialogs.show<tier.Json>(
      context,
      (_) => _AckTierRuleEditDialog(
        view: widget.view,
        existing: existing,
        active: () => mounted,
      ),
    );
    if (!mounted || saved == null) return;
    widget.mutate((policy) {
      final acl = _ensureAcl(policy);
      final list = _cloneRules(policy);
      if (editIndex != null) {
        widget.view.replaceRule(list, editIndex, saved);
      } else {
        list.add(saved);
      }
      acl['acls'] = list;
    });
  }

  void _swapVisible(int firstPos, int secondPos) {
    final visible = widget.view.visibleRules;
    if (firstPos < 0 || secondPos >= visible.length) return;
    final (a, left) = visible[firstPos];
    final (b, right) = visible[secondPos];
    widget.mutate((policy) {
      final acl = _ensureAcl(policy);
      final list = _cloneRules(policy);
      widget.view.replaceRule(list, b, left);
      widget.view.replaceRule(list, a, right);
      acl['acls'] = list;
    });
  }

  void _duplicateRule(int index, tier.Json rule) {
    widget.mutate((policy) {
      final acl = _ensureAcl(policy);
      final list = _cloneRules(policy);
      list.insert(
        index + 1,
        jsonDecode(jsonEncode(rule)) as Map<String, Object?>,
      );
      acl['acls'] = list;
    });
  }

  void _deleteRule(int index) {
    widget.mutate((policy) {
      final acl = _ensureAcl(policy);
      final list = _cloneRules(policy);
      widget.view.replaceRule(list, index, null);
      acl['acls'] = list;
    });
  }

  Future<void> _editGroup({String? existingName, List<String>? members}) async {
    final result = await _dialogs.show<({String name, List<String> members})>(
      context,
      (_) => _AckTierGroupEditDialog(
        existingName: existingName,
        existingMembers: members ?? const [],
        active: () => mounted,
      ),
    );
    if (!mounted || result == null) return;
    widget.mutate((policy) {
      final acl = _ensureAcl(policy);
      final map = Map<String, Object?>.from(
        acl['groups'] is Map ? acl['groups'] as Map : const {},
      );
      if (existingName != null && existingName != result.name) {
        map.remove(existingName);
      }
      map[result.name] = widget.view.mergeGroupMembers(
        existingName ?? result.name,
        result.members,
      );
      acl['groups'] = map;
    });
  }

  Future<void> _editHost({String? existingName, String? existingAddr}) async {
    final result = await _dialogs.show<({String name, String address})>(
      context,
      (_) => _AckTierHostEditDialog(
        view: widget.view,
        existingName: existingName,
        existingAddress: existingAddr ?? '',
        active: () => mounted,
      ),
    );
    if (!mounted || result == null) return;
    widget.mutate((policy) {
      final acl = _ensureAcl(policy);
      final map = Map<String, Object?>.from(
        acl['hosts'] is Map ? acl['hosts'] as Map : const {},
      );
      if (existingName != null && existingName != result.name) {
        map.remove(existingName);
      }
      map[result.name] = result.address;
      acl['hosts'] = map;
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final q = _query.trim().toLowerCase();
    final searching = q.isNotEmpty;
    final allVisible = widget.view.visibleRules;
    final indexed = <(int, tier.Json)>[
      for (final (idx, rule) in allVisible)
        if (!searching ||
            [
              '#${idx + 1}',
              _ackTierText(rule['action']),
              _formatProto(rule),
              _formatSelectors(rule['src']),
              _formatSelectors(rule['dst']),
            ].join(' ').toLowerCase().contains(q))
          (idx, rule),
    ];
    final groups = widget.view.visibleGroups;
    final hosts = widget.view.visibleHosts;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 10,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (allVisible.isNotEmpty || searching)
                      tier.CockpitSearchField(
                        value: _query,
                        hint: strings.ackTierRuleSearch,
                        width: 170,
                        onChanged: (v) => setState(() => _query = v),
                      ),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        AckwrapActionButton(
                          label: strings.ackTierTestConnectivity,
                          icon: Icons.radar_rounded,
                          size: AckwrapButtonSize.toolbar,
                          onPressed: _openConnectivityTest,
                        ),
                        AckwrapActionButton(
                          label: strings.ackTierQuickWizard,
                          icon: Icons.auto_fix_high_rounded,
                          size: AckwrapButtonSize.toolbar,
                          onPressed: _openQuickWizard,
                        ),
                        AckwrapActionButton(
                          label: strings.ackTierAddAclRule,
                          icon: Icons.add_rounded,
                          size: AckwrapButtonSize.toolbar,
                          variant: AckwrapButtonVariant.primary,
                          onPressed: () => _openRuleDialog(),
                        ),
                      ],
                    ),
                  ],
                ),
                if (indexed.isEmpty)
                  KeyedSubtree(
                    key: widget.tableKey,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Text(
                        allVisible.isEmpty
                            ? strings.ackTierNoCompiledRules
                            : strings.ackTierNoRuleMatch,
                      ),
                    ),
                  )
                else
                  AckwrapMobileTable(
                    key: widget.tableKey,
                    rowCount: indexed.length,
                    rowIdentity: (row) => indexed[row].$1,
                    columns: [
                      const AckwrapMobileColumn(
                        '#',
                        width: 30,
                        align: TextAlign.center,
                        cellAlignment: Alignment.center,
                        scaleWidth: false,
                      ),
                      AckwrapMobileColumn(strings.ackTierAclRules),
                      const AckwrapMobileColumn(
                        '',
                        width: 54,
                        cellAlignment: Alignment.center,
                        scaleWidth: false,
                        horizontalPadding: 0,
                      ),
                    ],
                    cells: (context, row, scope) {
                      final (idx, rule) = indexed[row];
                      final isDeny = _ackTierIsDrop(rule['action']);
                      final src = _formatSelectors(rule['src']);
                      final dst = _formatSelectors(rule['dst']);
                      final proto = _formatProto(rule);
                      return [
                        Text(
                          '#${idx + 1}',
                          style: TextStyle(fontSize: 10.5, color: t.tertiary),
                        ),
                        AckwrapMobileTitleCell(
                          title: '$src → $dst',
                          badge: AckwrapMobilePill(
                            isDeny ? strings.ackTierDrop : strings.ackTierAllow,
                            color: isDeny ? t.error : t.success,
                          ),
                          subtitle: proto == '*' ? 'ALL' : proto,
                          monospaceTitle: true,
                        ),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            AckwrapMobileIconBtn(
                              icon: Icons.edit_outlined,
                              label: strings.ackTierEditAclRule,
                              onPressed: () => _openRuleDialog(
                                existing: rule,
                                editIndex: idx,
                              ),
                            ),
                            AckwrapMobileChevron(
                              expanded: scope.expanded,
                              onTap: scope.toggleExpanded,
                              label: strings.details,
                            ),
                          ],
                        ),
                      ];
                    },
                    expandedBuilder: (context, row) {
                      final (idx, rule) = indexed[row];
                      final src = _formatSelectors(rule['src']);
                      final dst = _formatSelectors(rule['dst']);
                      final proto = _formatProto(rule);
                      return AckwrapMobileDetailDrawer(
                        items: [
                          AckwrapMobileDetailItem(
                            strings.ackTierRuleSource,
                            SelectableText(
                              src,
                              style: const TextStyle(fontFamily: 'Consolas'),
                            ),
                            fullWidth: true,
                          ),
                          AckwrapMobileDetailItem(
                            strings.ackTierRuleDestination,
                            SelectableText(
                              dst,
                              style: const TextStyle(fontFamily: 'Consolas'),
                            ),
                            fullWidth: true,
                          ),
                          AckwrapMobileDetailItem(
                            strings.ackTierProtocol,
                            Text(proto == '*' ? 'ALL' : proto),
                          ),
                        ],
                        actions: [
                          AckwrapActionButton(
                            label: strings.edit,
                            size: AckwrapButtonSize.row,
                            onPressed: () =>
                                _openRuleDialog(existing: rule, editIndex: idx),
                          ),
                          AckwrapActionButton(
                            label: strings.ackTierDuplicateRule,
                            size: AckwrapButtonSize.row,
                            onPressed: () => _duplicateRule(idx, rule),
                          ),
                          AckwrapActionButton(
                            label: strings.ackTierMoveUp,
                            size: AckwrapButtonSize.row,
                            onPressed: !searching && row > 0
                                ? () => _swapVisible(row - 1, row)
                                : null,
                          ),
                          AckwrapActionButton(
                            label: strings.ackTierMoveDown,
                            size: AckwrapButtonSize.row,
                            onPressed: !searching && row < indexed.length - 1
                                ? () => _swapVisible(row, row + 1)
                                : null,
                          ),
                          AckwrapActionButton(
                            label: strings.delete,
                            size: AckwrapButtonSize.row,
                            variant: AckwrapButtonVariant.danger,
                            onPressed: () => _deleteRule(idx),
                          ),
                        ],
                      );
                    },
                  ),
              ],
            ),
          ),
        ),
        Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 8,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      '${strings.ackTierGroupsTitle} (${groups.length})',
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    AckwrapActionButton(
                      label: strings.ackTierAddGroup,
                      icon: Icons.add_rounded,
                      size: AckwrapButtonSize.row,
                      onPressed: () => _editGroup(),
                    ),
                  ],
                ),
                if (groups.isEmpty)
                  Text('—', style: TextStyle(color: t.tertiary))
                else
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final entry in groups.entries)
                        InputChip(
                          label: Text(
                            '${entry.key} (${entry.value.length})',
                            style: const TextStyle(fontSize: 11.5),
                          ),
                          onPressed: () => _editGroup(
                            existingName: entry.key,
                            members: entry.value,
                          ),
                          onDeleted: () => widget.mutate((policy) {
                            final acl = _ensureAcl(policy);
                            final map = Map<String, Object?>.from(
                              acl['groups'] is Map
                                  ? acl['groups'] as Map
                                  : const {},
                            )..remove(entry.key);
                            acl['groups'] = map;
                          }),
                        ),
                    ],
                  ),
                const Divider(height: 1),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      '${strings.ackTierHostsTitle} (${hosts.length})',
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    AckwrapActionButton(
                      label: strings.ackTierAddHostAlias,
                      icon: Icons.add_rounded,
                      size: AckwrapButtonSize.row,
                      onPressed: () => _editHost(),
                    ),
                  ],
                ),
                if (hosts.isEmpty)
                  Text('—', style: TextStyle(color: t.tertiary))
                else
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final entry in hosts.entries)
                        InputChip(
                          label: Text(
                            '${entry.key}: ${entry.value}',
                            style: const TextStyle(fontSize: 11.5),
                          ),
                          onPressed: () => _editHost(
                            existingName: entry.key,
                            existingAddr: entry.value,
                          ),
                          onDeleted: () => widget.mutate((policy) {
                            final acl = _ensureAcl(policy);
                            final map = Map<String, Object?>.from(
                              acl['hosts'] is Map
                                  ? acl['hosts'] as Map
                                  : const {},
                            )..remove(entry.key);
                            acl['hosts'] = map;
                          }),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _AckTierQuickWizardDialog extends StatefulWidget {
  const _AckTierQuickWizardDialog({required this.view, required this.active});

  final AckTierPolicySource view;
  final bool Function() active;

  @override
  State<_AckTierQuickWizardDialog> createState() =>
      _AckTierQuickWizardDialogState();
}

class _AckTierQuickWizardDialogState extends State<_AckTierQuickWizardDialog> {
  String _scenario = 'mesh';
  late final TextEditingController _target = TextEditingController(
    text: _defaultTarget(),
  );
  final _source = TextEditingController(text: '*');

  String _defaultTarget() {
    for (final member in widget.view.members) {
      final id = member['id'];
      if (id is int && id > 0) return 'node:$id';
      final key = _ackTierText(member['nodeKey']).trim();
      if (key.isNotEmpty) {
        return key.startsWith('nodekey:') ? key : 'nodekey:$key';
      }
    }
    return widget.view.visibleGroups.keys.firstOrNull ?? '';
  }

  @override
  void dispose() {
    _target.dispose();
    _source.dispose();
    super.dispose();
  }

  Future<({List<tier.Json> prepend, List<tier.Json> append})> _submit() async {
    if (_scenario == 'mesh') {
      return (
        prepend: const <tier.Json>[],
        append: <tier.Json>[
          {
            'action': 'accept',
            'proto': '*',
            'src': ['autogroup:overlay'],
            'dst': ['autogroup:overlay:*'],
          },
        ],
      );
    }
    final dst = _target.text.trim();
    final src = _source.text.trim().isEmpty ? '*' : _source.text.trim();
    if (dst.isEmpty ||
        RegExp(r'/0+$').hasMatch(dst) ||
        dst.toLowerCase().startsWith('autogroup:internet')) {
      throw ApiException(strings.ackTierSubnetOnly);
    }
    return (
      prepend: <tier.Json>[
        {
          'action': 'drop',
          'proto': '*',
          'src': [dst],
          'dst': ['*:*'],
        },
      ],
      append: <tier.Json>[
        {
          'action': 'accept',
          'proto': '*',
          'src': [src],
          'dst': ['$dst:*'],
        },
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    Widget option({
      required String id,
      required String title,
      required String subtitle,
      required IconData icon,
    }) {
      final selected = _scenario == id;
      return InkWell(
        borderRadius: BorderRadius.circular(t.radiusMedium),
        onTap: () => setState(() => _scenario = id),
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: selected ? t.inset : Colors.transparent,
            borderRadius: BorderRadius.circular(t.radiusMedium),
            border: Border.all(color: selected ? t.buttonPrimary : t.border),
          ),
          child: Row(
            spacing: 10,
            children: [
              Icon(icon, size: 18),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 2,
                  children: [
                    Text(title, style: Theme.of(context).textTheme.titleSmall),
                    Text(
                      subtitle,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }

    return AdvancedEditDialog<
      ({List<tier.Json> prepend, List<tier.Json> append})
    >(
      title: strings.ackTierQuickWizard,
      label: strings.add,
      active: widget.active,
      submit: _submit,
      content: (saving) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          option(
            id: 'mesh',
            title: strings.ackTierFullMeshAllow,
            subtitle: strings.ackTierFullMeshAllowDesc,
            icon: Icons.hub_outlined,
          ),
          option(
            id: 'oneway',
            title: strings.ackTierOneWayIsolate,
            subtitle: strings.ackTierOneWayIsolateDesc,
            icon: Icons.shield_outlined,
          ),
          if (_scenario == 'oneway') ...[
            advancedTextField(
              strings.ackTierIsolatedNode,
              _target,
              enabled: !saving,
              hint: 'tag:guest / group:iot / node:1',
            ),
            advancedTextField(
              strings.ackTierAllowedCallers,
              _source,
              enabled: !saving,
              hint: '*',
            ),
          ],
        ],
      ),
    );
  }
}

class _AckTierRuleEditDialog extends StatefulWidget {
  const _AckTierRuleEditDialog({
    required this.view,
    required this.existing,
    required this.active,
  });

  final AckTierPolicySource view;
  final tier.Json? existing;
  final bool Function() active;

  @override
  State<_AckTierRuleEditDialog> createState() => _AckTierRuleEditDialogState();
}

class _AckTierRuleEditDialogState extends State<_AckTierRuleEditDialog> {
  late String _action = _ackTierIsDrop(widget.existing?['action'])
      ? 'drop'
      : 'accept';
  late String _proto = switch (_ackTierText(widget.existing?['proto'])
      .trim()
      .toLowerCase()) {
    'tcp' => 'tcp',
    'udp' => 'udp',
    'icmp' => 'icmp',
    _ => '*',
  };
  late final _src = TextEditingController(
    text: widget.existing == null
        ? '*'
        : _ackTierList(widget.existing!['src']).join(', '),
  );
  late final _dst = TextEditingController(
    text: widget.existing == null
        ? '*:*'
        : _ackTierList(widget.existing!['dst']).join(', '),
  );

  @override
  void dispose() {
    _src.dispose();
    _dst.dispose();
    super.dispose();
  }

  List<String> _splitTokens(String text) => text
      .split(RegExp(r'[\s,]+'))
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toList();

  bool _isForbiddenToken(String token) {
    final target = token.split(':').first.trim();
    return token.toLowerCase().startsWith('autogroup:internet') ||
        RegExp(r'^(?:\[?(?:0\.0\.0\.0|::)/0+\]?)(?::|$)').hasMatch(token) ||
        widget.view.isHiddenHostAlias(target);
  }

  Future<tier.Json> _submit() async {
    final srcs = _splitTokens(_src.text);
    final dsts = _splitTokens(_dst.text);
    if (srcs.isEmpty || dsts.isEmpty) {
      throw ApiException(strings.ackTierInvalidAcl);
    }
    if (srcs.any(_isForbiddenToken) || dsts.any(_isForbiddenToken)) {
      throw ApiException(strings.ackTierSubnetOnly);
    }
    final normalizedDst = [
      for (final token in dsts) token.contains(':') ? token : '$token:*',
    ];
    return <String, Object?>{
      'action': _action,
      'proto': _proto,
      'src': srcs,
      'dst': normalizedDst,
    };
  }

  @override
  Widget build(BuildContext context) => AdvancedEditDialog<tier.Json>(
    title: widget.existing == null
        ? strings.ackTierAddAclRule
        : strings.ackTierEditAclRule,
    label: strings.save,
    active: widget.active,
    submit: _submit,
    content: (saving) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        AckwrapSelect<String>(
          label: strings.actions,
          value: _action,
          onChanged: saving
              ? null
              : (v) {
                  if (v != null) setState(() => _action = v);
                },
          items: [
            DropdownMenuItem(
              value: 'accept',
              child: Text(strings.ackTierAllow),
            ),
            DropdownMenuItem(value: 'drop', child: Text(strings.ackTierDrop)),
          ],
        ),
        AckwrapSelect<String>(
          label: strings.ackTierProtocol,
          value: _proto,
          onChanged: saving
              ? null
              : (v) {
                  if (v != null) setState(() => _proto = v);
                },
          items: const [
            DropdownMenuItem(value: '*', child: Text('ALL (*)')),
            DropdownMenuItem(value: 'tcp', child: Text('TCP')),
            DropdownMenuItem(value: 'udp', child: Text('UDP')),
            DropdownMenuItem(value: 'icmp', child: Text('ICMP')),
          ],
        ),
        advancedTextField(
          strings.ackTierRuleSource,
          _src,
          key: const ValueKey('acktier-compact-rule-src'),
          enabled: !saving,
          hint: '* / group:ops / tag:server',
        ),
        advancedTextField(
          strings.ackTierRuleDestination,
          _dst,
          key: const ValueKey('acktier-compact-rule-dst'),
          enabled: !saving,
          hint: '*:443 / nas:22,443',
        ),
      ],
    ),
  );
}

class _AckTierGroupEditDialog extends StatefulWidget {
  const _AckTierGroupEditDialog({
    required this.existingName,
    required this.existingMembers,
    required this.active,
  });

  final String? existingName;
  final List<String> existingMembers;
  final bool Function() active;

  @override
  State<_AckTierGroupEditDialog> createState() =>
      _AckTierGroupEditDialogState();
}

class _AckTierGroupEditDialogState extends State<_AckTierGroupEditDialog> {
  late final _name = TextEditingController(
    text: widget.existingName ?? 'group:',
  );
  late final _members = TextEditingController(
    text: widget.existingMembers.join(', '),
  );

  @override
  void dispose() {
    _name.dispose();
    _members.dispose();
    super.dispose();
  }

  Future<({String name, List<String> members})> _submit() async {
    var name = _name.text.trim();
    if (name.isEmpty) throw ApiException(strings.ackTierInvalidAcl);
    if (!name.startsWith('group:')) name = 'group:$name';
    final members = _members.text
        .split(RegExp(r'[\s,]+'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    return (name: name, members: members);
  }

  @override
  Widget build(BuildContext context) =>
      AdvancedEditDialog<({String name, List<String> members})>(
        title: strings.ackTierAddGroup,
        label: strings.save,
        active: widget.active,
        submit: _submit,
        content: (saving) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 10,
          children: [
            advancedTextField(
              strings.name,
              _name,
              enabled: !saving,
              hint: 'group:ops',
            ),
            advancedTextField(
              strings.ackTierDraftMembers,
              _members,
              enabled: !saving,
              lines: 2,
            ),
          ],
        ),
      );
}

class _AckTierHostEditDialog extends StatefulWidget {
  const _AckTierHostEditDialog({
    required this.view,
    required this.existingName,
    required this.existingAddress,
    required this.active,
  });

  final AckTierPolicySource view;
  final String? existingName;
  final String existingAddress;
  final bool Function() active;

  @override
  State<_AckTierHostEditDialog> createState() => _AckTierHostEditDialogState();
}

class _AckTierHostEditDialogState extends State<_AckTierHostEditDialog> {
  late final _name = TextEditingController(text: widget.existingName ?? '');
  late final _address = TextEditingController(text: widget.existingAddress);

  @override
  void dispose() {
    _name.dispose();
    _address.dispose();
    super.dispose();
  }

  Future<({String name, String address})> _submit() async {
    final name = _name.text.trim();
    final address = _address.text.trim();
    if (name.isEmpty || address.isEmpty) {
      throw ApiException(strings.ackTierInvalidAcl);
    }
    if (RegExp(r'/0+$').hasMatch(address) ||
        (widget.existingName == null && widget.view.isHiddenHostAlias(name))) {
      throw ApiException(strings.ackTierSubnetOnly);
    }
    return (name: name, address: address);
  }

  @override
  Widget build(BuildContext context) =>
      AdvancedEditDialog<({String name, String address})>(
        title: strings.ackTierAddHostAlias,
        label: strings.save,
        active: widget.active,
        submit: _submit,
        content: (saving) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 10,
          children: [
            advancedTextField(
              strings.name,
              _name,
              enabled: !saving,
              hint: 'nas',
            ),
            advancedTextField(
              strings.address,
              _address,
              enabled: !saving,
              hint: '10.77.0.10',
            ),
          ],
        ),
      );
}

class _AckTierConnectivityDialog extends StatefulWidget {
  const _AckTierConnectivityDialog({required this.view, required this.onClose});

  final AckTierPolicySource view;
  final VoidCallback onClose;

  @override
  State<_AckTierConnectivityDialog> createState() =>
      _AckTierConnectivityDialogState();
}

class _AckTierConnectivityDialogState
    extends State<_AckTierConnectivityDialog> {
  final _src = TextEditingController(text: '*');
  final _dst = TextEditingController(text: '*');
  final _port = TextEditingController(text: '443');
  String _proto = 'tcp';

  @override
  void dispose() {
    _src.dispose();
    _dst.dispose();
    _port.dispose();
    super.dispose();
  }

  (bool allowed, int? ruleNumber) _evaluate() {
    final src = _src.text.trim();
    final dst = _dst.text.trim();
    final port = _port.text.trim();
    for (final (idx, rule) in widget.view.visibleRules) {
      final ruleProto = _ackTierText(rule['proto']).trim().toLowerCase();
      if (ruleProto.isNotEmpty &&
          ruleProto != '*' &&
          ruleProto != 'any' &&
          ruleProto != _proto) {
        continue;
      }
      final srcs = _ackTierList(rule['src']);
      final srcMatch =
          srcs.contains('*') ||
          srcs.contains('autogroup:overlay') ||
          srcs.contains(src);
      if (!srcMatch) continue;
      final dsts = _ackTierList(rule['dst']);
      final dstMatch = dsts.any((token) {
        final sep = token.lastIndexOf(':');
        final host = sep < 0 ? token : token.substring(0, sep);
        final ports = sep < 0 ? '*' : token.substring(sep + 1);
        final hostOk =
            host == '*' || host == 'autogroup:overlay' || host == dst;
        final portOk =
            ports == '*' ||
            port.isEmpty ||
            ports.split(',').map((p) => p.trim()).contains(port);
        return hostOk && portOk;
      });
      if (!dstMatch) continue;
      return (!_ackTierIsDrop(rule['action']), idx + 1);
    }
    return (false, null);
  }

  @override
  Widget build(BuildContext context) {
    final (allowed, matched) = _evaluate();
    final t = AckwrapTokens.of(context);
    return AckwrapDialog(
      title: Text(strings.ackTierTestConnectivity),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          AckwrapSelect<String>(
            label: strings.ackTierProtocol,
            value: _proto,
            onChanged: (v) {
              if (v != null) setState(() => _proto = v);
            },
            items: const [
              DropdownMenuItem(value: 'tcp', child: Text('TCP')),
              DropdownMenuItem(value: 'udp', child: Text('UDP')),
              DropdownMenuItem(value: 'icmp', child: Text('ICMP')),
            ],
          ),
          AckwrapField(
            label: strings.ackTierRuleSource,
            child: TextField(
              controller: _src,
              onChanged: (_) => setState(() {}),
            ),
          ),
          AckwrapField(
            label: strings.ackTierRuleDestination,
            child: TextField(
              controller: _dst,
              onChanged: (_) => setState(() {}),
            ),
          ),
          AckwrapField(
            label: strings.port,
            child: TextField(
              controller: _port,
              keyboardType: TextInputType.number,
              onChanged: (_) => setState(() {}),
            ),
          ),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: t.inset,
              borderRadius: BorderRadius.circular(t.radiusMedium),
              border: Border.all(color: allowed ? t.success : t.error),
            ),
            child: Text(
              matched == null
                  ? strings.ackTierConnectivityDenied
                  : '${allowed ? strings.ackTierConnectivityAllowed : strings.ackTierConnectivityDenied} (#$matched)',
              style: TextStyle(
                fontWeight: FontWeight.w600,
                color: allowed ? t.success : t.error,
              ),
            ),
          ),
        ],
      ),
      actions: [
        AckwrapActionButton(
          label: strings.close,
          variant: AckwrapButtonVariant.primary,
          onPressed: widget.onClose,
        ),
      ],
    );
  }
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
    final compact = _ackTierCompact(context);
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
                width: compact ? 170 : 210,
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
        else if (compact)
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
