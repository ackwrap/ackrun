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
        actions: [
          if (running) _stopButton(),
        ],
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
      _AiPrivacyProtectionCard(
        privacy: workspaceSettings['privacy'] is Map
            ? _Row.from(workspaceSettings['privacy'] as Map)
            : const {},
        stats: _telemetry?['privacy'] is Map
            ? _Row.from(_telemetry!['privacy'] as Map)
            : null,
        busy: _busy,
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
        border: Border.all(color: enabled ? t.line : t.line.withValues(alpha: .5)),
        borderRadius: BorderRadius.circular(t.radiusSmall),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          Row(
            children: [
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
                key: ValueKey('ai-gateway-key-delete-$id'),
                tooltip: strings.aiRemove,
                onPressed: _busy
                    ? null
                    : () => _send(
                        ManagementRoute.postAiWorkspace,
                        body: {'action': 'gateway_key_delete', 'id': id},
                      ),
                icon: Icon(Icons.delete_outline_rounded, size: 18, color: t.error),
              ),
            ],
          ),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              if (clients.isNotEmpty)
                _tag(context, '${strings.aiClients}: ${clients.join(", ")}'),
              if (models.isNotEmpty)
                _tag(context, '${strings.aiModels}: ${models.join(", ")}'),
              if (reqLimit > 0)
                _tag(context, '${strings.aiKeyDailyReq}: $reqLimit'),
              if (usdLimit > 0)
                _tag(context, '${strings.aiKeyDailyUsd}: \$${usdLimit.toStringAsFixed(2)}'),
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

  Future<void> _openCreateGatewayKey() async {
    final payload = await showDialog<Map<String, Object?>>(
      context: context,
      builder: (_) => const _CreateGatewayKeyDialog(),
    );
    if (!mounted || payload == null) return;
    final res = await _sendAndReturn(
      ManagementRoute.postAiWorkspace,
      body: {'action': 'gateway_key_create', 'gateway_key': payload},
    );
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
                style: Theme.of(
                  context,
                ).textTheme.bodyMedium?.copyWith(fontFamily: 'monospace'),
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
    required this.stats,
    required this.busy,
    required this.save,
  });

  final _Row privacy;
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

  @override
  void dispose() {
    _previewInput.dispose();
    super.dispose();
  }

  String _previewRedacted(String input) {
    if (input.isEmpty) return '';
    var out = input;
    if (_apiKeys) {
      out = out.replaceAll(
        RegExp(
          r'\b(?:sk-[A-Za-z0-9_\-]{16,}|ghp_[A-Za-z0-9]{20,}|AIza[0-9A-Za-z_\-]{25,}|AKIA[0-9A-Z]{16})\b',
        ),
        '[REDACTED:api_key]',
      );
    }
    if (_privateKeys) {
      out = out.replaceAll(
        RegExp(
          r'-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z0-9 ]*PRIVATE KEY-----',
        ),
        '[REDACTED:private_key]',
      );
    }
    if (_emailPhone) {
      out = out.replaceAll(
        RegExp(
          r'\b[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}\b|\b1[3-9]\d{9}\b',
        ),
        '[REDACTED:email_phone]',
      );
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final stats = widget.stats;
    final previewOut = _previewRedacted(_previewInput.text);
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
          onPressed: widget.busy
              ? null
              : () => widget.save({
                  'enabled': _enabled,
                  'action': _action,
                  'builtin_api_keys': _apiKeys,
                  'builtin_private_keys': _privateKeys,
                  'builtin_email_phone': _emailPhone,
                  'custom_rules': _rows(widget.privacy['custom_rules']),
                }),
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
            onChanged: widget.busy
                ? null
                : (v) => setState(() => _enabled = v),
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
                onPressed: () => setState(() => _action = 'redact'),
              ),
              AckwrapChoice(
                key: const ValueKey('ai-privacy-mode-block'),
                label: strings.aiPrivacyBlock,
                selected: _action == 'block',
                onPressed: () => setState(() => _action = 'block'),
              ),
            ],
          ),
          CheckboxListTile(
            key: const ValueKey('ai-privacy-api-keys'),
            contentPadding: EdgeInsets.zero,
            value: _apiKeys,
            onChanged: widget.busy
                ? null
                : (v) => setState(() => _apiKeys = v == true),
            title: Text(strings.aiPrivacyRuleApiKeys),
          ),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value: _privateKeys,
            onChanged: widget.busy
                ? null
                : (v) => setState(() => _privateKeys = v == true),
            title: Text(strings.aiPrivacyRulePrivateKeys),
          ),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value: _emailPhone,
            onChanged: widget.busy
                ? null
                : (v) => setState(() => _emailPhone = v == true),
            title: Text(strings.aiPrivacyRuleEmailPhone),
          ),
          if (stats != null)
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                _tag(context, '${strings.aiPrivacyScanned}: ${stats['scanned'] ?? 0}'),
                _tag(
                  context,
                  '${strings.aiPrivacyRedacted}: ${stats['redacted'] ?? 0}',
                  active: (stats['redacted'] as num? ?? 0) > 0,
                ),
                _tag(context, '${strings.aiPrivacyBlocked}: ${stats['blocked'] ?? 0}'),
              ],
            ),
          TextField(
            key: const ValueKey('ai-privacy-test-input'),
            controller: _previewInput,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: strings.aiPrivacyTestLabel,
              hintText: 'test sk-1234567890abcdef1234 or user@example.com',
            ),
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
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(fontFamily: 'monospace'),
              ),
            ),
        ],
      ),
    );
  }
}

class _CreateGatewayKeyDialog extends StatefulWidget {
  const _CreateGatewayKeyDialog();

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
    title: Text(strings.aiKeyCreate),
    content: SizedBox(
      width: 480,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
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
          if (name.isEmpty) return;
          final reqLim = int.tryParse(_reqLimit.text.trim()) ?? 0;
          final usdLim = double.tryParse(_usdLimit.text.trim()) ?? 0;
          final models = _models.text
              .split(',')
              .map((e) => e.trim())
              .where((e) => e.isNotEmpty)
              .toList();
          Navigator.pop(context, <String, Object?>{
            'name': name,
            'allowed_clients': _selectedClients.toList(),
            'allowed_models': models,
            'daily_req_limit': reqLim < 0 ? 0 : reqLim,
            'daily_limit_usd': usdLim < 0 ? 0 : usdLim,
          });
        },
        child: Text(strings.aiSave),
      ),
    ],
  );
}
