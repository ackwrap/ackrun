part of 'ai_workbench_page.dart';

extension _CliIntegrations on _AiWorkbenchPageState {
  int? get _runningPort => running ? (_status['port'] as num?)?.toInt() : null;
  String get _runningProtocol => (_status['protocol'] as String?) ?? '';

  Future<void> _refreshCliStatuses() async {
    final statuses = await _integrator.inspectAll(gatewayPort: _runningPort);
    if (!mounted) return;
    _updateState(() => _cliStatuses = statuses);
  }

  Widget _cliIntegrationsSection() {
    final t = AckwrapTokens.of(context);
    return AdvancedToolSection(
      title: strings.aiCliSectionTitle,
      description: strings.aiCliSectionHint,
      actions: const [],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          for (final status in _cliStatuses) _cliStatusCard(status, t),
        ],
      ),
    );
  }

  Widget _cliStatusCard(AiClientStatus status, AckwrapTokens t) {
    final dependent = status.dependsOnGateway(_runningPort);
    final modeLabel = switch (status.detectedMode) {
      AiClientDetectedMode.unconfigured => strings.aiCliStatusUnconfigured,
      AiClientDetectedMode.official => strings.aiCliStatusOfficial,
      AiClientDetectedMode.gateway => strings.aiCliStatusGateway,
      AiClientDetectedMode.direct => strings.aiCliStatusDirect,
      AiClientDetectedMode.legacy => strings.aiCliStatusLegacy,
      AiClientDetectedMode.invalid => strings.aiCliStatusInvalid,
    };

    return Container(
      key: ValueKey('ai-cli-card-${status.client.id}'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        border: Border.all(color: dependent ? t.accentBorder : t.line),
        borderRadius: BorderRadius.circular(t.radiusMedium),
        color: dependent ? t.accentWash : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          Row(
            children: [
              Icon(
                Icons.terminal_rounded,
                size: 19,
                color: dependent ? t.accent : t.secondary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 2,
                  children: [
                    Text(
                      status.client.displayName,
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    if (status.configPath.isNotEmpty)
                      Text(
                        status.configPath,
                        style: Theme.of(context).textTheme.bodySmall,
                        overflow: TextOverflow.ellipsis,
                      ),
                  ],
                ),
              ),
              _tag(context, modeLabel, active: dependent),
            ],
          ),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              _tag(
                context,
                switch (status.client.protocol) {
                  'openai' => strings.aiOpen,
                  'anthropic' => 'Anthropic',
                  'gemini' => strings.aiGemini,
                  _ => status.client.protocol,
                },
              ),
              if (status.hasOfficialOAuth)
                _tag(context, strings.aiCliOAuthDetected, active: true),
              if (status.activeBaseUrl.isNotEmpty)
                _tag(context, status.activeBaseUrl),
              if (status.activeModel.isNotEmpty)
                _tag(context, status.activeModel),
            ],
          ),
          if (status.hasLegacyConfig)
            Text(
              strings.aiCliLegacyNotice,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              AckwrapActionButton(
                key: ValueKey('ai-cli-config-${status.client.id}'),
                label: strings.aiCliConfigure,
                icon: Icons.tune_rounded,
                variant: AckwrapButtonVariant.primary,
                onPressed: _busy ? null : () => _openCliConfigureDialog(status),
              ),
              if (status.hasBackup)
                AckwrapActionButton(
                  key: ValueKey('ai-cli-restore-${status.client.id}'),
                  label: strings.aiCliRestore,
                  icon: Icons.restore_rounded,
                  onPressed: _busy ? null : () => _restoreCli(status.client),
                ),
              if (status.client == AiCliClient.codex && status.hasLegacyConfig)
                AckwrapActionButton(
                  key: ValueKey('ai-cli-clean-legacy-${status.client.id}'),
                  label: strings.aiCliCleanLegacy,
                  icon: Icons.cleaning_services_outlined,
                  onPressed: _busy ? null : _cleanLegacyCodex,
                ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _openCliConfigureDialog(AiClientStatus status) async {
    final matchingGateway =
        running && status.client.supportsGatewayProtocol(_runningProtocol);
    final initialMode = matchingGateway
        ? AiClientMode.gateway
        : status.detectedMode == AiClientDetectedMode.direct
        ? AiClientMode.direct
        : AiClientMode.official;
    final applied = await showDialog<bool>(
      context: context,
      builder: (_) => _CliConfigureDialog(
        integrator: _integrator,
        status: status,
        initialMode: initialMode,
        gatewayRunning: running,
        gatewayProtocol: _runningProtocol,
        gatewayPort: _runningPort,
        gatewayAccessKey: _key,
        activeModel: _status['model'] as String? ?? '',
      ),
    );
    if (mounted && applied == true) {
      await _refreshCliStatuses();
      if (mounted) AckwrapToastHost.show(context, strings.aiCliApplied);
    }
  }

  Future<void> _cleanLegacyCodex() async {
    try {
      final plan = await _integrator.previewLegacyCodexCleanup();
      if (!mounted) return;
      final applied = await showDialog<bool>(
        context: context,
        builder: (_) => _CliPreviewConfirmDialog(
          integrator: _integrator,
          title: '${strings.aiCliCleanLegacy} · ${AiCliClient.codex.displayName}',
          plan: plan,
        ),
      );
      if (mounted && applied == true) {
        await _refreshCliStatuses();
        if (mounted) AckwrapToastHost.show(context, strings.aiCliApplied);
      }
    } catch (e) {
      if (mounted) _updateState(() => _error = advancedToolError(e));
    }
  }

  Future<void> _restoreCli(AiCliClient client) async {
    try {
      final restored = await _integrator.restore(client);
      if (!mounted) return;
      if (restored) {
        await _refreshCliStatuses();
        if (mounted) AckwrapToastHost.show(context, strings.aiCliRestored);
      }
    } on AiClientConflictException catch (e) {
      if (!mounted) return;
      if (e.code == AiClientConflictCode.modifiedExternally) {
        final force = await showDialog<bool>(
          context: context,
          builder: (d) => AlertDialog(
            title: Text(strings.aiCliRestoreConflictTitle),
            content: Text(strings.aiCliRestoreConflictBody),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(d, false),
                child: Text(strings.aiCancel),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(d, true),
                child: Text(strings.aiCliForceRestore),
              ),
            ],
          ),
        );
        if (mounted && force == true) {
          await _integrator.restore(client, force: true);
          await _refreshCliStatuses();
          if (mounted) AckwrapToastHost.show(context, strings.aiCliRestored);
        }
      } else {
        _updateState(() => _error = e.toString());
      }
    } catch (e) {
      if (mounted) _updateState(() => _error = advancedToolError(e));
    }
  }
}

