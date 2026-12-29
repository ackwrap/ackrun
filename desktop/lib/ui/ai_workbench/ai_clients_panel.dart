part of 'ai_workbench_page.dart';

const _effortOptions = ['auto', 'low', 'medium', 'high', 'xhigh'];

String _effortLabel(String value) => switch (value) {
  'auto' => strings.aiCliEffortAuto,
  'low' => strings.aiCliEffortLow,
  'medium' => strings.aiCliEffortMedium,
  'high' => strings.aiCliEffortHigh,
  'xhigh' => strings.aiCliEffortXHigh,
  _ => value,
};

Widget _effortField({
  Key? key,
  required String value,
  required ValueChanged<String>? onChanged,
}) => _aiSelect(
  key: key,
  label: strings.aiCliEffort,
  value: _effortOptions.contains(value) ? value : 'auto',
  items: [
    for (final effort in _effortOptions)
      DropdownMenuItem(value: effort, child: Text(_effortLabel(effort))),
  ],
  onChanged: onChanged == null
      ? null
      : (next) {
          if (next != null && next != value) onChanged(next);
        },
);

extension _CliIntegrations on _AiWorkbenchPageState {
  int? get _runningPort => running ? (_status['port'] as num?)?.toInt() : null;
  String get _runningProtocol => (_status['protocol'] as String?) ?? '';

  Future<void> _refreshCliStatuses() async {
    final revision = ++_cliRevision;
    try {
      final (statuses, grok) = await _integrator.inspectWorkbench(
        gatewayPort: _runningPort,
        native: _environment == 'native',
      );
      if (!mounted || revision != _cliRevision) return;
      _updateState(() {
        _grok = grok;
        _setCliStatuses(statuses);
      });
    } on Exception {
      if (!mounted || revision != _cliRevision) return;
      _updateState(() => _environmentError = strings.aiEnvironmentFailed);
    }
  }

  void _setCliStatuses(
    List<AiClientStatus> statuses, [
    Map<AiCliClient, bool?>? checks,
  ]) {
    _environmentError = null;
    _cliStatuses = statuses.where((s) => s.installed).toList();
    _knownDependencies[_environment] = statuses;
    _cliChecks =
        checks ??
        {
          for (final s in statuses)
            s.client: _integrator.matchesManagedFiles(s.client),
        };
    _cliRestartNeeded.removeWhere((client) => _cliChecks[client] == null);
  }

  List<AiCliClient> get _installedClients => [
    for (final s in _cliStatuses) s.client,
  ];

  List<_Row> get _clientBindings => _rows(workspaceSettings['client_bindings']);
  List<_Row> get _profiles => _rows(workspaceSettings['profiles']);

  _Row? _bindingFor(AiCliClient client) => _clientBindings
      .where((b) => b['client'] == client.id && b['enabled'] == true)
      .firstOrNull;

  Future<void> _setClientBinding(AiCliClient client) async {
    final existing = _bindingFor(client);
    final picked = await _pickGlobalModel(
      allowRoutes: true,
      allowCustom: false,
      initialValue: existing == null
          ? null
          : (existing['model'] ?? '') == ''
          ? 'route:${existing['source']}'
          : '${existing['source']}:${existing['model']}',
      title: '${client.displayName} · ${strings.aiBindingLabel}',
    );
    if (!mounted || picked == null) return;
    final src = picked.isRoute ? picked.routeId! : (picked.providerId ?? '');
    if (src.isEmpty) return;
    final toast = strings.aiBindingSaved;
    final result = await _sendAndReturn(
      ManagementRoute.postAiWorkspace,
      body: {
        'action': 'client_binding',
        'client_binding': {
          'client': client.id,
          'source': src,
          'model': picked.isRoute ? '' : picked.modelId,
          'enabled': true,
        },
      },
    );
    if (mounted && result != null && _error == null) {
      AckwrapToastHost.show(context, toast);
    }
  }

  Future<void> _clearClientBinding(AiCliClient client) async {
    final toast = strings.aiBindingSaved;
    final result = await _sendAndReturn(
      ManagementRoute.postAiWorkspace,
      body: {
        'action': 'client_binding',
        'client_binding': {
          'client': client.id,
          'source': '',
          'model': '',
          'enabled': false,
        },
      },
    );
    if (mounted && result != null && _error == null) {
      AckwrapToastHost.show(context, toast);
    }
  }

  bool _profileInUse(_Row profile) {
    if (!aiProfileMatches(profile, _status, checkFiles: true)) return false;
    for (final file in _rows(profile['clients'])) {
      final status = _cliStatuses
          .where((s) => s.client.id == file['client'])
          .firstOrNull;
      if (status == null ||
          !status.managedByAckwrap ||
          status.detectedMode != AiClientDetectedMode.gateway ||
          _cliChecks[status.client] != true ||
          status.activeModel != (file['model'] ?? '') ||
          status.reasoningEffort != (file['reasoning_effort'] ?? '') ||
          !mapEquals(
            status.slotModels,
            Map<String, String>.from(file['slot_models'] ?? {}),
          )) {
        return false;
      }
    }
    return true;
  }

