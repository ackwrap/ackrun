part of 'acktier_page.dart';

enum _P2PPolicySubTab { acl, members }

class _AckTierP2PPolicyPanel extends StatefulWidget {
  const _AckTierP2PPolicyPanel({
    required this.api,
    required this.backend,
    required this.p2pStatus,
    required this.nodeStatus,
    required this.refreshRevision,
    required this.onRefreshWorkbench,
  });

  final AckTierApi api;
  final AckwrapNodeBackend backend;
  final tier.Json? p2pStatus;
  final tier.Json? nodeStatus;
  final int refreshRevision;
  final VoidCallback onRefreshWorkbench;

  @override
  State<_AckTierP2PPolicyPanel> createState() => _AckTierP2PPolicyPanelState();
}

class _AckTierP2PPolicyPanelState extends State<_AckTierP2PPolicyPanel> {
  final _dialogs = SourceDialogScope();
  _P2PPolicySubTab _subTab = _P2PPolicySubTab.acl;
  AckTierP2PPolicySnapshot? _snapshot;
  AckTierPolicySource? _working;
  String _aclQuery = '';
  bool _dirty = false;
  bool _loading = false;
  bool _busy = false;
  Object? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(_AckTierP2PPolicyPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshRevision != widget.refreshRevision ||
        (!_dirty &&
            oldWidget.p2pStatus?['policyVersion'] !=
                widget.p2pStatus?['policyVersion'])) {
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    _dialogs.dispose();
    super.dispose();
  }

