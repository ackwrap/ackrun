part of 'ai_workbench_page.dart';

String? _accountError(Object error) => switch (error) {
  ApiException(code: 'AI_MIXED_REQUIRED') => strings.aiExitMixedRequired,
  ApiException(code: 'AI_EXIT_UNAVAILABLE') => strings.aiExitUnavailable,
  ApiException(code: 'AI_ACCOUNT_UNAVAILABLE') => strings.aiAccountUnavailable,
  ApiException(code: 'AI_ACCOUNT_CHANGED') => strings.aiAccountChanged,
  ApiException(code: 'AI_ACCOUNT_LIMIT') => strings.aiAccountLimit,
  ApiException(code: 'AI_AUTH_FAILED') => strings.aiAuthFailed,
  ApiException(code: 'AI_AUTH_EXPIRED') => strings.aiAuthExpired,
  ApiException(code: 'AI_NEW_KEY') => strings.aiAccountEndpoint,
  _ => null,
};

bool _expiredAccount(_Row a) {
  final expires = (a['expires_at'] as num?)?.toInt() ?? 0;
  return expires > 0 && expires <= DateTime.now().millisecondsSinceEpoch;
}

bool _openRouter(String protocol, String url) =>
    protocol == 'openai' &&
    url.trim().replaceFirst(RegExp(r'/+$'), '') ==
        'https://openrouter.ai/api/v1';

extension _ProviderAccounts on _AiWorkbenchPageState {
  String _accountName(String id) {
    if (id == 'unassigned' || id.isEmpty) return strings.aiAccountUnassigned;
    for (final p in providers) {
      for (final a in _rows(p['accounts'])) {
        if (a['id'] == id) return "${p['name']} · ${a['name']}";
      }
    }
    final row = _rows(_history['by_account'])
        .where((r) => r['key'] == id)
        .firstOrNull;
    return row?['label'] as String? ?? id;
  }

