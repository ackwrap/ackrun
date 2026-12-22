part of 'ai_workbench_page.dart';

String? _accountError(Object error) => switch (error) {
  ApiException(code: 'AI_MIXED_REQUIRED') => strings.aiExitMixedRequired,
  ApiException(code: 'AI_ACCOUNT_UNAVAILABLE') => strings.aiAccountUnavailable,
  ApiException(code: 'AI_ACCOUNT_CHANGED') => strings.aiAccountChanged,
  ApiException(code: 'AI_ACCOUNT_LIMIT') => strings.aiAccountLimit,
  ApiException(code: 'AI_AUTH_FAILED') => strings.aiAuthFailed,
  ApiException(code: 'AI_AUTH_EXPIRED') => strings.aiAuthExpired,
  ApiException(code: 'AI_NEW_KEY') => strings.aiAccountEndpoint,
  ApiException(:final code) => _networkError(code),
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

String _accountKindLabel(String? kind) => switch (kind) {
  'openrouter_oauth' => strings.aiOpenRouterAuth,
  'bearer_oauth' => strings.aiAccountKindBearer,
  'aws_sigv4' => strings.aiAccountKindAwsSigV4,
  'gcp_service_account' => strings.aiAccountKindGcpSa,
  'cli_codex' => strings.aiAccountKindCliCodex,
  'cli_claude' => strings.aiAccountKindCliClaude,
  'cli_gemini' => strings.aiAccountKindCliGemini,
  'cli_copilot' => strings.aiAccountKindCliCopilot,
  _ => strings.aiKey,
};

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
    final saved = await _showAiDialog<bool>(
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

  Future<void> _openSubscriptionImport() async {
    final call = widget.call;
    if (call == null) return;
    await _showAiDialog<void>(
      context: context,
      builder: (_) => _SubscriptionPoolDialog(
        scan: () => scanLocalSubscriptions(
          homeDirectoryOverride: _integrator.resolveHomeDirectory(),
        ),
        importSubscriptions: (items) async {
          for (final sub in items) {
            final targetUrl = sub.suggestedBaseUrl.replaceFirst(
              RegExp(r'/+$'),
              '',
            );
            var existing = providers
                .where(
                  (p) =>
                      p['protocol'] == sub.suggestedProtocol &&
                      (p['base_url'] as String? ?? '').replaceFirst(
                            RegExp(r'/+$'),
                            '',
                          ) ==
                          targetUrl,
                )
                .firstOrNull;
            if (existing == null) {
              var provName = sub.suggestedProviderName;
              var seq = 2;
              while (providers.any(
                (p) =>
                    (p['name'] as String? ?? '').toLowerCase() ==
                    provName.toLowerCase(),
              )) {
                provName = '${sub.suggestedProviderName} $seq';
                seq++;
              }
              final created = await _edit({
                'action': 'provider',
                'provider': {
                  'name': provName,
                  'protocol': sub.suggestedProtocol,
                  'base_url': sub.suggestedBaseUrl,
                  'enabled': true,
                  'models': sub.suggestedModels,
                },
              });
              if (!created) return false;
              existing = providers
                  .where(
                    (p) =>
                        (p['name'] as String? ?? '').toLowerCase() ==
                        provName.toLowerCase(),
                  )
                  .firstOrNull;
            }
            if (existing == null) return false;
            final existingAccounts = _rows(existing['accounts']);
            var acctName = sub.accountName;
            var n = 2;
            while (existingAccounts.any(
              (a) =>
                  (a['name'] as String? ?? '').toLowerCase() ==
                  acctName.toLowerCase(),
            )) {
              acctName = '${sub.accountName} $n';
              n++;
            }
            final saved = await _edit({
              'action': 'account_save',
              'id': existing['id'],
              'account': {
                'name': acctName,
                'kind': sub.kind,
                'enabled': true,
                if (sub.expiresAt > 0) 'expires_at': sub.expiresAt,
              },
              'api_key': sub.secretPayload,
            });
            if (!saved) return false;
          }
          if (mounted) {
            AckwrapToastHost.show(context, strings.aiSubImported);
          }
          return true;
        },
      ),
    );
  }

  Future<void> _removeAccount(_Row p, _Row a) async {
    final removed = await _showAiDialog<bool>(
      context: context,
      builder: (_) => AdvancedEditDialog<bool>(
        actionSize: AckwrapButtonSize.field,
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
                        _accountKindLabel(a['kind'] as String?),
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
                child: _aiSwitch(
                  context,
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
            _aiAction(
              key: ValueKey('ai-add-account-$id'),
              label: strings.aiAccountAdd,
              icon: Icons.add_rounded,
              onPressed: canAdd ? () => _openAccount(p) : null,
            ),
            if (_openRouter(
              p['protocol'] as String? ?? '',
              p['base_url'] as String? ?? '',
            ))
              _aiAction(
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
  late String _kind = (widget.account?['kind'] as String? ?? 'api_key').trim();
  final _secret = TextEditingController();
  final _awsAccessKey = TextEditingController();
  final _awsSecretKey = TextEditingController();
  final _awsSessionToken = TextEditingController();
  final _awsRegion = TextEditingController();
  String? _flow, _url, _error;
  bool _busy = false;
  bool get _oauth => widget.account?['kind'] == 'openrouter_oauth';

  static const _manualKinds = [
    'api_key',
    'bearer_oauth',
    'aws_sigv4',
    'gcp_service_account',
  ];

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
    _awsAccessKey.dispose();
    _awsSecretKey.dispose();
    _awsSessionToken.dispose();
    _awsRegion.dispose();
    _name.dispose();
    super.dispose();
  }

  String _encodedSecret() {
    if (_kind == 'aws_sigv4') {
      final ak = _awsAccessKey.text.trim();
      final sk = _awsSecretKey.text.trim();
      final st = _awsSessionToken.text.trim();
      final rg = _awsRegion.text.trim();
      if (ak.isEmpty && sk.isEmpty && st.isEmpty && rg.isEmpty) return '';
      if (ak.isEmpty || sk.isEmpty) {
        throw ApiException(strings.aiAccountRequired);
      }
      return jsonEncode({
        'access_key_id': ak,
        'secret_access_key': sk,
        if (st.isNotEmpty) 'session_token': st,
        if (rg.isNotEmpty) 'region': rg,
      });
    }
    return _secret.text.trim();
  }

  Future<void> _submit() async {
    if (_busy || !widget.active()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final name = _name.text.trim();
      if (name.isEmpty) throw ApiException(strings.aiAccountRequired);
      if (widget.authorize) {
        final secret = _secret.text.trim();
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
        final secret = _oauth ? '' : _encodedSecret();
        if (widget.account == null && secret.isEmpty) {
          throw ApiException(strings.aiAccountRequired);
        }
        await widget.save({
          'action': 'account_save',
          'id': widget.provider['id'],
          'account': {...?widget.account, 'name': name, 'kind': _kind},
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
                  _aiAction(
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
                  _aiAction(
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
          ] else if (!_oauth) ...[
            if (widget.account == null) ...[
              Text(
                strings.aiAccountKind,
                style: Theme.of(context).textTheme.bodySmall,
              ),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final k in _manualKinds)
                    AckwrapChoice(
                      key: ValueKey('ai-account-kind-$k'),
                      label: _accountKindLabel(k),
                      selected: _kind == k,
                      onPressed: () {
                        if (!_busy) setState(() => _kind = k);
                      },
                    ),
                ],
              ),
            ] else
              Text(
                '${strings.aiAccountKind}: ${_accountKindLabel(_kind)}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            if (_kind == 'aws_sigv4') ...[
              advancedTextField(
                strings.aiAwsAccessKey,
                _awsAccessKey,
                key: const ValueKey('ai-aws-access-key'),
                hint: widget.account != null ? strings.aiKeyKeep : null,
                enabled: !_busy,
              ),
              advancedTextField(
                strings.aiAwsSecretKey,
                _awsSecretKey,
                key: const ValueKey('ai-aws-secret-key'),
                hint: widget.account != null ? strings.aiKeyKeep : null,
                secret: true,
                enabled: !_busy,
              ),
              AckwrapFormColumns(
                columns: 2,
                children: [
                  advancedTextField(
                    strings.aiAwsRegion,
                    _awsRegion,
                    key: const ValueKey('ai-aws-region'),
                    hint: 'us-east-1',
                    enabled: !_busy,
                  ),
                  advancedTextField(
                    strings.aiAwsSessionToken,
                    _awsSessionToken,
                    secret: true,
                    enabled: !_busy,
                  ),
                ],
              ),
            ] else if (_kind == 'gcp_service_account')
              advancedTextField(
                strings.aiGcpServiceAccountJson,
                _secret,
                key: const ValueKey('ai-gcp-sa-json'),
                hint: widget.account != null ? strings.aiKeyKeep : '{ ... }',
                lines: 4,
                enabled: !_busy,
              )
            else
              advancedTextField(
                _kind == 'bearer_oauth'
                    ? strings.aiAccountKindBearer
                    : strings.aiKey,
                _secret,
                key: const ValueKey('ai-account-secret'),
                hint: widget.account != null ? strings.aiKeyKeep : null,
                secret: true,
                enabled: !_busy,
              ),
          ],
        ],
      ),
      actions: [
        _aiAction(
          label: strings.cancel,
          onPressed: _busy ? null : () => Navigator.pop(context),
        ),
        _aiAction(
          key: const ValueKey('ai-account-save-submit'),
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

class _SubscriptionPoolDialog extends StatefulWidget {
  const _SubscriptionPoolDialog({
    required this.scan,
    required this.importSubscriptions,
  });

  final List<AiDiscoveredSubscription> Function() scan;
  final Future<bool> Function(List<AiDiscoveredSubscription> items)
  importSubscriptions;

  @override
  State<_SubscriptionPoolDialog> createState() =>
      _SubscriptionPoolDialogState();
}

class _SubscriptionPoolDialogState extends State<_SubscriptionPoolDialog> {
  List<AiDiscoveredSubscription>? _found;
  final Set<String> _selected = {};
  bool _busy = false;
  String? _error;

  void _scan() {
    setState(() {
      _error = null;
      final items = widget.scan();
      _found = items;
      _selected
        ..clear()
        ..addAll(items.map((e) => e.sourceId));
    });
  }

  Future<void> _import() async {
    final found = _found;
    if (found == null || _selected.isEmpty) return;
    final chosen = [
      for (final item in found)
        if (_selected.contains(item.sourceId)) item,
    ];
    if (chosen.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final ok = await widget.importSubscriptions(chosen);
      if (ok && mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) setState(() => _error = advancedToolError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final items = _found;
    return AlertDialog(
      title: Text(strings.aiSubImport),
      content: SizedBox(
        width: 540,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 10,
            children: [
              Text(
                strings.aiSubImportHint,
                style: Theme.of(context).textTheme.bodySmall,
              ),
              if (_error != null)
                AckwrapNotice(message: _error!, isError: true),
              Align(
                alignment: Alignment.centerLeft,
                child: _aiAction(
                  key: const ValueKey('ai-sub-scan-btn'),
                  label: strings.aiSubScan,
                  icon: Icons.manage_search_rounded,
                  onPressed: _busy ? null : _scan,
                ),
              ),
              if (items != null) ...[
                const Divider(height: 1),
                if (items.isEmpty)
                  Text(strings.aiSubNoneFound)
                else
                  for (final item in items)
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        border: Border.all(color: t.line),
                        borderRadius: BorderRadius.circular(t.radiusSmall),
                      ),
                      child: CheckboxListTile(
                        key: ValueKey('ai-sub-item-${item.sourceId}'),
                        contentPadding: EdgeInsets.zero,
                        value: _selected.contains(item.sourceId),
                        onChanged: _busy
                            ? null
                            : (v) => setState(() {
                                if (v == true) {
                                  _selected.add(item.sourceId);
                                } else {
                                  _selected.remove(item.sourceId);
                                }
                              }),
                        title: Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              item.displayName,
                              style: Theme.of(context).textTheme.titleSmall,
                            ),
                            _tag(context, _accountKindLabel(item.kind)),
                          ],
                        ),
                        subtitle: Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            '${item.accountHint}  ·  ${item.suggestedProviderName}',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ),
                      ),
                    ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: Text(strings.aiClose),
        ),
        if (items != null && _selected.isNotEmpty)
          FilledButton(
            key: const ValueKey('ai-sub-apply-btn'),
            onPressed: _busy ? null : _import,
            child: Text('${strings.aiSubApply} (${_selected.length})'),
          ),
      ],
    );
  }
}