  Future<void> _load({bool discardDraft = false}) async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final snap = await widget.api.p2pPolicy();
      if (!mounted) return;
      setState(() {
        _snapshot = snap;
        if (!_dirty || discardDraft || _working == null) {
          _working = AckTierPolicySource.fromJson(
            jsonDecode(jsonEncode(snap.policy)) as Map<String, Object?>,
          );
          _dirty = false;
        }
      });
    } catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _publishPolicy() async {
    final current = _working;
    final snap = _snapshot;
    if (_busy || current == null || snap == null) return;
    final networkId = _ackTierName(
      snap.networkId,
      _ackTierText(widget.p2pStatus?['networkId']),
    );
    final expectedVersion = _ackTierName(
      snap.versionText,
      snap.version > 0 ? '${snap.version}' : '1',
    );
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.api.publishP2PPolicy(
        policy: Map<String, dynamic>.from(current.policy),
        networkId: networkId,
        expectedVersion: expectedVersion,
      );
      if (!mounted) return;
      _dirty = false;
      await _load(discardDraft: true);
      if (!mounted) return;
      setState(() => _busy = false);
      widget.onRefreshWorkbench();
      _ackTierSuccess(context, strings.ackTierP2PPolicyPublished);
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() => _error = error);
      if (error.code == 'ACKTIER_P2P_POLICY_CONFLICT') {
        widget.onRefreshWorkbench();
      }
    } catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted && _busy) setState(() => _busy = false);
    }
  }

  Future<void> _approvePending(String nodeKey) async {
    if (_busy || nodeKey.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.backend.p2pApprove(nodeKey);
      if (!mounted) return;
      await _load();
      if (!mounted) return;
      setState(() => _busy = false);
      widget.onRefreshWorkbench();
      _ackTierSuccess(context, strings.ackTierP2PMemberApproved);
    } on tier.AppFailure catch (error) {
      if (mounted)
        setState(() => _error = ApiException(error.detail ?? error.code));
    } catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted && _busy) setState(() => _busy = false);
    }
  }

  Future<void> _revokePeer(String nodeKey, {String? name}) async {
    if (_busy || nodeKey.isEmpty) return;
    final label = _ackTierName(name ?? '', _ackTierShortKey(nodeKey));
    final confirmed = await _dialogs.show<bool>(
      context,
      (_) => AdvancedEditDialog<bool>(
        title: strings.ackTierP2PRevokeAction,
        label: strings.ackTierP2PRevokeAction,
        active: () => mounted,
        variant: AckwrapButtonVariant.danger,
        content: (_) => Text(strings.ackTierRemoveMemberHint(label)),
        submit: () async => true,
      ),
    );
    if (!mounted || confirmed != true) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.backend.p2pRevoke(nodeKey);
      if (!mounted) return;
      await _load();
      if (!mounted) return;
      setState(() => _busy = false);
      widget.onRefreshWorkbench();
      _ackTierSuccess(context, strings.ackTierP2PMemberRevoked);
    } on tier.AppFailure catch (error) {
      if (mounted)
        setState(() => _error = ApiException(error.detail ?? error.code));
    } catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted && _busy) setState(() => _busy = false);
    }
  }

  Future<void> _createInvite() async {
    final invite = await _dialogs.show<String>(
      context,
      (_) => _AckTierP2PInviteDialog(
        backend: widget.backend,
        active: () => mounted,
      ),
    );
    if (!mounted || invite == null || invite.isEmpty) return;
    await _dialogs.show<void>(
      context,
      (dialogContext) => AckwrapDialog(
        title: Text(strings.ackTierP2PInviteCreate),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 10,
          children: [
            SelectableText(
              invite,
              style: const TextStyle(fontFamily: 'Consolas', fontSize: 12.5),
            ),
          ],
        ),
        actions: [
          AckwrapActionButton(
            label: strings.copy,
            icon: Icons.content_copy_rounded,
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: invite));
              if (dialogContext.mounted) {
                _ackTierSuccess(dialogContext, strings.copyed);
              }
            },
          ),
          AckwrapActionButton(
            label: strings.close,
            variant: AckwrapButtonVariant.primary,
            onPressed: () => Navigator.of(dialogContext).pop(),
          ),
        ],
      ),
    );
  }

  void _mutatePolicy(void Function(tier.Json policy) edit) {
    final current = _working;
    if (current == null || _busy) return;
    setState(() {
      _working = current.editAcl(edit);
      _dirty = true;
      _error = null;
    });
  }

  bool _isAdminMember(tier.Json member, String selfKey) {
    final key = _ackTierText(member['nodeKey']).trim();
    if (selfKey.isNotEmpty && key == selfKey) return true;
    if (member['isAdmin'] == true ||
        _ackTierText(member['role']).toLowerCase() == 'admin') {
      return true;
    }
    final tags = _ackTierList(member['tags']);
    return tags.any(
      (tag) => tag.toLowerCase() == 'tag:admin' || tag.toLowerCase() == 'admin',
    );
  }

  @override
  Widget build(BuildContext context) {
    final insets =
        WorkspacePageInsets.maybeOf(context) ??
        WorkspacePageInsets.forWidth(MediaQuery.sizeOf(context).width);
    final compact = _ackTierCompact(context);
    final t = AckwrapTokens.of(context);
    final working = _working;
    final snap = _snapshot;
    final p2p = widget.p2pStatus;
    final networkId = _ackTierName(
      snap?.networkId ?? '',
      _ackTierText(p2p?['networkId']),
    );
    final versionText = _ackTierName(
      snap?.versionText ?? '',
      p2p?['policyVersion'] is num && (p2p!['policyVersion'] as num) > 0
          ? '${(p2p['policyVersion'] as num).toInt()}'
          : '',
    );
    final pendingJoins = switch (p2p?['pendingJoins']) {
      final List<Object?> items =>
        items.whereType<Map<String, Object?>>().toList(growable: false),
      _ => const <Map<String, Object?>>[],
    };
    final members = working?.members ?? const <tier.Json>[];
    final ruleCount = working?.visibleRules.length ?? 0;

    final headerCard = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: compact ? 8 : 10,
      children: [
        Container(
          key: const ValueKey('acktier-p2p-policy-summary'),
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 10 : 14,
            vertical: compact ? 8 : 10,
          ),
          decoration: BoxDecoration(
            color: t.panelInset(context),
            borderRadius: BorderRadius.circular(t.radiusMedium),
            border: Border.all(color: t.border),
          ),
          child: Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  tier.CockpitStatusPill(
                    label: strings.ackTierP2PAdminBadge,
                    tone: tier.PillTone.ok,
                    dot: true,
                    compact: true,
                  ),
                  if (versionText.isNotEmpty)
                    AckwrapMobilePill('v$versionText', highlight: true),
                  if (networkId.isNotEmpty)
                    Text(
                      networkId,
                      style: Theme.of(context).textTheme.bodySmall
                          ?.copyWith(fontFamily: 'Consolas'),
                    ),
                  Text(
                    '${strings.ackTierRuleCount}: $ruleCount · ${strings.ackTierDraftMembers}: ${members.length}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  if (_dirty)
                    tier.CockpitStatusPill(
                      label: strings.ackTierP2PUnsavedChanges,
                      tone: tier.PillTone.warn,
                      compact: true,
                    ),
                ],
              ),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  AckwrapActionButton(
                    label: _dirty
                        ? strings.ackTierP2PResetDraft
                        : strings.refresh,
                    icon: Icons.refresh_rounded,
                    size: AckwrapButtonSize.toolbar,
                    onPressed: _busy || _loading
                        ? null
                        : () => _load(discardDraft: _dirty),
                  ),
                  AckwrapActionButton(
                    key: const ValueKey('acktier-p2p-publish-policy'),
                    label: strings.ackTierP2PPublishPolicy,
                    icon: Icons.verified_user_outlined,
                    size: AckwrapButtonSize.toolbar,
                    variant: AckwrapButtonVariant.primary,
                    onPressed: _busy || _loading || working == null
                        ? null
                        : _publishPolicy,
                  ),
                ],
              ),
            ],
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: AckwrapTabStrip(
            key: const ValueKey('acktier-p2p-policy-tabs'),
            selected: _subTab.index,
            wrap: false,
            children: [
              AckwrapChoice(
                key: const ValueKey('acktier-p2p-tab-acl'),
                label: '${strings.ackTierAclRules} ($ruleCount)',
                icon: Icons.rule_rounded,
                tab: true,
                selected: _subTab == _P2PPolicySubTab.acl,
                onPressed: () => setState(() => _subTab = _P2PPolicySubTab.acl),
              ),
              AckwrapChoice(
                key: const ValueKey('acktier-p2p-tab-members'),
                label: pendingJoins.isEmpty
                    ? '${strings.ackTierMembersTab} (${members.length})'
                    : '${strings.ackTierMembersTab} (${members.length} · ${pendingJoins.length})',
                icon: Icons.group_outlined,
                tab: true,
                selected: _subTab == _P2PPolicySubTab.members,
                onPressed: () =>
                    setState(() => _subTab = _P2PPolicySubTab.members),
              ),
            ],
          ),
        ),
        if (_loading || _busy) const LinearProgressIndicator(),
        if (_error case final error?) _ackTierError(error),
      ],
    );

    if (working == null) {
      return Padding(padding: insets, child: headerCard);
    }

    if (_subTab == _P2PPolicySubTab.acl && !compact) {
      return Padding(
        padding: insets,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 10,
          children: [
            headerCard,
            Expanded(
              child: tier.AckTierWorkbenchLayout(
                maxWidth: double.infinity,
                padding: EdgeInsets.zero,
                child: tier.StudioAclTab(
                  key: const ValueKey('acktier-p2p-rule-table'),
                  showExitInfo: false,
                  compactWorkbench: true,
                  policy: working.policy,
                  basePolicy: snap?.policy,
                  basePolicyLabel: strings.ackTierCurrentAuthorization,
                  members: working.members,
                  rules: working.rules,
                  groups: working.groups,
                  hosts: working.hosts,
                  query: _aclQuery,
                  onQueryChanged: (v) => setState(() => _aclQuery = v),
                  mutatePolicy: _mutatePolicy,
                ),
              ),
            ),
          ],
        ),
      );
    }

    return SingleChildScrollView(
      padding: insets,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: compact ? 10 : 12,
        children: [
          headerCard,
          if (_subTab == _P2PPolicySubTab.acl)
            _AckTierCompactAclEditor(
              tableKey: const ValueKey('acktier-p2p-rule-table'),
              view: working,
              base: snap == null
                  ? null
                  : AckTierPolicySource.fromJson(snap.policy),
              mutate: _mutatePolicy,
            )
          else
            _buildMembersSection(
              context,
              compact: compact,
              pendingJoins: pendingJoins,
              members: members,
            ),
        ],
      ),
    );
  }

  Widget _buildMembersSection(
    BuildContext context, {
    required bool compact,
    required List<Map<String, Object?>> pendingJoins,
    required List<tier.Json> members,
  }) {
    final t = AckwrapTokens.of(context);
    final selfKey = _ackTierText(widget.nodeStatus?['selfNodePublicKey'])
        .trim();
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: EdgeInsets.all(compact ? 10 : 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 6,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  strings.ackTierP2PPendingTitle,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                AckwrapActionButton(
                  key: const ValueKey('acktier-p2p-invite'),
                  label: strings.ackTierP2PInviteCreate,
                  icon: Icons.qr_code_2_rounded,
                  size: AckwrapButtonSize.toolbar,
                  variant: AckwrapButtonVariant.primary,
                  onPressed: _busy ? null : _createInvite,
                ),
              ],
            ),
            if (pendingJoins.isEmpty)
              Text(
                strings.ackTierNoRequests,
                style: Theme.of(context).textTheme.bodySmall,
              )
            else if (compact)
              AckwrapMobileTable(
                key: const ValueKey('acktier-p2p-pending-table'),
                rowCount: pendingJoins.length,
                rowIdentity: (row) =>
                    _ackTierText(pendingJoins[row]['nodeKey']).isEmpty
                    ? row
                    : _ackTierText(pendingJoins[row]['nodeKey']),
                columns: [
                  AckwrapMobileColumn(strings.ackTierRequests),
                  AckwrapMobileColumn(
                    strings.actions,
                    width: 68,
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
                  final item = pendingJoins[row];
                  final nodeKey = _ackTierText(item['nodeKey']);
                  final hostname = _ackTierName(
                    _ackTierText(item['hostname']),
                    strings.ackTierRequestDevice,
                  );
                  return [
                    AckwrapMobileTitleCell(
                      title: hostname,
                      subtitle: _ackTierShortKey(nodeKey),
                      monospaceSubtitle: true,
                    ),
                    AckwrapActionButton(
                      key: ValueKey('acktier-p2p-approve-$nodeKey'),
                      label: strings.ackTierP2PApproveAction,
                      size: AckwrapButtonSize.row,
                      variant: AckwrapButtonVariant.primary,
                      onPressed: _busy || nodeKey.isEmpty
                          ? null
                          : () => _approvePending(nodeKey),
                    ),
                    AckwrapMobileChevron(
                      expanded: scope.expanded,
                      onTap: scope.toggleExpanded,
                      label: strings.details,
                    ),
                  ];
                },
                expandedBuilder: (context, row) {
                  final item = pendingJoins[row];
                  final nodeKey = _ackTierText(item['nodeKey']);
                  final requestedAt = _ackTierText(item['requestedAt']);
                  return AckwrapMobileDetailDrawer(
                    items: [
                      AckwrapMobileDetailItem(
                        strings.ackTierPublicKey,
                        SelectableText(
                          nodeKey,
                          style: const TextStyle(fontFamily: 'Consolas'),
                        ),
                        fullWidth: true,
                      ),
                      if (requestedAt.isNotEmpty)
                        AckwrapMobileDetailItem(
                          strings.ackTierLastSeen,
                          Text(requestedAt),
                        ),
                    ],
                    actions: [
                      AckwrapActionButton(
                        label: strings.ackTierP2PApproveAction,
                        size: AckwrapButtonSize.row,
                        variant: AckwrapButtonVariant.primary,
                        onPressed: _busy || nodeKey.isEmpty
                            ? null
                            : () => _approvePending(nodeKey),
                      ),
                      AckwrapActionButton(
                        key: ValueKey('acktier-p2p-revoke-pending-$nodeKey'),
                        label: strings.ackTierP2PRevokeAction,
                        size: AckwrapButtonSize.row,
                        variant: AckwrapButtonVariant.danger,
                        onPressed: _busy || nodeKey.isEmpty
                            ? null
                            : () => _revokePeer(
                                nodeKey,
                                name: _ackTierText(item['hostname']),
                              ),
                      ),
                    ],
                  );
                },
              )
            else
              AckwrapTable(
                key: const ValueKey('acktier-p2p-pending-table'),
                outlined: true,
                shrinkWrap: true,
                minimumWidth: 620,
                rowCount: pendingJoins.length,
                columns: [
                  (strings.name, 16),
                  (strings.ackTierPublicKey, 30),
                  (strings.actions, 16),
                ],
                cells: (context, row) {
                  final item = pendingJoins[row];
                  final nodeKey = _ackTierText(item['nodeKey']);
                  final hostname = _ackTierName(
                    _ackTierText(item['hostname']),
                    strings.ackTierRequestDevice,
                  );
                  return [
                    Text(hostname),
                    SelectableText(
                      nodeKey,
                      style: const TextStyle(fontFamily: 'Consolas'),
                    ),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        AckwrapActionButton(
                          key: ValueKey('acktier-p2p-approve-$nodeKey'),
                          label: strings.ackTierP2PApproveAction,
                          size: AckwrapButtonSize.row,
                          variant: AckwrapButtonVariant.primary,
                          onPressed: _busy || nodeKey.isEmpty
                              ? null
                              : () => _approvePending(nodeKey),
                        ),
                        AckwrapActionButton(
                          key: ValueKey('acktier-p2p-revoke-pending-$nodeKey'),
                          label: strings.ackTierP2PRevokeAction,
                          size: AckwrapButtonSize.row,
                          variant: AckwrapButtonVariant.danger,
                          onPressed: _busy || nodeKey.isEmpty
                              ? null
                              : () => _revokePeer(nodeKey, name: hostname),
                        ),
                      ],
                    ),
                  ];
                },
                compactRow: (context, row) {
                  final item = pendingJoins[row];
                  final nodeKey = _ackTierText(item['nodeKey']);
                  final hostname = _ackTierName(
                    _ackTierText(item['hostname']),
                    strings.ackTierRequestDevice,
                  );
                  return _AckTierItem(
                    title: hostname,
                    lines: [nodeKey],
                    actions: [
                      AckwrapActionButton(
                        label: strings.ackTierP2PApproveAction,
                        onPressed: _busy || nodeKey.isEmpty
                            ? null
                            : () => _approvePending(nodeKey),
                      ),
                    ],
                  );
                },
              ),
            const Divider(height: 1),
            Text(
              '${strings.ackTierP2PMembersTitle} (${members.length})',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            if (members.isEmpty)
              Text(
                strings.ackTierNoMembers,
                style: Theme.of(context).textTheme.bodySmall,
              )
            else if (compact)
              AckwrapMobileTable(
                key: const ValueKey('acktier-p2p-members-table'),
                rowCount: members.length,
                rowIdentity: (row) =>
                    _ackTierText(members[row]['nodeKey']).isEmpty
                    ? row
                    : _ackTierText(members[row]['nodeKey']),
                columns: [
                  AckwrapMobileColumn(strings.ackTierP2PMembersTitle),
                  AckwrapMobileColumn(
                    strings.status,
                    width: 64,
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
                  final member = members[row];
                  final nodeKey = _ackTierText(member['nodeKey']);
                  final name = _ackTierName(
                    _ackTierText(member['name']),
                    _ackTierShortKey(nodeKey),
                  );
                  final ipv4 = _ackTierText(member['ipv4']);
                  final ipv6 = _ackTierText(member['ipv6']);
                  final isAdmin = _isAdminMember(member, selfKey);
                  return [
                    AckwrapMobileTitleCell(
                      title: name,
                      subtitle: [
                        if (ipv4.isNotEmpty)
                          ipv4
                        else if (ipv6.isNotEmpty)
                          ipv6,
                        _ackTierShortKey(nodeKey),
                      ].where((s) => s.isNotEmpty).join(' · '),
                    ),
                    AckwrapMobilePill(
                      isAdmin
                          ? strings.ackTierP2PRoleAdmin
                          : strings.ackTierP2PRoleMember,
                      highlight: isAdmin,
                      color: isAdmin ? null : t.secondary,
                    ),
                    AckwrapMobileChevron(
                      expanded: scope.expanded,
                      onTap: scope.toggleExpanded,
                      label: strings.details,
                    ),
                  ];
                },
                expandedBuilder: (context, row) {
                  final member = members[row];
                  final nodeKey = _ackTierText(member['nodeKey']);
                  final name = _ackTierName(
                    _ackTierText(member['name']),
                    _ackTierShortKey(nodeKey),
                  );
                  final ipv4 = _ackTierText(member['ipv4']);
                  final ipv6 = _ackTierText(member['ipv6']);
                  final tags = _ackTierList(member['tags']);
                  final routes = _ackTierList(member['routes'])
                      .where((r) => !RegExp(r'/0+$').hasMatch(r.trim()))
                      .toList();
                  final isAdmin = _isAdminMember(member, selfKey);
                  return AckwrapMobileDetailDrawer(
                    items: [
                      AckwrapMobileDetailItem(
                        strings.ackTierPublicKey,
                        SelectableText(
                          nodeKey,
                          style: const TextStyle(fontFamily: 'Consolas'),
                        ),
                        fullWidth: true,
                      ),
                      if (ipv4.isNotEmpty)
                        AckwrapMobileDetailItem(
                          strings.ackTierVirtualIpv4,
                          SelectableText(ipv4),
                        ),
                      if (ipv6.isNotEmpty)
                        AckwrapMobileDetailItem(
                          strings.ackTierVirtualIpv6,
                          SelectableText(ipv6),
                        ),
                      if (tags.isNotEmpty)
                        AckwrapMobileDetailItem(
                          strings.ackTierTags,
                          Text(tags.join(', ')),
                          fullWidth: true,
                        ),
                      if (routes.isNotEmpty)
                        AckwrapMobileDetailItem(
                          strings.ackTierAuthorizedRoutes,
                          Text(routes.join(', ')),
                          fullWidth: true,
                        ),
                    ],
                    actions: [
                      if (!isAdmin && nodeKey.isNotEmpty)
                        AckwrapActionButton(
                          key: ValueKey('acktier-p2p-revoke-member-$nodeKey'),
                          label: strings.ackTierP2PRevokeAction,
                          size: AckwrapButtonSize.row,
                          variant: AckwrapButtonVariant.danger,
                          onPressed: _busy
                              ? null
                              : () => _revokePeer(nodeKey, name: name),
                        ),
                    ],
                  );
                },
              )
            else
              AckwrapTable(
                key: const ValueKey('acktier-p2p-members-table'),
                outlined: true,
                shrinkWrap: true,
                minimumWidth: 680,
                rowCount: members.length,
                columns: [
                  (strings.name, 16),
                  (strings.address, 20),
                  (strings.ackTierTags, 14),
                  (strings.ackTierPublicKey, 24),
                  (strings.actions, 12),
                ],
                cells: (context, row) {
                  final member = members[row];
                  final nodeKey = _ackTierText(member['nodeKey']);
                  final name = _ackTierName(
                    _ackTierText(member['name']),
                    _ackTierShortKey(nodeKey),
                  );
                  final ipv4 = _ackTierText(member['ipv4']);
                  final ipv6 = _ackTierText(member['ipv6']);
                  final tags = _ackTierList(member['tags']);
                  final isAdmin = _isAdminMember(member, selfKey);
                  return [
                    Text(name),
                    SelectableText(
                      [ipv4, ipv6].where((s) => s.isNotEmpty).join(' · '),
                    ),
                    Text(
                      tags.isNotEmpty
                          ? tags.join(', ')
                          : (isAdmin
                                ? strings.ackTierP2PRoleAdmin
                                : strings.ackTierP2PRoleMember),
                    ),
                    SelectableText(
                      _ackTierShortKey(nodeKey),
                      style: const TextStyle(fontFamily: 'Consolas'),
                    ),
                    if (!isAdmin && nodeKey.isNotEmpty)
                      AckwrapActionButton(
                        key: ValueKey('acktier-p2p-revoke-member-$nodeKey'),
                        label: strings.ackTierP2PRevokeAction,
                        size: AckwrapButtonSize.row,
                        variant: AckwrapButtonVariant.danger,
                        onPressed: _busy
                            ? null
                            : () => _revokePeer(nodeKey, name: name),
                      )
                    else
                      const Text('—'),
                  ];
                },
                compactRow: (context, row) {
                  final member = members[row];
                  final nodeKey = _ackTierText(member['nodeKey']);
                  final name = _ackTierName(
                    _ackTierText(member['name']),
                    _ackTierShortKey(nodeKey),
                  );
                  return _AckTierItem(title: name, lines: [nodeKey]);
                },
              ),
          ],
        ),
      ),
    );
  }
}