  Future<void> _openAccount(
    _Row p, {
    _Row? account,
    bool authorize = false,
  }) async {
    final call = widget.call;
    if (call == null) return;
    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _AccountEditor(
        provider: p,
        account: account,
        authorize: authorize,
        active: () => mounted,
        save: _edit,
        call: call,
      ),
    );
    if (mounted && saved == true) {
      _updateState(() => _providerTests.remove(p['id']));
      if (authorize) _refresh();
    }
  }

  Future<void> _removeAccount(_Row p, _Row a) async {
    final removed = await showDialog<bool>(
      context: context,
      builder: (_) => AdvancedEditDialog<bool>(
        title: "${strings.aiRemove} · ${a['name']}",
        label: strings.aiRemove,
        active: () => mounted,
        variant: AckwrapButtonVariant.dangerAction,
        content: (_) => Text(strings.aiAccountRemoveHint),
        submit: () =>
            _edit({'action': 'account_delete', 'id': p['id'], 'account': a}),
      ),
    );
    if (mounted && removed == true) {
      _updateState(() => _providerTests.remove(p['id']));
    }
  }

  Future<void> _changeAccount(_Row p, _Row a, {bool prefer = false}) async {
    await _send(
      ManagementRoute.postAiWorkspace,
      body: {
        'action': prefer ? 'account_prefer' : 'account_save',
        'id': p['id'],
        'account': {...a, if (!prefer) 'enabled': a['enabled'] != true},
      },
    );
    if (mounted) _updateState(() => _providerTests.remove(p['id']));
  }

  Widget _accountSection(_Row p) {
    final accounts = _rows(p['accounts']);
    final usable = accounts.where(
      (a) => a['enabled'] == true && !_expiredAccount(a),
    );
    final active =
        usable.where((a) => a['id'] == p['preferred_account']).firstOrNull ??
        usable.firstOrNull;
    final locked = _busy || widget.call == null;
    final canAdd = !locked && accounts.length < 32;
    final id = p['id'];
    return ExpansionTile(
      key: PageStorageKey('ai-accounts-$id'),
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(bottom: 8),
      initiallyExpanded: p['requires_account'] == true && active == null,
      title: Text(
        "${strings.aiAccounts} · ${accounts.length}",
        style: Theme.of(context).textTheme.titleSmall,
      ),
      subtitle: Text(
        active != null
            ? "${strings.aiAccountSelected} · ${active['name']}"
            : p['requires_account'] == true
            ? strings.aiAccountUnavailable
            : strings.aiKeyNone,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          strings.aiAccountsHint,
          style: Theme.of(context).textTheme.bodySmall,
        ),
        for (final a in accounts) ...[
          const SizedBox(height: 8),
          _itemWithActions(
            summary: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(a['name'] as String, overflow: TextOverflow.ellipsis),
                    Text(
                      [
                        a['kind'] == 'openrouter_oauth'
                            ? strings.aiOpenRouterAuth
                            : strings.aiKey,
                        if (a['id'] == p['preferred_account'])
                          strings.aiAccountPreferred,
                        if (a['enabled'] != true) strings.aiDisabled,
                        if (_expiredAccount(a)) strings.aiAccountExpired,
                      ].join(' · '),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ],
            actions: [
              IconButton(
                key: ValueKey("ai-prefer-${a['id']}"),
                tooltip: strings.aiAccountPrefer,
                icon: Icon(
                  a['id'] == p['preferred_account']
                      ? Icons.star_rounded
                      : Icons.star_outline_rounded,
                ),
                onPressed:
                    locked ||
                        a['enabled'] != true ||
                        _expiredAccount(a) ||
                        a['id'] == p['preferred_account']
                    ? null
                    : () => _changeAccount(p, a, prefer: true),
              ),
              if (a['kind'] == 'openrouter_oauth')
                IconButton(
                  key: ValueKey("ai-reauthorize-${a['id']}"),
                  tooltip: strings.aiAuthRestart,
                  icon: const Icon(Icons.autorenew_rounded),
                  onPressed: locked
                      ? null
                      : () => _openAccount(p, account: a, authorize: true),
                ),
              IconButton(
                tooltip: strings.aiEdit,
                icon: const Icon(Icons.edit_outlined),
                onPressed: locked ? null : () => _openAccount(p, account: a),
              ),
              IconButton(
                tooltip: strings.aiRemove,
                icon: const Icon(Icons.delete_outline_rounded),
                onPressed: locked ? null : () => _removeAccount(p, a),
              ),
              Tooltip(
                message: a['enabled'] == true
                    ? strings.aiDisable
                    : strings.aiEnable,
                child: Switch(
                  key: ValueKey("ai-account-toggle-${a['id']}"),
                  value: a['enabled'] == true,
                  onChanged: locked ? null : (_) => _changeAccount(p, a),
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            AckwrapActionButton(
              key: ValueKey('ai-add-account-$id'),
              label: strings.aiAccountAdd,
              icon: Icons.add_rounded,
              onPressed: canAdd ? () => _openAccount(p) : null,
            ),
            if (_openRouter(
              p['protocol'] as String? ?? '',
              p['base_url'] as String? ?? '',
            ))
              AckwrapActionButton(
                key: ValueKey('ai-authorize-$id'),
                label: strings.aiOpenRouterAuth,
                icon: Icons.open_in_browser_rounded,
                onPressed: canAdd
                    ? () => _openAccount(p, authorize: true)
                    : null,
              ),
          ],
        ),
        if (accounts.length >= 32) Text(strings.aiAccountLimit),
      ],
    );
  }
}

class _AccountEditor extends StatefulWidget {
  const _AccountEditor({
    required this.provider,
    required this.account,
    required this.authorize,
    required this.active,
    required this.call,
    required this.save,
  });
  final _Row provider;
  final _Row? account;
  final bool authorize;
  final bool Function() active;
  final AiCall call;
  final Future<bool> Function(_Row) save;
  @override
  State<_AccountEditor> createState() => _AccountEditorState();
}

class _AccountEditorState extends State<_AccountEditor> {
  late final _name = TextEditingController(
    text: widget.account?['name'] as String?,
  );
  final _secret = TextEditingController();
  String? _flow, _url, _error;
  bool _busy = false;
  bool get _oauth => widget.account?['kind'] == 'openrouter_oauth';

  late final _call = widget.call;
  Future<_Row> _request(_Row body) async => _Row.from(
    await _call(ManagementRoute.postAiAuthorize, body: body) as Map,
  );

  Future<void> _cancel(String id) async {
    try {
      await _request({'action': 'cancel', 'flow_id': id});
    } catch (_) {
      // The service also expires abandoned challenges after ten minutes.
    }
  }

  @override
  void dispose() {
    if (_flow case final id?) unawaited(_cancel(id));
    _secret.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || !widget.active()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final name = _name.text.trim(), secret = _secret.text.trim();
      if (name.isEmpty) throw ApiException(strings.aiAccountRequired);
      if (widget.authorize) {
        if (_flow == null) {
          final reply = await _request({
            'action': 'begin',
            'provider_id': widget.provider['id'],
            'name': name,
            if (widget.account case final account?) ...{
              'account_id': account['id'],
              'revision': account['revision'],
            },
          });
          final id = reply['flow_id'] as String, url = reply['url'] as String;
          if (!mounted || !widget.active()) {
            await _cancel(id);
            return;
          }
          if (!url.startsWith('https://openrouter.ai/auth?')) {
            throw ApiException(strings.aiAuthFailed);
          }
          setState(() {
            _flow = id;
            _url = url;
          });
          return;
        }
        if (secret.isEmpty) throw ApiException(strings.aiAuthCode);
        final reply = await _request({
          'action': 'complete',
          'flow_id': _flow,
          'code': secret,
        });
        if (reply['saved'] != true) throw ApiException(strings.aiAuthFailed);
        _flow = null;
      } else {
        if (widget.account == null && secret.isEmpty) {
          throw ApiException(strings.aiAccountRequired);
        }
        await widget.save({
          'action': 'account_save',
          'id': widget.provider['id'],
          'account': {...?widget.account, 'name': name},
          if (!_oauth && secret.isNotEmpty) 'api_key': secret,
        });
      }
      if (mounted && widget.active()) Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      if (e is ApiException && e.code == 'AI_AUTH_EXPIRED') _restart();
      _error = e is ApiException && e.code == 'AI_DUPLICATE'
          ? strings.aiAccountDuplicate
          : _accountError(e) ?? advancedToolError(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _restart() {
    if (_flow case final id?) unawaited(_cancel(id));
    setState(() {
      _flow = null;
      _url = null;
      _error = null;
      _secret.clear();
    });
  }

  @override
  Widget build(BuildContext context) => PopScope<bool>(
    canPop: !_busy,
    child: AckwrapDialog(
      size: AckwrapDialogSize.medium,
      title: Text(
        widget.authorize
            ? strings.aiOpenRouterAuth
            : widget.account == null
            ? strings.aiAccountAdd
            : strings.aiEdit,
      ),
      closable: !_busy,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          Text(widget.provider['name'] as String),
          if (_error case final message?)
            AckwrapNotice(message: message, isError: true),
          advancedTextField(
            strings.aiAccountName,
            _name,
            key: const ValueKey('ai-account-name'),
            enabled: !_busy && _flow == null && !(widget.authorize && _oauth),
          ),
          if (widget.authorize) ...[
            Text(strings.aiAuthHint),
            if (_oauth) Text(strings.aiReauthorizeHint),
            if (_url case final url?) ...[
              SelectableText(url, style: Theme.of(context).textTheme.bodySmall),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  AckwrapActionButton(
                    label: strings.aiAuthCopy,
                    icon: Icons.copy_rounded,
                    onPressed: _busy
                        ? null
                        : () async {
                            try {
                              await Clipboard.setData(ClipboardData(text: url));
                              if (context.mounted) {
                                AckwrapToastHost.show(
                                  context,
                                  strings.aiAuthCopied,
                                );
                              }
                            } catch (_) {
                              if (mounted) {
                                setState(
                                  () => _error = strings.aiAuthCopyFailed,
                                );
                              }
                            }
                          },
                  ),
                  AckwrapActionButton(
                    label: strings.aiAuthRestart,
                    onPressed: _busy ? null : _restart,
                  ),
                ],
              ),
              advancedTextField(
                strings.aiAuthCode,
                _secret,
                secret: true,
                enabled: !_busy,
                key: const ValueKey('ai-auth-code'),
              ),
            ],
          ] else if (!_oauth)
            advancedTextField(
              strings.aiKey,
              _secret,
              key: const ValueKey('ai-account-secret'),
              hint: widget.account != null ? strings.aiKeyKeep : null,
              secret: true,
              enabled: !_busy,
            ),
        ],
      ),
      actions: [
        AckwrapActionButton(
          label: strings.cancel,
          onPressed: _busy ? null : () => Navigator.pop(context),
        ),
        AckwrapActionButton(
          variant: AckwrapButtonVariant.primary,
          label: _busy
              ? strings.working
              : widget.authorize && _flow == null
              ? strings.aiAuthBegin
              : strings.aiSave,
          onPressed: _busy ? null : _submit,
        ),
      ],
    ),
  );
}
