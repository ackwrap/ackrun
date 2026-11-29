part of 'acktier_page.dart';

class _AckTierPolicyPanel extends StatefulWidget {
  const _AckTierPolicyPanel({
    required this.api,
    required this.files,
    required this.request,
    required this.onClearRequest,
    required this.onPublication,
  });

  final AckTierPolicyApi api;
  final AckTierFiles files;
  final AckTierJoinRequest? request;
  final VoidCallback onClearRequest, onPublication;

  @override
  State<_AckTierPolicyPanel> createState() => _AckTierPolicyPanelState();
}

class _AckTierPolicyPanelState extends State<_AckTierPolicyPanel> {
  final _dialogs = SourceDialogScope();
  List<AckTierDraftInfo> _drafts = const [];
  AckTierActivePolicy? _active;
  AckTierDraft? _draft;
  String? _selecting;
  Object? _error;
  bool _busy = false;

  bool _connected() => mounted;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  @override
  void dispose() {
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
    if (request != null) widget.onClearRequest();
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

  Future<void> _editRule(AckTierDraft draft, int? index) async {
    final rules = draft.rules.toList();
    final result = await _dialogs.show<AckTierDraft>(
      context,
      (_) => _AckTierRuleEditor(
        active: _connected,
        original: index == null ? null : rules[index],
        save: (rule) {
          final next = rules.toList();
          if (index == null) {
            next.add(rule);
          } else {
            next[index] = rule;
          }
          return widget.api.saveAcl(draft.info, {...draft.acl, 'acls': next});
        },
      ),
    );
    if (mounted && result != null) _update(result, strings.ackTierAclSaved);
  }

  Future<void> _removeRule(AckTierDraft draft, int index) async {
    final result = await _dialogs.show<AckTierDraft>(
      context,
      (_) => AdvancedEditDialog<AckTierDraft>(
        title: strings.ackTierDeleteRule,
        label: strings.delete,
        active: _connected,
        variant: AckwrapButtonVariant.danger,
        content: (_) => Text(strings.ackTierDeleteRuleHint),
        submit: () => widget.api.saveAcl(draft.info, {
          ...draft.acl,
          'acls': draft.rules.toList()..removeAt(index),
        }),
      ),
    );
    if (mounted && result != null) _update(result, strings.ackTierAclSaved);
  }

  Future<void> _moveRule(AckTierDraft draft, int index, int offset) =>
      _run(() async {
        final rules = draft.rules.toList();
        final rule = rules.removeAt(index);
        rules.insert(index + offset, rule);
        final result = await widget.api.saveAcl(draft.info, {
          ...draft.acl,
          'acls': rules,
        });
        if (mounted) _update(result, strings.ackTierAclSaved);
      });

  Future<void> _editAliases(AckTierDraft draft) async {
    final result = await _dialogs.show<AckTierDraft>(
      context,
      (_) => _AckTierAliasesEditor(
        active: _connected,
        acl: draft.acl,
        save: (acl) => widget.api.saveAcl(draft.info, acl),
      ),
    );
    if (mounted && result != null) _update(result, strings.ackTierAclSaved);
  }

  @override
  Widget build(BuildContext context) {
    final draft = _draft;
    final active = _active;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            AckwrapActionButton(
              label: strings.ackTierNewDraft,
              variant: AckwrapButtonVariant.primary,
              onPressed: _busy || active == null ? null : () => _edit(),
            ),
            AckwrapActionButton(
              label: strings.ackTierRefreshPolicy,
              icon: Icons.refresh_rounded,
              onPressed: _busy ? null : _refresh,
            ),
          ],
        ),
        if (_busy) const LinearProgressIndicator(),
        if (_error case final error?) _ackTierError(error),
        if (active != null) ...[
          _AckTierItem(
            title: strings.ackTierCurrentAuthorization,
            lines: [_ackTierAuthorizationLabel(context, active.authorization)],
          ),
          if (active.hasActive) _AckTierReview(review: active.review),
        ],
        if (_drafts.isNotEmpty)
          AckwrapSelect<String>(
            label: strings.ackTierChooseDraft,
            value: _selecting ?? draft?.info.id,
            hint: strings.ackTierChooseDraft,
            onChanged: _busy ? null : _select,
            items: [
              for (final draft in _drafts)
                DropdownMenuItem(
                  value: draft.id,
                  child: Text(
                    _ackTierName(draft.name, draft.id),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
          )
        else if (!_busy && active != null)
          Text(strings.ackTierNoDrafts),
        if (widget.request case final request? when draft == null)
          _requestNotice(request),
        if (draft != null) ...[
          const Divider(height: 1),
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
          if (draft.analysis.baseStale)
            AckwrapNotice(message: strings.ackTierDraftStale),
          const Divider(height: 1),
          _AckTierRules(
            rules: draft.rules,
            busy: _busy,
            onEdit: (index) => _editRule(draft, index),
            onRemove: (index) => _removeRule(draft, index),
            onMove: (index, offset) => _moveRule(draft, index, offset),
            onAliases: () => _editAliases(draft),
          ),
          const Divider(height: 1),
          _AckTierMembers(
            members: draft.members,
            request: widget.request,
            busy: _busy,
            onAdd: (request) => _addMember(draft, request),
            onRemove: (member) => _removeMember(draft, member),
            onClearRequest: widget.onClearRequest,
          ),
          const Divider(height: 1),
          _AckTierAnalysisView(analysis: draft.analysis),
          Wrap(
            runSpacing: 6,
            spacing: 8,
            children: [
              AckwrapActionButton(
                label: strings.ackTierExportPolicy,
                variant: AckwrapButtonVariant.primary,
                onPressed: _busy || !draft.analysis.valid
                    ? null
                    : () => _export(draft),
              ),
              AckwrapActionButton(
                label: strings.ackTierOpenPublication,
                onPressed: _busy ? null : widget.onPublication,
              ),
            ],
          ),
          Text(strings.ackTierSignOffline),
          const SelectableText(
            'acktier owner sign --dir ./owner --policy ./policy.json --valid-for 168h',
          ),
        ],
      ],
    );
  }

  Widget _requestNotice(AckTierJoinRequest request) => _AckTierItem(
    title: _ackTierName(request.hostname, strings.ackTierRequestDevice),
    lines: [strings.ackTierChooseBeforeAdding],
    actions: [
      AckwrapActionButton(
        label: strings.ackTierCancelRequest,
        onPressed: _busy ? null : widget.onClearRequest,
      ),
    ],
  );
}