class _AckTierP2PInviteDialog extends StatefulWidget {
  const _AckTierP2PInviteDialog({required this.backend, required this.active});

  final AckwrapNodeBackend backend;
  final bool Function() active;

  @override
  State<_AckTierP2PInviteDialog> createState() =>
      _AckTierP2PInviteDialogState();
}

class _AckTierP2PInviteDialogState extends State<_AckTierP2PInviteDialog> {
  final _hours = TextEditingController(text: '24');
  bool _autoApprove = false;

  @override
  void dispose() {
    _hours.dispose();
    super.dispose();
  }

  Future<String> _submit() async {
    final hours = int.tryParse(_hours.text.trim());
    if (hours == null || hours < 1 || hours > 24) {
      throw ApiException(strings.ackTierRequestRejected);
    }
    try {
      final res = await widget.backend.p2pInvite({
        'ttlSeconds': hours * 3600,
        'autoApprove': _autoApprove,
      });
      return _ackTierText(res['invite']);
    } on tier.AppFailure catch (error) {
      throw ApiException(error.detail ?? error.code);
    }
  }

  @override
  Widget build(BuildContext context) => AdvancedEditDialog<String>(
    title: strings.ackTierP2PInviteCreate,
    label: strings.ackTierP2PInviteCreate,
    active: widget.active,
    submit: _submit,
    content: (saving) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        advancedTextField(
          strings.ackTierKeyLifetime,
          _hours,
          enabled: !saving,
          keyboardType: TextInputType.number,
        ),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          value: _autoApprove,
          title: Text(strings.ackTierP2PApproveAction),
          onChanged: saving
              ? null
              : (v) => setState(() => _autoApprove = v == true),
        ),
      ],
    ),
  );
}
