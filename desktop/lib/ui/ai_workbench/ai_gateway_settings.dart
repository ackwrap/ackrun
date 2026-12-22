part of 'ai_workbench_page.dart';

extension _GatewaySettingsPage on _AiWorkbenchPageState {
  List<_Row> get _gatewayKeys => _rows(workspaceSettings['gateway_keys']);

  List<Widget> _gatewaySettingsPage() {
    final t = AckwrapTokens.of(context);
    return [
      AdvancedToolSection(
        title: strings.aiGatewaySettings,
        description: running
            ? '${strings.aiRunning}  ·  $endpoint'
            : strings.aiStopped,
        actions: [if (running) _stopButton()],
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 10,
          children: [
            Wrap(
              spacing: 10,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _tag(
                  context,
                  running ? strings.aiRunning : strings.aiStopped,
                  active: running,
                ),
                if (running) _tag(context, endpoint),
                if (running && _key != null)
                  AckwrapActionButton(
                    label: strings.aiAccess,
                    icon: Icons.key_rounded,
                    variant: AckwrapButtonVariant.primary,
                    onPressed: () => _copy(_key!, strings.aiCopied),
                  ),
              ],
            ),
            Text(
              running
                  ? (_key == null ? strings.aiLost : strings.aiOneTime)
                  : strings.aiStartHint,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
      AdvancedToolSection(
        title: strings.aiKeysTitle,
        description: strings.aiKeysHint,
        actions: [
          AckwrapActionButton(
            key: const ValueKey('ai-gateway-key-create'),
            label: strings.aiKeyCreate,
            icon: Icons.add,
            variant: AckwrapButtonVariant.primary,
            onPressed: _busy ? null : _openCreateGatewayKey,
          ),
        ],
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 10,
          children: [
            if (_gatewayKeys.isEmpty) Text(strings.aiKeysEmpty),
            for (final k in _gatewayKeys) _gatewayKeyRow(k, t),
          ],
        ),
      ),
      _networkSettings(),
      _reminderSettings(),
      _backupSettings(),
      _AiPrivacyProtectionCard(
        privacy: workspaceSettings['privacy'] is Map
            ? _Row.from(workspaceSettings['privacy'] as Map)
            : const {},
        stats: _telemetry?['privacy'] is Map
            ? _Row.from(_telemetry!['privacy'] as Map)
            : null,
        busy: _busy,
        preview: (cfg, sample) async {
          final call = widget.call;
          if (call == null) throw ApiException(strings.aiUnavailable);
          return _Row.from(
            await call(
              ManagementRoute.postAiPreview,
              body: {
                'action': 'privacy_preview',
                'privacy': cfg,
                'sample': sample,
              },
            ) as Map,
          );
        },
        save: (cfg) async {
          final toast = strings.aiSettingsSaved;
          await _edit({'action': 'privacy_settings', 'privacy': cfg});
          if (!mounted) return;
          AckwrapToastHost.show(context, toast);
        },
      ),
      _AiBudgetSettingsCard(
        settings: workspaceSettings,
        busy: _busy,
        save: (cfg) async {
          final toast = strings.aiSettingsSaved;
          await _edit({'action': 'settings', 'settings': cfg});
          if (!mounted) return;
          AckwrapToastHost.show(context, toast);
        },
      ),
    ];
  }

  Widget _gatewayKeyRow(_Row k, AckwrapTokens t) {
    final id = k['id'] as String? ?? '';
    final enabled = k['enabled'] == true;
    final clients = List<String>.from(k['allowed_clients'] ?? []);
    final models = List<String>.from(k['allowed_models'] ?? []);
    final reqLimit = (k['daily_req_limit'] as num? ?? 0).toInt();
    final usdLimit = (k['daily_limit_usd'] as num? ?? 0).toDouble();
    final lastUsed = (k['last_used_at'] as num? ?? 0).toInt();
    return Container(
      key: ValueKey('ai-gateway-key-$id'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        border: Border.all(
          color: enabled ? t.line : t.line.withValues(alpha: .5),
        ),
        borderRadius: BorderRadius.circular(t.radiusSmall),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          _itemWithActions(
            summary: [
              Icon(
                Icons.vpn_key_outlined,
                size: 18,
                color: enabled ? t.accent : t.secondary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  k['name'] as String? ?? '',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
            ],
            actions: [
              _tag(context, k['prefix'] as String? ?? '—'),
              const SizedBox(width: 8),
              Switch(
                key: ValueKey('ai-gateway-key-toggle-$id'),
                value: enabled,
                onChanged: _busy
                    ? null
                    : (v) => _send(
                        ManagementRoute.postAiWorkspace,
                        body: {
                          'action': 'gateway_key_update',
                          'gateway_key': {...k, 'enabled': v},
                        },
                      ),
              ),
              IconButton(
                key: ValueKey('ai-gateway-key-edit-$id'),
                tooltip: strings.aiEdit,
                icon: const Icon(Icons.edit_outlined, size: 18),
                onPressed: _busy ? null : () => _openCreateGatewayKey(k),
              ),
              IconButton(
                key: ValueKey('ai-gateway-key-rotate-$id'),
                tooltip: strings.aiKeyRotate,
                icon: const Icon(Icons.autorenew, size: 18),
                onPressed: _busy
                    ? null
                    : () => _confirmKeyAction(k, rotate: true),
              ),
              IconButton(
                key: ValueKey('ai-gateway-key-delete-$id'),
                tooltip: strings.aiRemove,
                icon: Icon(
                  Icons.delete_outline_rounded,
                  size: 18,
                  color: t.error,
                ),
                onPressed: _busy
                    ? null
                    : () => _confirmKeyAction(k, rotate: false),
              ),
            ],
          ),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              ActionChip(
                label: Text(
                  '${strings.aiToday} · ${k['today_requests'] ?? 0} ${strings.aiRequests} · ${_cost(k['today_cost'] as num? ?? 0)}',
                ),
                onPressed: () {
                  if (_period != 1) {
                    _period = 1;
                    _history = {};
                  }
                  _openHistoryFiltered('key', id);
                },
              ),
              if (clients.isNotEmpty)
                _tag(context, '${strings.aiClients}: ${clients.join(", ")}'),
              if (models.isNotEmpty)
                _tag(context, '${strings.aiModels}: ${models.join(", ")}'),
              if (reqLimit > 0)
                _tag(context, '${strings.aiKeyDailyReq}: $reqLimit'),
              if (usdLimit > 0)
                _tag(
                  context,
                  '${strings.aiKeyDailyUsd}: \$${usdLimit.toStringAsFixed(2)}',
                ),
              if (lastUsed > 0)
                _tag(
                  context,
                  DateTime.fromMillisecondsSinceEpoch(lastUsed)
                      .toIso8601String()
                      .substring(5, 16)
                      .replaceAll('T', ' '),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _confirmKeyAction(_Row k, {required bool rotate}) async {
    final title = rotate ? strings.aiKeyRotate : strings.aiRemove;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('$title · ${k['name']}'),
        content: Text(
          rotate ? strings.aiKeyRotateHint : strings.aiKeyDeleteHint,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d),
            child: Text(strings.aiCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(d, true),
            child: Text(title),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    final res = await _sendAndReturn(
      ManagementRoute.postAiWorkspace,
      body: {
        'action': rotate ? 'gateway_key_rotate' : 'gateway_key_delete',
        'id': k['id'],
      },
    );
    if (rotate) await _showCreatedKey(res);
  }

  Future<void> _openCreateGatewayKey([_Row? existing]) async {
    final payload = await showDialog<Map<String, Object?>>(
      context: context,
      builder: (_) => _CreateGatewayKeyDialog(existing),
    );
    if (!mounted || payload == null) return;
    final res = await _sendAndReturn(
      ManagementRoute.postAiWorkspace,
      body: {
        'action': existing == null
            ? 'gateway_key_create'
            : 'gateway_key_update',
        'gateway_key': payload,
      },
    );
    await _showCreatedKey(res);
  }

  Future<void> _showCreatedKey(_Row? res) async {
    final created = res?['created_key'] as String?;
    if (mounted && created != null && created.isNotEmpty) {
      await showDialog<void>(
        context: context,
        builder: (d) => AlertDialog(
          title: Text(strings.aiKeyCreatedTitle),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 10,
            children: [
              Text(strings.aiKeyCreatedHint),
              SelectableText(
                created,
                style: Theme.of(context).textTheme.bodyMedium
                    ?.copyWith(fontFamily: 'monospace'),
              ),
            ],
          ),
          actions: [
            FilledButton(
              onPressed: () async {
                await _copy(created, strings.aiCopied);
                if (d.mounted) Navigator.pop(d);
              },
              child: Text(strings.aiAccess),
            ),
            TextButton(
              onPressed: () => Navigator.pop(d),
              child: Text(strings.aiClose),
            ),
          ],
        ),
      );
    }
  }
}

class _AiPrivacyProtectionCard extends StatefulWidget {
  const _AiPrivacyProtectionCard({
    required this.privacy,
    required this.preview,
    required this.stats,
    required this.busy,
    required this.save,
  });

  final _Row privacy;
  final Future<_Row> Function(_Row, String) preview;
  final _Row? stats;
  final bool busy;
  final Future<void> Function(_Row) save;

  @override
  State<_AiPrivacyProtectionCard> createState() =>
      _AiPrivacyProtectionCardState();
}

class _AiPrivacyProtectionCardState extends State<_AiPrivacyProtectionCard> {
  late bool _enabled = widget.privacy['enabled'] == true;
  late String _action = (widget.privacy['action'] as String?) == 'block'
      ? 'block'
      : 'redact';
  late bool _apiKeys = widget.privacy['builtin_api_keys'] == true;
  late bool _privateKeys = widget.privacy['builtin_private_keys'] == true;
  late bool _emailPhone = widget.privacy['builtin_email_phone'] == true;
  final _previewInput = TextEditingController();
  late final _custom = _rows(widget.privacy['custom_rules']);
  _Row? _result;
  String? _error;
  bool _previewing = false;
  int _revision = 0;

  _Row get _config => {
    'enabled': _enabled,
    'action': _action,
    'builtin_api_keys': _apiKeys,
    'builtin_private_keys': _privateKeys,
    'builtin_email_phone': _emailPhone,
    'custom_rules': _custom.map(_Row.of).toList(),
  };

  void _change(VoidCallback change) {
    setState(() {
      _revision++;
      _result = null;
      _error = null;
      change();
    });
  }

  Future<void> _run({required bool save}) async {
    final stamp = _revision;
    setState(() {
      _error = null;
      _previewing = true;
      _result = null;
    });
    try {
      if (save) {
        await widget.save(_config);
      } else {
        final res = await widget.preview(_config, _previewInput.text);
        if (mounted && stamp == _revision) setState(() => _result = res);
      }
    } catch (e) {
      if (mounted && stamp == _revision) {
        setState(
          () =>
              _error = '${advancedToolError(e)} · ${strings.aiPrivacyInvalid}',
        );
      }
    } finally {
      if (mounted) setState(() => _previewing = false);
    }
  }

  Future<void> _editRule([int? index]) async {
    final current = index == null ? null : _custom[index];
    final rule = await showDialog<_Row>(
      context: context,
      builder: (_) => _PrivacyRuleDialog(current),
    );
    if (!mounted || rule == null) return;
    _change(() {
      if (index == null) {
        _custom.add(rule);
      } else {
        _custom[index] = rule;
      }
    });
  }

  @override
  void dispose() {
    _previewInput.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final stats = widget.stats;
    final hits = List<String>.from(_result?['hits'] ?? []);
    final previewOut = _result?['blocked'] == true
        ? strings.aiPrivacyBlocked
        : _result?['value'] as String? ?? '';
    final disabled = widget.busy || _previewing;
    return AdvancedToolSection(
      key: const ValueKey('ai-privacy-card'),
      title: strings.aiPrivacyTitle,
      description: strings.aiPrivacyHint,
      actions: [
        AckwrapActionButton(
          key: const ValueKey('ai-privacy-save'),
          label: strings.aiSaveSettings,
          icon: Icons.shield_outlined,
          variant: AckwrapButtonVariant.primary,
          onPressed: disabled ? null : () => _run(save: true),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          SwitchListTile(
            key: const ValueKey('ai-privacy-enable'),
            contentPadding: EdgeInsets.zero,
            value: _enabled,
            onChanged: disabled ? null : (v) => _change(() => _enabled = v),
            title: Text(strings.aiPrivacyEnable),
          ),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              AckwrapChoice(
                key: const ValueKey('ai-privacy-mode-redact'),
                label: strings.aiPrivacyRedact,
                selected: _action == 'redact',
                onPressed: () => _change(() => _action = 'redact'),
              ),
              AckwrapChoice(
                key: const ValueKey('ai-privacy-mode-block'),
                label: strings.aiPrivacyBlock,
                selected: _action == 'block',
                onPressed: () => _change(() => _action = 'block'),
              ),
            ],
          ),
          CheckboxListTile(
            key: const ValueKey('ai-privacy-api-keys'),
            contentPadding: EdgeInsets.zero,
            value: _apiKeys,
            onChanged: disabled
                ? null
                : (v) => _change(() => _apiKeys = v == true),
            title: Text(strings.aiPrivacyRuleApiKeys),
          ),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value: _privateKeys,
            onChanged: disabled
                ? null
                : (v) => _change(() => _privateKeys = v == true),
            title: Text(strings.aiPrivacyRulePrivateKeys),
          ),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value: _emailPhone,
            onChanged: disabled
                ? null
                : (v) => _change(() => _emailPhone = v == true),
            title: Text(strings.aiPrivacyRuleEmailPhone),
          ),
          for (final (i, rule) in _custom.indexed)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(rule['name'] ?? ''),
              subtitle: Text(
                rule['pattern'] ?? '',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              leading: Switch(
                value: rule['enabled'] == true,
                onChanged: disabled
                    ? null
                    : (v) => _change(() => rule['enabled'] = v),
              ),
              trailing: Wrap(
                children: [
                  IconButton(
                    tooltip: strings.aiEdit,
                    icon: const Icon(Icons.edit_outlined),
                    onPressed: disabled ? null : () => _editRule(i),
                  ),
                  IconButton(
                    tooltip: strings.aiRemove,
                    icon: const Icon(Icons.delete_outline),
                    onPressed: disabled
                        ? null
                        : () => _change(() => _custom.removeAt(i)),
                  ),
                ],
              ),
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: AckwrapActionButton(
              key: const ValueKey('ai-privacy-custom-add'),
              label: strings.aiPrivacyAdd,
              icon: Icons.add,
              onPressed: disabled || _custom.length >= 32 ? null : _editRule,
            ),
          ),
          if (stats != null)
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                _tag(
                  context,
                  '${strings.aiPrivacyScanned}: ${stats['scanned'] ?? 0}',
                ),
                _tag(
                  context,
                  '${strings.aiPrivacyRedacted}: ${stats['redacted'] ?? 0}',
                  active: (stats['redacted'] as num? ?? 0) > 0,
                ),
                _tag(
                  context,
                  '${strings.aiPrivacyBlocked}: ${stats['blocked'] ?? 0}',
                ),
              ],
            ),
          TextField(
            key: const ValueKey('ai-privacy-test-input'),
            controller: _previewInput,
            onChanged: (_) => _change(() {}),
            minLines: 1,
            maxLines: 4,
            decoration: InputDecoration(
              labelText: strings.aiPrivacyTestLabel,
              hintText: 'user@example.com',
            ),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: AckwrapActionButton(
              key: const ValueKey('ai-privacy-preview'),
              label: strings.aiPrivacyPreview,
              icon: Icons.visibility_outlined,
              onPressed: disabled || _previewInput.text.isEmpty
                  ? null
                  : () => _run(save: false),
            ),
          ),
          if (_error != null) AckwrapNotice(message: _error!, isError: true),
          if (_result != null)
            Text(
              hits.isEmpty
                  ? strings.aiPrivacyNoHits
                  : '${strings.aiPrivacyHits} · ${hits.join(', ')}',
            ),
          if (previewOut.isNotEmpty)
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: t.panelInset(context),
                border: Border.all(color: t.line),
                borderRadius: BorderRadius.circular(t.radiusSmall),
              ),
              child: Text(
                previewOut,
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(fontFamily: 'monospace'),
              ),
            ),
        ],
      ),
    );
  }
}