  Widget _profilesSection() {
    final t = AckwrapTokens.of(context);
    return AdvancedToolSection(
      title: strings.aiProfilesTitle,
      description: strings.aiProfilesHint,
      actions: [
        _aiAction(
          key: const ValueKey('ai-profile-save-btn'),
          label: strings.aiProfileSave,
          icon: Icons.bookmark_add_outlined,
          variant: AckwrapButtonVariant.primary,
          onPressed: _busy ? null : _openSaveProfileDialog,
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          if (_profiles.isEmpty) Text(strings.aiProfileEmpty),
          for (final p in _profiles)
            Container(
              key: ValueKey('ai-profile-card-${p['id']}'),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                border: Border.all(color: t.line),
                borderRadius: BorderRadius.circular(t.radiusSmall),
              ),
              child: Row(
                children: [
                  Icon(
                    _profileInUse(p)
                        ? Icons.check_circle_outline
                        : Icons.layers_outlined,
                    size: 18,
                    color: t.accent,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 2,
                      children: [
                        Text(
                          p['name'] as String? ?? '',
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                        if ((p['description'] as String? ?? '').isNotEmpty)
                          Text(
                            p['description'] as String,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            if ((p['default_source'] as String? ?? '')
                                .isNotEmpty)
                              _tag(
                                context,
                                '${_name(p['default_source'] as String)}${(p['default_model'] as String? ?? '').isNotEmpty ? ' / ${p['default_model']}' : ''}',
                              ),
                            for (final b in _rows(
                              p['bindings'],
                            ).where((e) => e['enabled'] == true))
                              _tag(
                                context,
                                '${b['client']}: ${_name(b['source'] as String? ?? '')}',
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  _aiAction(
                    key: ValueKey('ai-profile-apply-${p['id']}'),
                    label: strings.aiProfileApply,
                    icon: Icons.play_arrow_rounded,
                    onPressed: _busy ? null : () => _applyProfile(p),
                  ),
                  IconButton(
                    key: ValueKey('ai-profile-delete-${p['id']}'),
                    tooltip: strings.aiRemove,
                    onPressed: _busy
                        ? null
                        : () => _send(
                            ManagementRoute.postAiWorkspace,
                            body: {'action': 'profile_delete', 'id': p['id']},
                          ),
                    icon: Icon(
                      Icons.delete_outline_rounded,
                      size: 18,
                      color: t.error,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _applyProfile(_Row profile) async {
    if (!running) {
      _updateState(() => _error = strings.aiStartHint);
      return;
    }
    final instance = _status['instance'];
    final revision = _status['switch_revision'] as String?;
    final environment = _environment;
    final plans = <AiClientApplyPlan>[];
    try {
      for (final snapshot in _rows(profile['clients'])) {
        final client = AiCliClient.values.firstWhere(
          (c) => c.id == snapshot['client'],
        );
        final status = _cliStatuses
            .where((s) => s.client == client)
            .firstOrNull;
        if (status == null ||
            !status.managedByAckwrap ||
            status.detectedMode != AiClientDetectedMode.gateway ||
            _integrator.matchesManagedFiles(client) != true) {
          throw ApiException(strings.aiDiskMismatch);
        }
        plans.add(
          await _integrator.preview(
            AiClientApplyRequest(
              client: client,
              mode: AiClientMode.gateway,
              model: snapshot['model'] as String? ?? '',
              reasoningEffort: snapshot['reasoning_effort'] as String? ?? '',
              slotModels: Map<String, String>.from(
                snapshot['slot_models'] ?? {},
              ),
              gatewayRunning: running,
              gatewayPort: _runningPort,
              gatewayProtocol: _runningProtocol,
              gatewayAccessKey: _key,
            ),
          ),
        );
      }
      if (!mounted) return;
      final changed = await _showAiDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _CliPreviewConfirmDialog(
          title: '${strings.aiProfileApply} · ${profile['name']}',
          summary: [
            _environmentLabel,
            if ((profile['default_source'] ?? '') != '')
              '${strings.aiGateway} → ${_name(profile['default_source'])} ${profile['default_model'] ?? ''}',
            for (final c in _installedClients)
              _profileBindingLabel(c, _rows(profile['bindings'])),
          ].join('\n'),
          integrator: _integrator,
          plans: plans,
          gatewayInstance: instance as String?,
          verify: () async {
            if (environment != _environment) {
              throw ApiException(strings.aiModelsChanged);
            }
            await _verifyGateway(instance, revision: revision);
          },
          commitWorkspace: () => _commitWorkspace({
            'action': 'profile_apply',
            'switch_revision': ?revision,
            'id': profile['id'],
            'updated_at': profile['updated_at'],
            'instance': instance,
          }),
        ),
      );
      if (!mounted || changed != true) return;
      _updateState(
        () => _cliRestartNeeded.addAll(
          plans.where((p) => p.hasChanges).map((p) => p.client),
        ),
      );
      await _refreshCliStatuses();
      if (mounted) AckwrapToastHost.show(context, strings.aiProfileApplied);
    } catch (e) {
      if (mounted) _updateState(() => _error = advancedToolError(e));
    }
  }

  String _profileBindingLabel(AiCliClient client, List<_Row> list) {
    final b = list
        .where((v) => v['client'] == client.id && v['enabled'] == true)
        .firstOrNull;
    final target = b == null
        ? strings.aiBindingFollowGlobal
        : '${_name(b['source'])} ${b['model'] ?? ''}';
    return '${client.displayName} → $target';
  }

  String _unchangedBinding(AiCliClient client) {
    final target = _profileBindingLabel(client, _clientBindings);
    return '${strings.aiBindingKeep}\n$target\n${strings.aiGateway} → $_destination';
  }

  Future<void> _verifyGateway(Object? instance, {String? revision}) async {
    if (!mounted ||
        widget.call == null ||
        !running ||
        instance != _status['instance']) {
      throw ApiException(strings.aiModelsChanged);
    }
    final current = await widget.call!(ManagementRoute.getAiStatus) as Map;
    if (!mounted ||
        current['running'] != true ||
        current['instance'] != instance ||
        revision != null && current['switch_revision'] != revision ||
        current['workspace_error'] == true ||
        _status['instance'] != instance) {
      throw ApiException(strings.aiModelsChanged);
    }
  }

  Future<void> _commitWorkspace(_Row body) async {
    if (!mounted || body['instance'] != _status['instance'] || !running) {
      throw ApiException(strings.aiModelsChanged);
    }
    await _edit(body);
  }

  Future<void> _bindSelection(
    AiCliClient client,
    AiModelSelection picked,
    Object? instance,
  ) => _commitWorkspace({
    'action': 'client_binding',
    'instance': instance,
    'client_binding': {
      'client': client.id,
      'source': picked.routeId ?? picked.providerId,
      'model': picked.isRoute ? '' : picked.modelId,
      'enabled': true,
    },
  });

  Future<void> _openSaveProfileDialog() async {
    final result = await _showAiDialog<({String name, String desc})>(
      context: context,
      builder: (_) => const _SaveProfileDialog(),
    );
    if (mounted && result != null) {
      await _refreshCliStatuses();
      if (!mounted) return;
      if (_cliStatuses.any(
        (s) =>
            s.managedByAckwrap &&
            s.detectedMode == AiClientDetectedMode.gateway &&
            _cliChecks[s.client] != true,
      )) {
        _updateState(() => _error = strings.aiDiskMismatch);
        return;
      }
      await _send(
        ManagementRoute.postAiWorkspace,
        body: {
          'action': 'profile_save',
          'profile': {
            'name': result.name,
            'description': result.desc,
            'default_source': source,
            'default_model': _status['model'] as String? ?? '',
            'bindings': _clientBindings,
            'clients': [
              for (final c in _cliStatuses)
                if (c.managedByAckwrap &&
                    c.detectedMode == AiClientDetectedMode.gateway)
                  {
                    'client': c.client.id,
                    'model': c.activeModel,
                    'reasoning_effort': c.reasoningEffort,
                    'slot_models': c.slotModels,
                  },
            ],
          },
        },
      );
    }
  }

  Widget _cliIntegrationsSection() {
    final t = AckwrapTokens.of(context);
    return AdvancedToolSection(
      title: strings.aiCliSectionTitle,
      description: strings.aiCliSectionHint,
      actions: [
        _aiAction(
          label: strings.aiRecheck,
          icon: Icons.refresh,
          onPressed: _busy ? null : _refreshCliStatuses,
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          if (_cliStatuses.isEmpty && !_grokInstalled)
            Text(strings.aiNoLocalClients),
          if (_cliStatuses.isNotEmpty)
            AdvancedToolGrid(
              children: [
                for (final status in _cliStatuses) _cliStatusCard(status, t),
              ],
            ),
          if (_grokInstalled) _grokSummary(),
        ],
      ),
    );
  }

  Widget _grokSummary() => Wrap(
    crossAxisAlignment: WrapCrossAlignment.center,
    spacing: 10,
    children: [
      const AckwrapTableText('Grok Build', strong: true),
      if (_grok case final info?) ...[
        if (info.model.isNotEmpty) Text(info.model),
        if (info.effort.isNotEmpty) Text(_effortLabel(info.effort)),
      ],
      _tag(context, strings.aiGrokLocal),
    ],
  );

  Widget _overviewClientsCard() {
    final t = AckwrapTokens.of(context);
    Widget client(AiClientStatus status) {
      final active = status.detectedMode == AiClientDetectedMode.gateway;
      return Row(
        spacing: 8,
        children: [
          Icon(
            Icons.circle,
            size: 8,
            color: status.dependsOnGateway(_runningPort)
                ? t.success
                : active
                ? t.warning
                : t.tertiary,
          ),
          Expanded(
            child: AckwrapTableText(status.client.displayName, strong: true),
          ),
        ],
      );
    }

    Widget model(AiClientStatus status) => AckwrapTableText(
      status.activeModel.isEmpty ? '—' : status.activeModel,
      key: ValueKey('ai-overview-model-${status.client.id}'),
    );
    Widget mode(AiClientStatus status) => Align(
      alignment: AlignmentDirectional.centerStart,
      child: _tag(
        context,
        _cliModeLabel(status.detectedMode),
        active: status.dependsOnGateway(_runningPort),
      ),
    );

    return AdvancedToolSection(
      title: _environment == 'native'
          ? strings.aiOverviewClients
          : '${strings.aiOverviewClients} · $_environment',
      description: strings.aiCliSectionHint,
      actions: [
        if (available)
          _aiAction(
            label: strings.aiClients,
            icon: Icons.terminal_rounded,
            onPressed: () => _go(_Tab.clients),
          ),
      ],
      child: AckwrapTable(
        shrinkWrap: true,
        minimumWidth: 680,
        cellInset: 10,
        columns: [
          (strings.aiClients, 25),
          (strings.aiModel, 39),
          (strings.aiCliEffort, 14),
          (strings.aiStatus, 22),
        ],
        rowCount: _cliStatuses.length + (_grokInstalled ? 1 : 0),
        cells: (context, i) {
          if (i == _cliStatuses.length) {
            final grok = _grok!;
            return [
              Row(
                spacing: 8,
                children: [
                  Icon(Icons.circle, size: 8, color: t.tertiary),
                  const Expanded(
                    child: AckwrapTableText('Grok Build', strong: true),
                  ),
                ],
              ),
              AckwrapTableText(grok.model.isEmpty ? '—' : grok.model),
              AckwrapTableText(
                grok.effort.isEmpty ? '—' : _effortLabel(grok.effort),
              ),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: _tag(context, strings.aiGrokLocal),
              ),
            ];
          }
          final status = _cliStatuses[i];
          return [
            client(status),
            model(status),
            AckwrapTableText(
              status.reasoningEffort.isEmpty
                  ? '—'
                  : _effortLabel(status.reasoningEffort),
              key: ValueKey('ai-overview-effort-${status.client.id}'),
            ),
            mode(status),
          ];
        },
        compactRow: (context, i) {
          if (i == _cliStatuses.length) return _grokSummary();
          final status = _cliStatuses[i];
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              spacing: 4,
              children: [
                Row(
                  spacing: 8,
                  children: [
                    Expanded(child: client(status)),
                    Flexible(fit: FlexFit.loose, child: mode(status)),
                  ],
                ),
                Padding(
                  padding: const EdgeInsetsDirectional.only(start: 16),
                  child: Row(
                    spacing: 8,
                    children: [
                      Expanded(child: model(status)),
                      if (status.reasoningEffort.isNotEmpty)
                        Text(
                          _effortLabel(status.reasoningEffort),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  String _cliModeLabel(AiClientDetectedMode mode) => switch (mode) {
    AiClientDetectedMode.unconfigured => strings.aiCliStatusUnconfigured,
    AiClientDetectedMode.official => strings.aiCliStatusOfficial,
    AiClientDetectedMode.gateway => strings.aiCliStatusGateway,
    AiClientDetectedMode.direct => strings.aiCliStatusDirect,
    AiClientDetectedMode.legacy => strings.aiCliStatusLegacy,
    AiClientDetectedMode.invalid => strings.aiCliStatusInvalid,
  };

  Future<void> _previewAndConfirmCliRequest(
    AiClientApplyRequest req, {
    required String title,
    AiModelSelection? selection,
  }) async {
    final instance = _status['instance'];
    try {
      final plan = await _integrator.preview(req);
      if (!mounted) return;
      final applied = await _showAiDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _CliPreviewConfirmDialog(
          integrator: _integrator,
          title: title,
          plans: [plan],
          gatewayInstance: instance as String?,
          verify: req.mode == AiClientMode.gateway
              ? () => _verifyGateway(instance)
              : null,
          summary: selection != null
              ? '${strings.aiBindingWrite} → ${selection.displayLabel}'
              : req.mode == AiClientMode.gateway
              ? _unchangedBinding(req.client)
              : null,
          commitWorkspace: selection == null
              ? null
              : () => _bindSelection(req.client, selection, instance),
        ),
      );
      if (mounted && applied == true) {
        if (plan.hasChanges) {
          _updateState(() => _cliRestartNeeded.add(req.client));
        }
        await _refreshCliStatuses();
        if (mounted) {
          AckwrapToastHost.show(
            context,
            plan.hasChanges ? strings.aiCliApplied : strings.aiBindingSaved,
          );
        }
      }
    } catch (e) {
      if (mounted) _updateState(() => _error = advancedToolError(e));
    }
  }

  Future<void> _quickPickCliModel(
    AiClientStatus status, {
    String? slotKey,
  }) async {
    final currentVal = slotKey == null
        ? status.activeModel
        : (status.slotModels[slotKey] ?? '');
    final bound = _bindingFor(status.client);
    final target = bound?['source'] ?? source;
    final picked = await _pickGlobalModel(
      allowRoutes: slotKey == null,
      filterProviderId: slotKey == null ? null : target,
      allowCustom: true,
      initialValue: routes.any((r) => r['id'] == target)
          ? 'route:$target'
          : '$target:$currentVal',
      title: slotKey == null
          ? '${status.client.displayName} · ${strings.aiPickerTitle}'
          : '${status.client.displayName} · ${slotKey.toUpperCase()}',
    );
    if (!mounted || picked == null) return;

    final nextSlots = Map<String, String>.from(status.slotModels);
    var nextModel = status.activeModel;
    if (slotKey != null) {
      nextSlots[slotKey] = picked.modelId;
    } else {
      nextModel = picked.modelId;
    }

    // If gateway is running and has key (or can reuse the existing gateway key
    // already stored for this port), quick-apply via gateway; otherwise open
    // the full dialog prefilled with the selected model so the user can paste
    // a named gateway key or supply direct credentials.
    final canGateway = _canQuickGateway(status);
    if (!canGateway) {
      if (!picked.isCustom && slotKey == null) {
        await _openCliConfigureDialog(
          status,
          overrideModel: nextModel,
          overrideSlots: nextSlots,
        );
        return;
      }
      await _openCliConfigureDialog(
        status,
        overrideModel: nextModel,
        overrideSlots: nextSlots,
      );
      return;
    }
    await _previewAndConfirmCliRequest(
      AiClientApplyRequest(
        client: status.client,
        mode: AiClientMode.gateway,
        model: nextModel,
        reasoningEffort: status.reasoningEffort,
        slotModels: nextSlots,
        gatewayRunning: running,
        gatewayProtocol: _runningProtocol,
        gatewayPort: _runningPort,
        gatewayAccessKey: _key,
      ),
      title: '${status.client.displayName} · $nextModel',
      selection: slotKey == null && !picked.isCustom ? picked : null,
    );
  }

  bool _canQuickGateway(AiClientStatus status) =>
      running &&
      status.client.supportsGatewayProtocol(_runningProtocol) &&
      ((_key != null && _key!.isNotEmpty) ||
          (status.detectedMode == AiClientDetectedMode.gateway &&
              status.dependsOnGateway(_runningPort)));

  Future<void> _quickChangeEffort(AiClientStatus status, String effort) async {
    if (!_canQuickGateway(status)) {
      await _openCliConfigureDialog(status, overrideEffort: effort);
      return;
    }
    await _previewAndConfirmCliRequest(
      AiClientApplyRequest(
        client: status.client,
        mode: AiClientMode.gateway,
        model: status.activeModel.isNotEmpty
            ? status.activeModel
            : (_status['model'] as String? ?? ''),
        reasoningEffort: effort,
        slotModels: status.slotModels,
        gatewayRunning: running,
        gatewayProtocol: _runningProtocol,
        gatewayPort: _runningPort,
        gatewayAccessKey: _key,
      ),
      title: '${status.client.displayName} · ${strings.aiCliEffort}',
    );
  }

  Future<void> _quickToggleGateway(
    AiClientStatus status,
    bool enableGateway,
  ) async {
    if (!enableGateway) {
      await _previewAndConfirmCliRequest(
        AiClientApplyRequest(
          client: status.client,
          mode: AiClientMode.official,
        ),
        title: '${status.client.displayName} · ${strings.aiCliQuickOfficial}',
      );
      return;
    }
    if (!_canQuickGateway(status)) {
      await _openCliConfigureDialog(status);
      return;
    }
    await _previewAndConfirmCliRequest(
      AiClientApplyRequest(
        client: status.client,
        mode: AiClientMode.gateway,
        model: status.activeModel.isNotEmpty
            ? status.activeModel
            : (_status['model'] as String? ?? ''),
        reasoningEffort: status.reasoningEffort,
        slotModels: status.slotModels,
        gatewayRunning: running,
        gatewayProtocol: _runningProtocol,
        gatewayPort: _runningPort,
        gatewayAccessKey: _key,
      ),
      title: '${status.client.displayName} · ${strings.aiCliModeGateway}',
    );
  }

  Widget _cliStatusCard(AiClientStatus status, AckwrapTokens t) {
    final dependent = status.dependsOnGateway(_runningPort);
    final modeLabel = _cliModeLabel(status.detectedMode);
    final isGateway = status.detectedMode == AiClientDetectedMode.gateway;
    final supportsEffort =
        status.client == AiCliClient.codex ||
        status.client == AiCliClient.claudeCode;
    final binding = _bindingFor(status.client);
    final boundModel = binding?['model'] as String? ?? '';
    final boundLabel = binding == null
        ? strings.aiBindingFollowGlobal
        : [
            _name(binding['source'] as String? ?? ''),
            if (boundModel.isNotEmpty) boundModel,
          ].join(' / ');
    final caption = Theme.of(context).textTheme.bodySmall
        ?.copyWith(color: t.secondary);
    final gatewayToggle = MergeSemantics(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              strings.aiCliEnableGateway,
              style: caption?.copyWith(color: isGateway ? t.accent : null),
            ),
          ),
          _aiSwitch(
            context,
            key: ValueKey('ai-cli-switch-${status.client.id}'),
            value: isGateway,
            onChanged: _busy ? null : (v) => _quickToggleGateway(status, v),
          ),
        ],
      ),
    );
    final identity = Wrap(
      spacing: 10,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 8,
          children: [
            Icon(Icons.terminal_rounded, size: 19, color: t.secondary),
            Flexible(
              child: Text(
                status.client.displayName,
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
          ],
        ),
        _tag(context, modeLabel, active: dependent),
        Text(switch (status.client.protocol) {
          'openai' => strings.aiOpen,
          'anthropic' => 'Anthropic',
          'gemini' => strings.aiGemini,
          _ => status.client.protocol,
        }, style: caption),
        if (status.version.isNotEmpty) Text(status.version, style: caption),
        if (status.hasOfficialOAuth)
          Text(
            strings.aiCliOAuthDetected,
            style: caption?.copyWith(color: t.success),
          ),
      ],
    );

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
          LayoutBuilder(
            builder: (context, box) => box.maxWidth < 540
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [identity, gatewayToggle],
                  )
                : Row(
                    spacing: 16,
                    children: [
                      Expanded(child: identity),
                      gatewayToggle,
                    ],
                  ),
          ),
          if (status.configPath.isNotEmpty)
            Tooltip(
              message: status.configPath,
              child: Text(
                status.configPath,
                style: caption,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          if (status.executablePath.isNotEmpty)
            SelectableText(status.executablePath, style: caption),
          if (status.activeBaseUrl.isNotEmpty)
            Text(status.activeBaseUrl, style: caption),
          LayoutBuilder(
            builder: (context, box) {
              final width = box.maxWidth;
              const gap = 12.0;
              const effortWidth = 160.0;
              final stack = width < 390;
              final modelWidth = stack
                  ? width
                  : (width - (supportsEffort ? effortWidth + gap : 0)).clamp(
                      0.0,
                      320.0,
                    );
              final remaining = width - modelWidth - effortWidth - 2 * gap;
              final slotsWidth =
                  (remaining >= 3 * 150 + 2 * gap ? remaining : width).clamp(
                    0.0,
                    720.0,
                  );
              return Wrap(
                spacing: gap,
                runSpacing: gap,
                children: [
                  SizedBox(
                    width: modelWidth,
                    child: AckwrapField(
                      label: strings.aiModel,
                      child: AiModelPickerTrigger(
                        key: ValueKey('ai-cli-quick-model-${status.client.id}'),
                        compact: true,
                        label: status.activeModel,
                        placeholder: strings.aiPickerSelectModel,
                        enabled: !_busy,
                        onTap: () => _quickPickCliModel(status),
                      ),
                    ),
                  ),
                  if (supportsEffort)
                    SizedBox(
                      width: stack ? width : effortWidth,
                      child: _effortField(
                        key: ValueKey('ai-cli-effort-${status.client.id}'),
                        value: status.reasoningEffort.isEmpty
                            ? 'auto'
                            : status.reasoningEffort,
                        onChanged: _busy
                            ? null
                            : (v) => _quickChangeEffort(status, v),
                      ),
                    ),
                  if (status.client == AiCliClient.claudeCode)
                    SizedBox(
                      width: slotsWidth,
                      child: Semantics(
                        label: strings.aiCliClaudeSlots,
                        child: AckwrapFormColumns(
                          columns: 3,
                          minViewportWidth: 0,
                          minColumnWidth: 150,
                          children: [
                            for (final slot in const [
                              'opus',
                              'sonnet',
                              'haiku',
                            ])
                              AckwrapField(
                                label:
                                    '${slot[0].toUpperCase()}${slot.substring(1)}',
                                child: AiModelPickerTrigger(
                                  key: ValueKey('ai-cli-claude-slot-$slot'),
                                  compact: true,
                                  label: status.slotModels[slot] ?? '',
                                  placeholder: strings.aiPickerSelectModel,
                                  enabled: !_busy,
                                  onTap: () =>
                                      _quickPickCliModel(status, slotKey: slot),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
          if (_cliChecks[status.client] != null)
            Text(
              _cliChecks[status.client] == true
                  ? strings.aiDiskMatches
                  : strings.aiDiskMismatch,
            ),
          if (status.client == AiCliClient.antigravity)
            Text(
              strings.aiAgyLaunchHint,
              style: Theme.of(context).textTheme.bodySmall,
            )
          else if (_cliRestartNeeded.contains(status.client))
            Text(
              strings.aiCliRestartHint,
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: t.warning),
            ),
          if (status.hasLegacyConfig)
            Text(
              strings.aiCliLegacyNotice,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          const Divider(height: 1),
          OverflowBar(
            alignment: MainAxisAlignment.spaceBetween,
            overflowAlignment: OverflowBarAlignment.start,
            spacing: 16,
            overflowSpacing: 8,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    '${strings.aiBindingLabel} · $boundLabel',
                    style: caption,
                  ),
                  _aiAction(
                    key: ValueKey('ai-cli-bind-${status.client.id}'),
                    label: strings.aiBindingSet,
                    icon: Icons.link_rounded,
                    variant: AckwrapButtonVariant.ghost,
                    onPressed: _busy || providers.isEmpty
                        ? null
                        : () => _setClientBinding(status.client),
                  ),
                  if (binding != null)
                    _aiAction(
                      key: ValueKey('ai-cli-unbind-${status.client.id}'),
                      label: strings.aiBindingClear,
                      icon: Icons.link_off_rounded,
                      variant: AckwrapButtonVariant.ghost,
                      onPressed: _busy
                          ? null
                          : () => _clearClientBinding(status.client),
                    ),
                ],
              ),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  if (status.detectedMode == AiClientDetectedMode.gateway ||
                      status.detectedMode == AiClientDetectedMode.direct)
                    _aiAction(
                      key: ValueKey('ai-cli-official-${status.client.id}'),
                      label: strings.aiCliQuickOfficial,
                      icon: Icons.verified_user_outlined,
                      onPressed: _busy
                          ? null
                          : () => _quickToggleGateway(status, false),
                    ),
                  if (status.hasBackup)
                    _aiAction(
                      key: ValueKey('ai-cli-restore-${status.client.id}'),
                      label: strings.aiCliRestore,
                      icon: Icons.restore_rounded,
                      onPressed: _busy
                          ? null
                          : () => _restoreCli(status.client),
                    ),
                  if (status.client == AiCliClient.codex &&
                      status.hasLegacyConfig)
                    _aiAction(
                      key: ValueKey('ai-cli-clean-legacy-${status.client.id}'),
                      label: strings.aiCliCleanLegacy,
                      icon: Icons.cleaning_services_outlined,
                      onPressed: _busy ? null : _cleanLegacyCodex,
                    ),
                  _aiAction(
                    key: ValueKey('ai-cli-folder-${status.client.id}'),
                    label: strings.aiCliOpenFolder,
                    icon: Icons.folder_open_outlined,
                    onPressed: _busy || status.configPath.isEmpty
                        ? null
                        : () => _openCliFolder(status),
                  ),
                  _aiAction(
                    key: ValueKey('ai-cli-guide-${status.client.id}'),
                    label: strings.aiCliGuide,
                    icon: Icons.help_outline_rounded,
                    onPressed: _busy
                        ? null
                        : () => _showCliGuide(status.client),
                  ),
                  _aiAction(
                    key: ValueKey('ai-cli-config-${status.client.id}'),
                    label: strings.aiCliConfigure,
                    icon: Icons.tune_rounded,
                    variant: AckwrapButtonVariant.primary,
                    onPressed: _busy
                        ? null
                        : () => _openCliConfigureDialog(status),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _openCliConfigureDialog(
    AiClientStatus status, {
    String? overrideModel,
    String? overrideEffort,
    Map<String, String>? overrideSlots,
  }) async {
    final instance = _status['instance'];
    final matchingGateway =
        running && status.client.supportsGatewayProtocol(_runningProtocol);
    final initialMode = matchingGateway
        ? AiClientMode.gateway
        : status.detectedMode == AiClientDetectedMode.direct
        ? AiClientMode.direct
        : AiClientMode.official;
    final applied = await _showAiDialog<AiClientApplyPlan>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _CliConfigureDialog(
        unchangedBinding: _unchangedBinding(status.client),
        gatewayInstance: instance as String?,
        integrator: _integrator,
        status: status,
        bind: (picked) => _bindSelection(status.client, picked, instance),
        verify: () => _verifyGateway(instance),
        onRecent: _recordRecentModel,
        initialMode: initialMode,
        gatewayRunning: running,
        gatewayProtocol: _runningProtocol,
        gatewayPort: _runningPort,
        gatewayAccessKey: _key,
        activeModel: overrideModel ?? (_status['model'] as String? ?? ''),
        initialEffort: overrideEffort ?? status.reasoningEffort,
        initialSlots: overrideSlots ?? status.slotModels,
        providers: providers,
        routes: routes,
        providerTests: _providerTests,
        favorites: _favoriteModels,
        recentKeys: _recentModels,
        onToggleFavorite: _toggleFavoriteModel,
      ),
    );
    if (mounted && applied != null) {
      if (applied.hasChanges) {
        _updateState(() => _cliRestartNeeded.add(status.client));
      }
      await _refreshCliStatuses();
      if (mounted) {
        AckwrapToastHost.show(
          context,
          applied.hasChanges ? strings.aiCliApplied : strings.aiBindingSaved,
        );
      }
    }
  }

  Future<void> _cleanLegacyCodex() async {
    try {
      final plan = await _integrator.previewLegacyCodexCleanup();
      if (!mounted) return;
      final applied = await _showAiDialog<bool>(
        context: context,
        builder: (_) => _CliPreviewConfirmDialog(
          integrator: _integrator,
          title:
              '${strings.aiCliCleanLegacy} · ${AiCliClient.codex.displayName}',
          plans: [plan],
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
        final force = await _showAiDialog<bool>(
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

class _SaveProfileDialog extends StatefulWidget {
  const _SaveProfileDialog();

  @override
  State<_SaveProfileDialog> createState() => _SaveProfileDialogState();
}

class _SaveProfileDialogState extends State<_SaveProfileDialog> {
  final _name = TextEditingController();
  final _desc = TextEditingController();
  bool _invalid = false;

  @override
  void dispose() {
    _name.dispose();
    _desc.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(strings.aiProfileSave),
    content: SizedBox(
      width: 440,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          if (_invalid) AckwrapNotice(message: strings.aiRequired, isError: true),
          advancedTextField(
            strings.aiName,
            _name,
            key: const ValueKey('ai-profile-name-input'),
            hint: strings.aiProfileNameHint,
            enabled: true,
          ),
          advancedTextField(strings.aiProfileDesc, _desc, enabled: true),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(strings.aiCancel),
      ),
      FilledButton(
        key: const ValueKey('ai-profile-save-submit'),
        onPressed: () {
          final n = _name.text.trim();
          if (n.isEmpty) {
            setState(() => _invalid = true);
            return;
          }
          Navigator.pop(context, (name: n, desc: _desc.text.trim()));
        },
        child: Text(strings.aiSave),
      ),
    ],
  );
}

class _CliConfigureDialog extends StatefulWidget {
  final String unchangedBinding;
  final String? gatewayInstance;
  const _CliConfigureDialog({
    required this.unchangedBinding,
    required this.gatewayInstance,
    required this.integrator,
    required this.status,
    required this.initialMode,
    required this.bind,
    required this.verify,
    required this.onRecent,
    required this.gatewayRunning,
    required this.gatewayProtocol,
    required this.gatewayPort,
    required this.gatewayAccessKey,
    required this.activeModel,
    this.initialEffort = '',
    this.initialSlots = const {},
    this.providers = const [],
    this.routes = const [],
    this.providerTests = const {},
    this.favorites = const {},
    this.recentKeys = const [],
    this.onToggleFavorite,
  });

  final AiClientIntegrator integrator;
  final AiClientStatus status;
  final AiClientMode initialMode;
  final Future<void> Function(AiModelSelection) bind;
  final Future<void> Function() verify;
  final ValueChanged<String> onRecent;
  final bool gatewayRunning;
  final String gatewayProtocol;
  final int? gatewayPort;
  final String? gatewayAccessKey;
  final String activeModel;
  final String initialEffort;
  final Map<String, String> initialSlots;
  final List<_Row> providers;
  final List<_Row> routes;
  final Map<String, _Row> providerTests;
  final Set<String> favorites;
  final List<String> recentKeys;
  final ValueChanged<String>? onToggleFavorite;

  @override
  State<_CliConfigureDialog> createState() => _CliConfigureDialogState();
}

class _CliConfigureDialogState extends State<_CliConfigureDialog> {
  AiModelSelection? _selected;
  late AiClientMode _mode = widget.initialMode;
  late final _baseUrl = TextEditingController(
    text: widget.status.detectedMode == AiClientDetectedMode.direct
        ? widget.status.activeBaseUrl
        : '',
  );
  final _apiKey = TextEditingController();
  final _gatewayKey = TextEditingController();
  late final _model = TextEditingController(
    text: widget.activeModel.isNotEmpty
        ? widget.activeModel
        : widget.status.activeModel,
  );
  late String _effort = _effortOptions.contains(widget.initialEffort)
      ? widget.initialEffort
      : 'auto';
  late final Map<String, String> _slots = Map<String, String>.from(
    widget.initialSlots,
  );
  AiClientApplyPlan? _plan;
  String? _error;
  bool _busy = false;

  void _invalidatePreview() {
    final changedSelection =
        _selected != null && _selected!.modelId != _model.text;
    if (changedSelection || _plan != null || _error != null) {
      setState(() {
        if (changedSelection) _selected = null;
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
    _gatewayKey.addListener(_invalidatePreview);
    _model.addListener(_invalidatePreview);
  }

  @override
  void dispose() {
    _baseUrl.removeListener(_invalidatePreview);
    _apiKey.removeListener(_invalidatePreview);
    _gatewayKey.removeListener(_invalidatePreview);
    _model.removeListener(_invalidatePreview);
    _baseUrl.dispose();
    _apiKey.dispose();
    _gatewayKey.dispose();
    _model.dispose();
    super.dispose();
  }

  bool get _canReuseExistingGatewayKey =>
      widget.gatewayRunning &&
      widget.status.detectedMode == AiClientDetectedMode.gateway &&
      widget.status.dependsOnGateway(widget.gatewayPort);

  Future<void> _generatePreview() async {
    setState(() {
      _busy = true;
      _error = null;
      _plan = null;
    });
    try {
      final effectiveGatewayKey = _gatewayKey.text.trim().isNotEmpty
          ? _gatewayKey.text.trim()
          : widget.gatewayAccessKey;
      final plan = await widget.integrator.preview(
        AiClientApplyRequest(
          client: widget.status.client,
          mode: _mode,
          baseUrl: _baseUrl.text,
          apiKey: _apiKey.text,
          model: _model.text,
          reasoningEffort: _effort == 'auto' ? '' : _effort,
          slotModels: _slots,
          gatewayRunning: widget.gatewayRunning,
          gatewayProtocol: widget.gatewayProtocol,
          gatewayPort: widget.gatewayPort,
          gatewayAccessKey: effectiveGatewayKey,
        ),
      );
      if (mounted) setState(() => _plan = plan);
    } catch (e) {
      if (mounted) setState(() => _error = advancedToolError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  bool get _updatesBinding =>
      _mode == AiClientMode.gateway &&
      _selected != null &&
      !_selected!.isCustom;

  Future<void> _applyPlan() async {
    final plan = _plan;
    if (plan == null || !plan.canApply || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (_mode == AiClientMode.gateway) await widget.verify();
      if (!mounted) return;
      final selection = _selected;
      await widget.integrator.applyTogether(
        [plan],
        gatewayInstance: widget.gatewayInstance,
        commitWorkspace: _updatesBinding ? () => widget.bind(selection!) : null,
      );
      if (mounted) Navigator.pop(context, plan);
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
      title: Text(
        '${strings.aiCliConfigure} · ${widget.status.client.displayName}',
      ),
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
                            _selected = null;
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
                    AiCliClient.codex ||
                    AiCliClient.openCode ||
                    AiCliClient.cursorCli ||
                    AiCliClient.copilotCli => 'https://api.openai.com/v1',
                    AiCliClient.claudeCode ||
                    AiCliClient.claudeDesktop => 'https://api.anthropic.com',
                    AiCliClient.antigravity =>
                      'https://generativelanguage.googleapis.com',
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
              if (_mode == AiClientMode.gateway &&
                  (widget.gatewayAccessKey == null ||
                      widget.gatewayAccessKey!.trim().isEmpty)) ...[
                if (_canReuseExistingGatewayKey)
                  Text(
                    strings.aiCliGatewayKeyReused,
                    key: const ValueKey('ai-cli-gateway-key-reused'),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                advancedTextField(
                  strings.aiCliGatewayKeyOptional,
                  _gatewayKey,
                  key: const ValueKey('ai-cli-gateway-key-input'),
                  enabled: !_busy,
                  secret: true,
                ),
              ],
              if (_mode != AiClientMode.official) ...[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Expanded(
                      child: advancedTextField(
                        strings.aiCliModelOptional,
                        _model,
                        enabled: !_busy,
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton(
                      tooltip: strings.aiPickerTitle,
                      onPressed: _busy
                          ? null
                          : () async {
                              final picked = await showAiModelPicker(
                                context,
                                providers: widget.providers,
                                routes: widget.routes,
                                providerTests: widget.providerTests,
                                favorites: widget.favorites,
                                recentKeys: widget.recentKeys,
                                onToggleFavorite: widget.onToggleFavorite,
                                allowRoutes: _mode == AiClientMode.gateway,
                                initialValue:
                                    _selected?.uniqueKey ?? _model.text.trim(),
                              );
                              if (picked != null && mounted) {
                                if (!picked.isCustom) {
                                  widget.onRecent(picked.uniqueKey);
                                }
                                _model.text = picked.modelId;
                                setState(() {
                                  _selected = picked;
                                  _plan = null;
                                });
                              }
                            },
                      icon: const Icon(Icons.search_rounded),
                    ),
                  ],
                ),
                if (widget.status.client == AiCliClient.codex ||
                    widget.status.client == AiCliClient.claudeCode)
                  _effortField(
                    value: _effort,
                    onChanged: _busy
                        ? null
                        : (v) => setState(() {
                            _effort = v;
                            _plan = null;
                          }),
                  ),
                if (widget.status.client == AiCliClient.claudeCode)
                  AckwrapFormColumns(
                    columns: 3,
                    minViewportWidth: 0,
                    minColumnWidth: 140,
                    children: [
                      for (final slot in const ['opus', 'sonnet', 'haiku'])
                        AckwrapField(
                          label:
                              '${slot[0].toUpperCase()}${slot.substring(1)}',
                          child: AiModelPickerTrigger(
                            key: ValueKey('ai-cli-dialog-slot-$slot'),
                            compact: true,
                            label: _slots[slot] ?? '',
                            placeholder: strings.aiPickerSelectModel,
                            enabled: !_busy,
                            onTap: () async {
                              final picked = await showAiModelPicker(
                                context,
                                providers: widget.providers,
                                routes: widget.routes,
                                providerTests: widget.providerTests,
                                favorites: widget.favorites,
                                recentKeys: widget.recentKeys,
                                onToggleFavorite: widget.onToggleFavorite,
                                allowRoutes: false,
                                initialValue: _slots[slot],
                                title:
                                    '${widget.status.client.displayName} · ${slot.toUpperCase()}',
                              );
                              if (picked != null && mounted) {
                                if (!picked.isCustom) {
                                  widget.onRecent(picked.uniqueKey);
                                }
                                setState(() {
                                  _slots[slot] = picked.modelId;
                                  _plan = null;
                                });
                              }
                            },
                          ),
                        ),
                    ],
                  ),
              ],
              if (_error != null)
                AckwrapNotice(message: _error!, isError: true),
              if (_mode == AiClientMode.gateway)
                Text(
                  _updatesBinding
                      ? '${strings.aiBindingWrite} → ${_selected!.displayLabel}'
                      : widget.unchangedBinding,
                ),
              if (plan != null) _CliPlanPreviewBody(plan: plan),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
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
            onPressed: _busy || (!plan.hasChanges && !_updatesBinding)
                ? null
                : _applyPlan,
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
    required this.plans,
    this.gatewayInstance,
    this.commitWorkspace,
    this.verify,
    this.summary,
  });

  final AiClientIntegrator integrator;
  final String title;
  final List<AiClientApplyPlan> plans;
  final String? gatewayInstance;
  final String? summary;
  final Future<void> Function()? commitWorkspace, verify;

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
      await widget.verify?.call();
      if (!mounted) return;
      await widget.integrator.applyTogether(
        widget.plans,
        gatewayInstance: widget.gatewayInstance,
        commitWorkspace: widget.commitWorkspace,
      );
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
            if (widget.summary != null) Text(widget.summary!),
            for (final plan in widget.plans) ...[
              Text(plan.client.displayName),
              _CliPlanPreviewBody(plan: plan),
            ],
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: _busy ? null : () => Navigator.pop(context, false),
        child: Text(strings.aiCancel),
      ),
      if (widget.plans.every((p) => p.canApply) &&
          (widget.commitWorkspace != null ||
              widget.plans.any((p) => p.hasChanges)))
        FilledButton(
          key: const ValueKey('ai-cli-quick-apply-btn'),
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
        if (plan.targetModel.isNotEmpty)
          Text('${strings.aiModel} · ${plan.targetModel}'),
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
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(fontFamily: 'monospace'),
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
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(fontFamily: 'monospace'),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