String _conflictMessage(AiClientConflictKind kind) => switch (kind) {
  AiClientConflictKind.existingCustomConfig => strings.aiCliConflictCustom,
  AiClientConflictKind.legacyConfigDetected => strings.aiCliConflictLegacy,
  AiClientConflictKind.oauthPreserved => strings.aiCliConflictOAuth,
  AiClientConflictKind.protocolMismatch => strings.aiCliConflictProtocol,
  AiClientConflictKind.missingGatewayKey => strings.aiCliConflictMissingKey,
  AiClientConflictKind.invalidExistingConfig =>
    strings.aiCliConflictInvalidConfig,
};

class _CliConfigureDialog extends StatefulWidget {
  const _CliConfigureDialog({
    required this.integrator,
    required this.status,
    required this.initialMode,
    required this.gatewayRunning,
    required this.gatewayProtocol,
    required this.gatewayPort,
    required this.gatewayAccessKey,
    required this.activeModel,
  });

  final AiClientIntegrator integrator;
  final AiClientStatus status;
  final AiClientMode initialMode;
  final bool gatewayRunning;
  final String gatewayProtocol;
  final int? gatewayPort;
  final String? gatewayAccessKey;
  final String activeModel;

  @override
  State<_CliConfigureDialog> createState() => _CliConfigureDialogState();
}