class _PrivacyRuleDialog extends StatefulWidget {
  const _PrivacyRuleDialog(this.current);
  final _Row? current;
  @override
  State<_PrivacyRuleDialog> createState() => _PrivacyRuleDialogState();
}

class _PrivacyRuleDialogState extends State<_PrivacyRuleDialog> {
  late final _name = TextEditingController(text: widget.current?['name']);
  late final _pattern = TextEditingController(text: widget.current?['pattern']);
  bool _invalid = false;

  @override
  void dispose() {
    _name.dispose();
    _pattern.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.current == null ? strings.aiPrivacyAdd : strings.aiEdit),
    content: SizedBox(
      width: 440,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: 12,
        children: [
          advancedTextField(strings.aiName, _name, enabled: true),
          advancedTextField(strings.aiPrivacyPattern, _pattern, enabled: true),
          if (_invalid)
            AckwrapNotice(message: strings.aiPrivacyInvalid, isError: true),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(strings.aiCancel),
      ),
      FilledButton(
        onPressed: () {
          if (_name.text.trim().isEmpty || _pattern.text.trim().isEmpty) {
            setState(() => _invalid = true);
            return;
          }
          Navigator.pop(context, <String, dynamic>{
            'enabled': true,
            ...?widget.current,
            'name': _name.text.trim(),
            'pattern': _pattern.text.trim(),
          });
        },
        child: Text(strings.aiSave),
      ),
    ],
  );
}

