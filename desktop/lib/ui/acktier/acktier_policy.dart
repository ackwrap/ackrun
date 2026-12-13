part of 'acktier_page.dart';

class _AckTierPolicyPanel extends StatefulWidget {
  const _AckTierPolicyPanel({
    required this.center,
    required this.files,
    required this.devices,
    required this.status,
    required this.onPublished,
  });

  final AckTierApi center;
  AckTierPolicyApi get api => center.policy;
  final AckTierFiles files;
  final List<AckTierDevice> devices;
  final tier.Json? status;
  final VoidCallback onPublished;

  @override
  State<_AckTierPolicyPanel> createState() => _AckTierPolicyPanelState();
}

enum _PolicyTab { rules, members, keys, dns, source }

class _AckTierPolicyPanelState extends State<_AckTierPolicyPanel>
    with SingleTickerProviderStateMixin {
  final _dialogs = SourceDialogScope();
  late final _tabs = cockpit.TabController(
    length: _PolicyTab.values.length,
    vsync: this,
  );
  _PolicyTab _tab = _PolicyTab.rules;
  bool _publication = false;
  List<AckTierDraftInfo> _drafts = const [];
  AckTierActivePolicy? _active;
  AckTierDraft? _draft;
  AckTierPolicySource? _pending;
  String? _selecting;
  Object? _error;
  bool _busy = false;

  bool _connected() => mounted;

  @override
  void initState() {
    super.initState();
    _tabs.addListener(_switchTab);
    unawaited(_refresh());
  }

  void _switchTab() {
    final next = _PolicyTab.values[_tabs.index];
    if (_tab == next) return;
    setState(() {
      _tab = next;
      _publication = false;
    });
  }

  @override
  void didUpdateWidget(_AckTierPolicyPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.devices != widget.devices && _pending == null) {
      unawaited(_refresh());
    }
  }

  @override
  void dispose() {
    _tabs.dispose();
    _dialogs.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() operation) async {
    if (_busy || _dialogs.isOpen) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await operation();
    } catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _refresh() => _run(() async {
    final drafts = await widget.api.drafts();
    if (!mounted) return;
    final current = await widget.api.active();
    if (!mounted) return;
    final selected = _draft?.info.id;
    final id = drafts.any((draft) => draft.id == selected)
        ? selected
        : drafts.firstOrNull?.id;
    final draft = id == null ? null : await widget.api.draft(id);
    if (!mounted) return;
    setState(() {
      _drafts = drafts;
      _active = current;
      _draft = draft;
    });
  });

  void _select(String? id) {
    if (id == null || id == _draft?.info.id) return;
    unawaited(
      _run(() async {
        setState(() => _selecting = id);
        try {
          final draft = await widget.api.draft(id);
          if (mounted) setState(() => _draft = draft);
        } finally {
          if (mounted) setState(() => _selecting = null);
        }
      }),
    );
  }

  void _update(AckTierDraft draft, String message) {
    setState(() {
      final info = draft.info;
      final exists = _drafts.any((value) => value.id == info.id);
      _drafts = [
        if (!exists) info,
        for (final value in _drafts) value.id == info.id ? info : value,
      ];
      _draft = draft;
      _error = null;
    });
    _ackTierSuccess(context, message);
  }

  Future<void> _edit([AckTierDraft? original]) async {
    final result = await _dialogs.show<AckTierDraft>(
      context,
      (_) => _AckTierPolicyEditor(
        api: widget.api,
        files: widget.files,
        active: _connected,
        fromActive: _active?.hasActive == true,
        original: original,
      ),
    );
    if (mounted && result != null) _update(result, strings.ackTierDraftSaved);
  }

  Future<void> _delete(AckTierDraft draft) async {
    final deleted = await _dialogs.show<bool>(
      context,
      (_) => AdvancedEditDialog<bool>(
        title: strings.ackTierDeleteDraft,
        label: strings.delete,
        active: _connected,
        variant: AckwrapButtonVariant.danger,
        content: (_) => Text(strings.ackTierDeleteDraftHint(draft.info.name)),
        submit: () async {
          await widget.api.delete(draft.info);
          return true;
        },
      ),
    );
    if (!mounted || deleted != true) return;
    setState(() {
      _drafts = _drafts.where((value) => value.id != draft.info.id).toList();
      _draft = null;
      _error = null;
    });
    _ackTierSuccess(context, strings.ackTierDraftDeleted);
  }

  Future<void> _export(AckTierDraft draft) => _run(() async {
    final bytes = await widget.api.export(draft.info);
    if (!mounted) return;
    final saved = await widget.files.savePolicy(bytes);
    if (mounted && saved) {
      _ackTierSuccess(context, strings.ackTierPolicyExported);
    }
  });

  Future<void> _addMember(
    AckTierDraft draft,
    AckTierJoinRequest? request,
  ) async {
    final result = await _dialogs.show<AckTierDraft>(
      context,
      (_) => _AckTierMemberEditor(
        api: widget.api,
        draft: draft.info,
        active: _connected,
        request: request,
      ),
    );
    if (!mounted || result == null) return;
    _update(result, strings.ackTierMemberAdded);
  }

  Future<void> _removeMember(AckTierDraft draft, AckTierMember member) async {
    final result = await _dialogs.show<AckTierDraft>(
      context,
      (_) => AdvancedEditDialog<AckTierDraft>(
        title: strings.ackTierRemoveMember,
        label: strings.ackTierRemoveMember,
        active: _connected,
        variant: AckwrapButtonVariant.danger,
        content: (_) => Text(
          strings.ackTierRemoveMemberHint(
            _ackTierName(member.name, member.key),
          ),
        ),
        submit: () => widget.api.removeMember(draft.info, member.key),
      ),
    );
    if (mounted && result != null) {
      _update(result, strings.ackTierMemberRemoved);
    }
  }

  Future<void> _saveAcl(AckTierDraft draft, AckTierPolicySource pending) =>
      _run(() async {
        final saved = await widget.api.saveAcl(draft.info, pending.acl);
        if (!mounted) return;
        _pending = null;
        _update(saved, strings.ackTierAclSaved);
      });

  void _discardAcl() {
    setState(() {
      _pending = null;
      _error = null;
    });
    unawaited(_refresh());
  }

  @override
  Widget build(BuildContext context) {
    final draft = _draft;
    final compact = _ackTierCompact(context);
    final insets =
        WorkspacePageInsets.maybeOf(context) ??
        WorkspacePageInsets.forWidth(MediaQuery.sizeOf(context).width);
    final editing = _tab == _PolicyTab.rules && !_publication && draft != null;
    final view = _pending ?? draft?.view ?? _active?.source;
    final header = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_active case final active?) ...[
          _AckTierPolicyMetrics(
            view: view,
            status: widget.status,
            active: active,
          ),
          SizedBox(height: compact ? 8 : 12),
        ],
        Card(
          margin: EdgeInsets.zero,
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ExcludeFocus(
                excluding: _pending != null,
                child: AbsorbPointer(
                  absorbing: _pending != null,
                  child: Opacity(
                    opacity: _pending == null ? 1 : .6,
                    child: _policyTabs(context, view),
                  ),
                ),
              ),
              const Divider(height: 1),
              _toolbar(context, draft),
              const Divider(height: 1),
              if (_busy) const LinearProgressIndicator(),
              if (!editing)
                _body(draft)
              else ...[
                if (_pending == null && _error != null) _ackTierError(_error),
                if (draft.analysis.baseStale)
                  AckwrapNotice(message: strings.ackTierDraftStale),
              ],
            ],
          ),
        ),
      ],
    );
    if (!editing) {
      return SingleChildScrollView(
        key: ValueKey((_tab, _publication)),
        padding: insets,
        child: header,
      );
    }
    final current = _pending ?? draft.view;
    return Padding(
      padding: insets,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: NestedScrollView(
              key: ValueKey(draft.info.id),
              headerSliverBuilder: (_, _) => [
                SliverToBoxAdapter(child: header),
              ],
              body: _AckTierNodeDialogs(
                scope: _dialogs,
                child: AbsorbPointer(
                  absorbing: _busy,
                  child: _AckTierDraftRules(
                    view: current,
                    base: _active?.source,
                    mutate: (edit) {
                      if (!mounted ||
                          _busy ||
                          draft != _draft ||
                          current != (_pending ?? draft.view)) {
                        return;
                      }
                      setState(() {
                        _pending = current.editAcl(edit);
                        _error = null;
                      });
                    },
                  ),
                ),
              ),
            ),
          ),
          if (_pending case final pending?) ...[
            if (_error != null) _ackTierError(_error),
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 6,
                children: [
                  AckwrapActionButton(
                    label: strings.ackTierDiscardAcl,
                    onPressed: _busy ? null : _discardAcl,
                  ),
                  AckwrapActionButton(
                    label: strings.ackTierSaveAcl,
                    variant: AckwrapButtonVariant.primary,
                    onPressed: _busy ? null : () => _saveAcl(draft, pending),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _policyTabs(BuildContext context, AckTierPolicySource? view) {
    final t = AckwrapTokens.of(context);
    final compact = _ackTierCompact(context);
    final radius = BorderRadius.circular(20);
    final rules = view?.visibleRules.length ?? _active?.rules.length;
    final members = view?.members.length;
    final labels = [
      '${strings.ackTierAclRules}${rules == null ? '' : ' ($rules)'}',
      '${strings.ackTierMembersTab}${members == null ? '' : ' ($members)'}',
      strings.ackTierKeys,
      strings.ackTierDnsStun,
      strings.ackTierSourceTab,
    ];
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 10 : 16,
        vertical: compact ? 8 : 16,
      ),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: t.inset,
            borderRadius: radius,
            border: Border.all(color: t.border),
          ),
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: cockpit.TabBar(
              key: const ValueKey('acktier-policy-tabs'),
              controller: _tabs,
              isScrollable: true,
              tabAlignment: cockpit.TabAlignment.start,
              labelPadding: const EdgeInsets.symmetric(horizontal: 12),
              labelStyle: Theme.of(context).textTheme.labelMedium
                  ?.copyWith(fontSize: 13),
              labelColor: t.buttonText,
              unselectedLabelColor: t.text,
              indicatorSize: cockpit.TabBarIndicatorSize.tab,
              dividerHeight: 0,
              indicator: BoxDecoration(
                color: t.buttonPrimary,
                borderRadius: radius,
              ),
              splashBorderRadius: radius,
              onTap: (_) {
                if (_publication) setState(() => _publication = false);
              },
              tabs: [
                for (final label in labels)
                  cockpit.Tab(height: t.controlHeight(28), text: label),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _toolbar(BuildContext context, AckTierDraft? draft) {
    final compact = _ackTierCompact(context);
    return ColoredBox(
      color: AckwrapTokens.of(context).inset,
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 10 : 16,
          vertical: compact ? 6 : 7,
        ),
        child: tier.CockpitToolbar(
          leading: Wrap(
            spacing: compact ? 8 : 12,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (_drafts.isNotEmpty)
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: compact ? 168 : 200),
                  child: AckwrapSelect<String>(
                    label: strings.ackTierChooseDraft,
                    showLabel: false,
                    value: _selecting ?? draft?.info.id,
                    hint: strings.ackTierChooseDraft,
                    onChanged: _busy || _pending != null ? null : _select,
                    items: [
                      for (final item in _drafts)
                        DropdownMenuItem(
                          value: item.id,
                          child: Text(
                            _ackTierName(item.name, item.id),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                  ),
                ),
              if (_active case final active?)
                Text(
                  draft != null && _tab == _PolicyTab.rules && !_publication
                      ? strings.ackTierDraftOnly
                      : _ackTierAuthorizationLabel(
                          context,
                          active.authorization,
                        ),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
            ],
          ),
          trailing: [
            AckwrapActionButton(
              label: strings.ackTierNewDraft,
              variant: AckwrapButtonVariant.ghost,
              size: AckwrapButtonSize.toolbar,
              onPressed: _busy || _pending != null || _active == null
                  ? null
                  : () => _edit(),
            ),
            if (draft != null)
              AckwrapActionButton(
                label: strings.ackTierExportPolicy,
                variant: AckwrapButtonVariant.ghost,
                size: AckwrapButtonSize.toolbar,
                onPressed: _busy || _pending != null || !draft.analysis.valid
                    ? null
                    : () => _export(draft),
              ),
            AckwrapActionButton(
              label: _publication
                  ? strings.ackTierPolicy
                  : strings.ackTierOpenPublication,
              size: AckwrapButtonSize.toolbar,
              onPressed: _busy || _pending != null
                  ? null
                  : () => setState(() => _publication = !_publication),
            ),
          ],
        ),
      ),
    );
  }

  Widget _body(AckTierDraft? draft) {
    final compact = _ackTierCompact(context);
    return Padding(
      padding: EdgeInsets.all(compact ? 10 : 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          if (_error case final error?) _ackTierError(error),
          if (draft?.analysis.baseStale == true)
            AckwrapNotice(message: strings.ackTierDraftStale),
          if (_publication) ...[
            Text(strings.ackTierSignOffline),
            const SelectableText(
              'acktier owner sign --dir ./owner --policy ./policy.json --valid-for 168h',
            ),
            _AckTierPublicationPanel(
              api: widget.api,
              files: widget.files,
              onPublished: widget.onPublished,
            ),
          ] else
            ..._contents(draft),
        ],
      ),
    );
  }

  List<Widget> _contents(AckTierDraft? draft) {
    if (_tab == _PolicyTab.keys) return [_AckTierKeysPanel(widget.center)];
    if (_tab == _PolicyTab.members) {
      return [
        Text(
          strings.ackTierRequests,
          style: Theme.of(context).textTheme.titleSmall,
        ),
        if (draft == null && !_busy) Text(strings.ackTierChooseBeforeAdding),
        _AckTierRequestsPanel(
          widget.center,
          included: {
            for (final member in draft?.members ?? const <AckTierMember>[])
              member.key,
          },
          onAdd: draft == null || _busy
              ? null
              : (request) => _addMember(draft, request),
        ),
        const Divider(height: 1),
        if (draft != null)
          _AckTierMembers(
            members: draft.members,
            busy: _busy,
            onAdd: () => _addMember(draft, null),
            onRemove: (member) => _removeMember(draft, member),
          ),
        const Divider(height: 1),
        Text(
          strings.ackTierDevices,
          style: Theme.of(context).textTheme.titleSmall,
        ),
        _AckTierDeviceList(widget.devices),
      ];
    }
    if (draft == null) {
      final active = _active;
      if (_tab == _PolicyTab.rules && active != null && active.hasActive) {
        return [
          _AckTierActiveRules(
            rules: active.rules,
            title: active.source == null
                ? strings.ackTierCompiledRules
                : strings.ackTierAclRules,
            status: active.authorization?.isExpired == true
                ? strings.ackTierExpired
                : strings.ackTierCurrentAuthorization,
          ),
        ];
      }
      return [
        if (!_busy && _active != null) Text(strings.ackTierNoDrafts),
        if (_active case final active? when active.hasActive)
          _AckTierReview(review: active.review),
      ];
    }
    final canEditSource = !draft.view.hasHiddenSettings;
    if (_tab == _PolicyTab.dns) {
      return [
        _AckTierItem(
          title: strings.ackTierDnsStun,
          actions: [
            if (canEditSource)
              AckwrapActionButton(
                label: strings.ackTierEditPolicy,
                onPressed: _busy ? null : () => _edit(draft),
              ),
          ],
        ),
        SelectableText(
          const JsonEncoder.withIndent('  ').convert(draft.dnsStun),
        ),
      ];
    }
    return [
      _AckTierItem(
        title: _ackTierName(draft.info.name, draft.info.id),
        lines: [
          if (draft.info.note.isNotEmpty) draft.info.note,
          switch (draft.info.baseVersion) {
            null => strings.ackTierBasedOnAuthorization,
            '' => strings.ackTierInitialPolicy,
            final version => strings.ackTierBaseVersion(version),
          },
          _ackTierTime(context, DateTime.tryParse(draft.info.revision)),
        ],
        actions: [
          if (canEditSource)
            AckwrapActionButton(
              label: strings.ackTierEditPolicy,
              onPressed: _busy ? null : () => _edit(draft),
            ),
          AckwrapActionButton(
            label: strings.ackTierDeleteDraft,
            onPressed: _busy ? null : () => _delete(draft),
          ),
        ],
      ),
      if (canEditSource)
        SelectableText(draft.source)
      else
        Text(strings.ackTierRedactedPolicy),
      const Divider(height: 1),
      _AckTierAnalysisView(analysis: draft.analysis),
      if (_active case final active? when active.hasActive) ...[
        Text(strings.ackTierCurrentAuthorization),
        _AckTierReview(review: active.review),
      ],
    ];
  }
}