class _CliConfigureDialogState extends State<_CliConfigureDialog> {
  late AiClientMode _mode = widget.initialMode;
  late final _baseUrl = TextEditingController(
    text: widget.status.detectedMode == AiClientDetectedMode.direct
        ? widget.status.activeBaseUrl
        : '',
  );
  final _apiKey = TextEditingController();
  late final _model = TextEditingController(
    text: widget.activeModel.isNotEmpty
        ? widget.activeModel
        : widget.status.activeModel,
  );
  AiClientApplyPlan? _plan;
  String? _error;
  bool _busy = false;

  void _invalidatePreview() {
    if (_plan != null || _error != null) {
      setState(() {
        _plan = null;
        _error = null;
      });
    }
  }

  @override
  void initState() {
    super.initState();
    _baseUrl.addListener(_invalidatePreview);
    _apiKey.addListener(_invalidatePreview);
    _model.addListener(_invalidatePreview);
  }

  @override
  void dispose() {
    _baseUrl.removeListener(_invalidatePreview);
    _apiKey.removeListener(_invalidatePreview);
    _model.removeListener(_invalidatePreview);
    _baseUrl.dispose();
    _apiKey.dispose();
    _model.dispose();
    super.dispose();
  }

  Future<void> _generatePreview() async {
    setState(() {
      _busy = true;
      _error = null;
      _plan = null;
    });
    try {
      final plan = await widget.integrator.preview(
        AiClientApplyRequest(
          client: widget.status.client,
          mode: _mode,
          baseUrl: _baseUrl.text,
          apiKey: _apiKey.text,
          model: _model.text,
          gatewayRunning: widget.gatewayRunning,
          gatewayProtocol: widget.gatewayProtocol,
          gatewayPort: widget.gatewayPort,
          gatewayAccessKey: widget.gatewayAccessKey,
        ),
      );
      if (mounted) setState(() => _plan = plan);
    } catch (e) {
      if (mounted) setState(() => _error = advancedToolError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _applyPlan() async {
    final plan = _plan;
    if (plan == null || !plan.canApply || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.integrator.apply(plan);
      if (mounted) Navigator.pop(context, true);
    } on AiClientConflictException catch (e) {
      if (mounted) {
        setState(() {
          _plan = null;
          _error = e.code == AiClientConflictCode.changedSincePreview
              ? strings.aiCliConflictChanged
              : e.toString();
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = advancedToolError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final plan = _plan;
    return AlertDialog(
      title: Text('${strings.aiCliConfigure} · ${widget.status.client.displayName}'),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final m in AiClientMode.values)
                    AckwrapChoice(
                      key: ValueKey('ai-cli-mode-${m.id}'),
                      label: switch (m) {
                        AiClientMode.gateway => strings.aiCliModeGateway,
                        AiClientMode.direct => strings.aiCliModeDirect,
                        AiClientMode.official => strings.aiCliModeOfficial,
                      },
                      selected: _mode == m,
                      onPressed: () {
                        if (!_busy && _mode != m) {
                          setState(() {
                            _mode = m;
                            _plan = null;
                            _error = null;
                          });
                        }
                      },
                    ),
                ],
              ),
              if (_mode == AiClientMode.direct) ...[
                advancedTextField(
                  strings.aiCliDirectUrl,
                  _baseUrl,
                  hint: switch (widget.status.client) {
                    AiCliClient.codex => 'https://api.openai.com/v1',
                    AiCliClient.claudeCode => 'https://api.anthropic.com',
                    AiCliClient.geminiCli =>
                      'https://generativelanguage.googleapis.com/v1beta',
                    AiCliClient.openCode => 'https://api.openai.com/v1',
                  },
                  enabled: !_busy,
                ),
                advancedTextField(
                  strings.aiCliDirectKey,
                  _apiKey,
                  enabled: !_busy,
                  secret: true,
                ),
              ],
              if (_mode != AiClientMode.official)
                advancedTextField(
                  strings.aiCliModelOptional,
                  _model,
                  enabled: !_busy,
                ),
              if (_error != null)
                AckwrapNotice(message: _error!, isError: true),
              if (plan != null) _CliPlanPreviewBody(plan: plan),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context, false),
          child: Text(strings.aiCancel),
        ),
        if (plan == null || !plan.canApply)
          FilledButton(
            key: const ValueKey('ai-cli-preview-btn'),
            onPressed: _busy ? null : _generatePreview,
            child: Text(strings.aiCliPreviewAction),
          )
        else ...[
          TextButton(
            onPressed: _busy ? null : _generatePreview,
            child: Text(strings.aiCliPreviewAction),
          ),
          FilledButton(
            key: const ValueKey('ai-cli-apply-btn'),
            onPressed: _busy ? null : _applyPlan,
            child: Text(strings.aiCliApplyAction),
          ),
        ],
      ],
    );
  }
}

class _CliPreviewConfirmDialog extends StatefulWidget {
  const _CliPreviewConfirmDialog({
    required this.integrator,
    required this.title,
    required this.plan,
  });