class _CreateGatewayKeyDialog extends StatefulWidget {
  const _CreateGatewayKeyDialog(this.existing);
  final _Row? existing;

  @override
  State<_CreateGatewayKeyDialog> createState() =>
      _CreateGatewayKeyDialogState();
}

class _CreateGatewayKeyDialogState extends State<_CreateGatewayKeyDialog> {
  final _name = TextEditingController();
  final _models = TextEditingController();
  final _reqLimit = TextEditingController();
  final _usdLimit = TextEditingController();
  final _selectedClients = <String>{};
  bool _invalid = false;

  @override
  void initState() {
    super.initState();
    final k = widget.existing;
    if (k == null) return;
    _name.text = k['name'] ?? '';
    _models.text = List<String>.from(k['allowed_models'] ?? []).join(', ');
    _selectedClients.addAll(List<String>.from(k['allowed_clients'] ?? []));
    _reqLimit.text = '${k['daily_req_limit'] ?? 0}';
    _usdLimit.text = '${k['daily_limit_usd'] ?? 0}';
  }

  @override
  void dispose() {
    _name.dispose();
    _models.dispose();
    _reqLimit.dispose();
    _usdLimit.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.existing == null ? strings.aiKeyCreate : strings.aiEdit),
    content: SizedBox(
      width: 480,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            if (_invalid)
              AckwrapNotice(message: strings.aiKeyInvalid, isError: true),
            advancedTextField(
              strings.aiName,
              _name,
              key: const ValueKey('ai-key-name-input'),
              enabled: true,
            ),
            Text(
              strings.aiKeyAllowedClients,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final c in AiCliClient.values)
                  AckwrapChoice(
                    label: c.displayName,
                    selected: _selectedClients.contains(c.id),
                    onPressed: () => setState(() {
                      if (!_selectedClients.add(c.id)) {
                        _selectedClients.remove(c.id);
                      }
                    }),
                  ),
              ],
            ),
            advancedTextField(
              strings.aiKeyAllowedModels,
              _models,
              hint: 'gpt-5, claude-sonnet-4-5',
              enabled: true,
            ),
            AckwrapFormColumns(
              columns: 2,
              children: [
                advancedTextField(
                  strings.aiKeyDailyReq,
                  _reqLimit,
                  enabled: true,
                  keyboardType: TextInputType.number,
                ),
                advancedTextField(
                  strings.aiKeyDailyUsd,
                  _usdLimit,
                  enabled: true,
                  keyboardType: TextInputType.number,
                ),
              ],
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(strings.aiCancel),
      ),
      FilledButton(
        key: const ValueKey('ai-key-create-submit'),
        onPressed: () {
          final name = _name.text.trim();
          final reqLim = _reqLimit.text.trim().isEmpty
              ? 0
              : int.tryParse(_reqLimit.text.trim());
          final usdLim = _usdLimit.text.trim().isEmpty
              ? 0.0
              : double.tryParse(_usdLimit.text.trim());
          if (name.isEmpty ||
              reqLim == null ||
              reqLim < 0 ||
              reqLim > 1000000 ||
              usdLim == null ||
              !usdLim.isFinite ||
              usdLim < 0 ||
              usdLim > 1000000) {
            setState(() => _invalid = true);
            return;
          }
          final models = _models.text
              .split(',')
              .map((e) => e.trim())
              .where((e) => e.isNotEmpty)
              .toList();
          Navigator.pop(context, <String, Object?>{
            if (widget.existing != null) ...{
              'id': widget.existing!['id'],
              'enabled': widget.existing!['enabled'],
            },
            'name': name,
            'allowed_clients': _selectedClients.toList(),
            'allowed_models': models,
            'daily_req_limit': reqLim,
            'daily_limit_usd': usdLim,
          });
        },
        child: Text(strings.aiSave),
      ),
    ],
  );
}