  final AiClientIntegrator integrator;
  final String title;
  final AiClientApplyPlan plan;

  @override
  State<_CliPreviewConfirmDialog> createState() =>
      _CliPreviewConfirmDialogState();
}

class _CliPreviewConfirmDialogState extends State<_CliPreviewConfirmDialog> {
  bool _busy = false;
  String? _error;

  Future<void> _confirm() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.integrator.apply(widget.plan);
      if (mounted) Navigator.pop(context, true);
    } on AiClientConflictException catch (e) {
      if (mounted) {
        setState(
          () => _error = e.code == AiClientConflictCode.changedSincePreview
              ? strings.aiCliConflictChanged
              : e.toString(),
        );
      }
    } catch (e) {
      if (mounted) setState(() => _error = advancedToolError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: SizedBox(
      width: 560,
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            if (_error != null) AckwrapNotice(message: _error!, isError: true),
            _CliPlanPreviewBody(plan: widget.plan),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: _busy ? null : () => Navigator.pop(context, false),
        child: Text(strings.aiCancel),
      ),
      if (widget.plan.canApply && widget.plan.hasChanges)
        FilledButton(
          onPressed: _busy ? null : _confirm,
          child: Text(strings.aiCliApplyAction),
        ),
    ],
  );
}

class _CliPlanPreviewBody extends StatelessWidget {
  const _CliPlanPreviewBody({required this.plan});
  final AiClientApplyPlan plan;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        for (final conflict in plan.conflicts)
          AckwrapNotice(
            message: _conflictMessage(conflict),
            isError:
                conflict == AiClientConflictKind.protocolMismatch ||
                conflict == AiClientConflictKind.missingGatewayKey ||
                conflict == AiClientConflictKind.invalidExistingConfig,
          ),
        if (plan.canApply && !plan.hasChanges)
          Text(
            strings.aiCliNoChanges,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        for (final file in plan.files)
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              border: Border.all(color: t.line),
              borderRadius: BorderRadius.circular(t.radiusSmall),
              color: t.panelInset(context),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 6,
              children: [
                Text(
                  file.filePath,
                  style: Theme.of(context).textTheme.labelMedium,
                ),
                Text(
                  strings.aiCliBefore,
                  style: Theme.of(context).textTheme.labelSmall,
                ),
                SelectableText(
                  file.beforeRedacted.isEmpty
                      ? strings.aiCliEmptyFile
                      : file.beforeRedacted.trimRight(),
                  style: Theme.of(
                    context,
                  ).textTheme.bodySmall?.copyWith(fontFamily: 'monospace'),
                ),
                const Divider(height: 12),
                Text(
                  strings.aiCliAfter,
                  style: Theme.of(context).textTheme.labelSmall,
                ),
                SelectableText(
                  file.afterRedacted.isEmpty
                      ? strings.aiCliEmptyFile
                      : file.afterRedacted.trimRight(),
                  style: Theme.of(
                    context,
                  ).textTheme.bodySmall?.copyWith(fontFamily: 'monospace'),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
