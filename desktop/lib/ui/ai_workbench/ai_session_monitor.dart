part of 'ai_workbench_page.dart';

extension _SessionMonitoring on _AiWorkbenchPageState {
  SessionMonitor _createMonitor() => SessionMonitor(
    changed: () {
      if (mounted) _updateState(() {});
    },
    refresh: () {
      if (!mounted || !_localSessionsEnabled || _localServer || _localBusy) {
        return false;
      }
      unawaited(_scanRecords(background: true));
      return true;
    },
    alert: (count) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text('${strings.aiMonitorHigh} · $count'),
          action: SnackBarAction(
            label: strings.aiSessionMonitor,
            onPressed: () {
              if (mounted) _go(_Tab.monitor);
            },
          ),
        ),
      );
    },
  );

  void _syncMonitor({required bool fresh}) {
    if (!_localSessionsEnabled ||
        _localServer ||
        !_localReportReady ||
        !_localPrefsReady) {
      _monitor.reset();
      _monitorClient = null;
      return;
    }
    final options = _localPrefs.monitor;
    var client = _monitorClient;
    if (client == null ||
        client.integrator != _nativeIntegrator ||
        client.codexPort != options.codexPort ||
        client.openCodePort != options.openCodePort) {
      client = _monitorClient = NativeCompaction(
        integrator: _nativeIntegrator,
        codexPort: options.codexPort,
        openCodePort: options.openCodePort,
      );
    }
    _monitor.update(
      insights: _insights,
      options: options,
      client: client,
      fresh: fresh,
      home: _nativeIntegrator.resolveHomeDirectory(),
    );
  }

  int get _monitorWarnings =>
      _insights.findings.values.where(_monitor.warning).length;

  Widget _monitorCard() {
    if (!_localSessionsEnabled) return _overviewLocalAgentsCard();
    if (_localServer) return const SizedBox.shrink();
    final options = _localPrefs.monitor;
    final entries = _insights.findings.values
        .where(SessionMonitor.visible)
        .map((f) => _monitor.read(f.item))
        .toList();
    int score(ContextReading r) => switch (_monitorOrder) {
      MonitorOrder.pressure => r.percent ?? -1,
      MonitorOrder.recent => r.item.updatedAtMs,
      MonitorOrder.growth => r.growth,
      MonitorOrder.tokens => r.used,
    };
    entries.sort((a, b) {
      final order = score(b).compareTo(score(a));
      return order != 0
          ? order
          : b.item.updatedAtMs.compareTo(a.item.updatedAtMs);
    });
    return AdvancedToolSection(
      key: const ValueKey('ai-session-monitor'),
      title: strings.aiSessionMonitor,
      description: strings.aiMonitorHint,
      actions: [
        _aiAction(
          key: const ValueKey('ai-monitor-settings'),
          label: strings.aiMonitorSettings,
          icon: Icons.tune_rounded,
          onPressed: _localBusy || !_localPrefsReady ? null : _editMonitor,
        ),
        _aiAction(
          label: strings.aiLocalSessionsScan,
          icon: Icons.refresh_rounded,
          onPressed: _localBusy ? null : _refreshLocalSessions,
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          Wrap(
            spacing: 12,
            runSpacing: 6,
            children: [
              Text(
                '${strings.aiMonitorHigh} · $_monitorWarnings',
                style: Theme.of(context).textTheme.titleSmall,
              ),
              Text(
                '${strings.aiMonitorEnabled} · ${options.enabled ? strings.enabled : strings.aiDisabled}',
              ),
              if (options.enabled && options.autoClients.isNotEmpty)
                Text(
                  '${strings.aiMonitorAuto} · ${options.autoClients.map(_sessionClientLabel).join(" / ")} ≥ ${options.automatic}%',
                ),
            ],
          ),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final order in MonitorOrder.values)
                AckwrapChoice(
                  key: ValueKey('ai-monitor-order-${order.name}'),
                  label: switch (order) {
                    MonitorOrder.pressure => strings.aiMonitorPressure,
                    MonitorOrder.recent => strings.aiLocalLatest,
                    MonitorOrder.growth => strings.aiMonitorGrowth,
                    MonitorOrder.tokens => strings.aiLocalRuleInput,
                  },
                  selected: _monitorOrder == order,
                  onPressed: () => _updateState(() {
                    _monitorOrder = order;
                    _monitorLimit = 20;
                  }),
                ),
            ],
          ),
          if (entries.isEmpty) Text(strings.aiLocalSessionsEmpty),
          if (entries.isNotEmpty)
            AdvancedToolGrid(
              children: [
                for (final r in entries.take(_monitorLimit))
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 10,
                    children: [const Divider(height: 1), _monitorRow(r)],
                  ),
              ],
            ),
          if (entries.length > _monitorLimit)
            Align(
              alignment: Alignment.centerLeft,
              child: _aiAction(
                label: strings.aiLocalMore,
                icon: Icons.expand_more_rounded,
                onPressed: () => _updateState(() => _monitorLimit += 20),
              ),
            ),
        ],
      ),
    );
  }

  Widget _monitorRow(ContextReading r) {
    final e = r.item;
    final t = AckwrapTokens.of(context);
    final options = _localPrefs.monitor;
    final attempt = _monitor.attempts[e.identity];
    final supported = NativeCompaction.supports(e);
    final pct = r.percent;
    final evidence = [
      if (e.partial) strings.aiLocalPartial,
      if (r.awaitingSample)
        strings.aiMonitorWaiting
      else if (r.used > 0 || r.native != null) ...[
        if (r.native != null)
          strings.aiMonitorNative
        else
          strings.aiLocalContext,
        if (pct != null) ...[
          '${_count(r.used)} / ${_count(r.limit)} Token',
          if (r.estimatedLimit) strings.aiMonitorEstimate,
          '${strings.aiMonitorRemaining} ${_count(r.remaining)}',
        ] else
          '${_count(r.used)} Token / —',
      ] else if (e.compactions > 0)
        strings.aiMonitorWaiting
      else
        strings.aiLocalUnknown,
      if (r.growth > 0) '${strings.aiMonitorGrowth} +${_count(r.growth)}',
      if (r.callsLeft != null) '${strings.aiMonitorForecast} ${r.callsLeft}',
      if (e.compactions > 0) '${strings.aiLocalCompactions} ${e.compactions}',
    ];
    return Column(
      key: ValueKey('ai-monitor-${e.client}-${e.sessionId}'),
      spacing: 6,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                e.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
            if (pct != null) ...[
              const SizedBox(width: 8),
              Text(
                '$pct%',
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: pct >= options.warning ? t.buttonPrimary : null,
                ),
              ),
            ],
          ],
        ),
        Text(
          [
            _sessionClientLabel(e.client),
            if (e.projectName.isNotEmpty) e.projectName,
            if (e.model.isNotEmpty) e.model,
            if (e.updatedAtMs > 0) _localStamp(e.updatedAtMs),
          ].join(' · '),
          style: Theme.of(context).textTheme.bodySmall,
        ),
        if (pct != null)
          LinearProgressIndicator(
            value: (r.used / r.limit).clamp(0.0, 1.0),
            color: pct >= options.warning ? t.buttonPrimary : t.secondary,
            borderRadius: BorderRadius.circular(3),
          ),
        Text(evidence.join(' · ')),
        if (attempt != null)
          Text(
            _attemptText(attempt),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _aiAction(
              label: strings.aiLocalSessionPreview,
              icon: Icons.visibility_outlined,
              onPressed: _localBusy ? null : () => _showLocalSessionPreview(e),
            ),
            if (!supported)
              Text(strings.aiMonitorUseClient)
            else if (!r.awaitingSample && (r.used > 0 || e.compactions == 0))
              _aiAction(
                key: ValueKey('ai-compact-${e.sessionId}'),
                label: strings.aiMonitorCompact,
                icon: Icons.compress_rounded,
                onPressed:
                    _localBusy ||
                        !_localPrefsReady ||
                        attempt?.working == true ||
                        (attempt?.state == CompactState.completed &&
                            e.updatedAtMs <= attempt!.before.item.updatedAtMs)
                    ? null
                    : () => _monitor.compact(e),
              ),
            if (pct != null &&
                pct >= _localPrefs.policy.contextPercent &&
                !e.partial)
              Text(
                strings.aiLocalCompress,
                style: TextStyle(color: t.buttonPrimary),
              ),
          ],
        ),
      ],
    );
  }

  String _attemptText(CompactAttempt a) {
    final status = switch (a.state) {
      CompactState.checking => strings.aiMonitorChecking,
      CompactState.waiting => strings.aiMonitorWaitIdle,
      CompactState.busy => strings.aiMonitorBusy,
      CompactState.unavailable => switch (a.before.item.client) {
        'codex' => strings.aiMonitorCodexUnavailable,
        'opencode' => strings.aiMonitorOpenCodeUnavailable,
        _ => strings.aiMonitorUnavailable,
      },
      CompactState.authorizationRequired => strings.aiMonitorAuthRequired,
      CompactState.mismatch => strings.aiMonitorMismatch,
      CompactState.pending => strings.aiMonitorPending,
      CompactState.completed => strings.aiMonitorCompleted,
      CompactState.failed => strings.aiMonitorFailed,
      CompactState.timedOut => strings.aiMonitorTimeout,
    };
    final after = a.after;
    final before = a.before.used;
    if (after == null || before == 0) return status;
    return [
      status,
      '${_count(before)} → ${_count(after)} Token',
      if (after < before)
        '${strings.aiMonitorReleased} ${_count(before - after)} Token',
    ].join(' · ');
  }

  Future<void> _editMonitor() async {
    final values = _localPrefs.monitor.toJson();
    final auto = _localPrefs.monitor.autoClients.toSet();
    final next = await _showAiDialog<MonitorOptions>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (context, update) {
          final enabled = values['enabled'] == true;
          Widget choices(String label, String id, List<int> choices) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 6,
            children: [
              Text(label),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final n in choices)
                    AckwrapChoice(
                      label: '$n',
                      selected: values[id] == n,
                      onPressed: () => update(() => values[id] = n),
                    ),
                ],
              ),
            ],
          );
          Widget port(String label, String key) => TextFormField(
            key: ValueKey('ai-monitor-$key'),
            initialValue: values[key] == 0 ? '' : '${values[key]}',
            decoration: InputDecoration(
              labelText: '$label ${strings.aiMonitorPort}',
              errorText: values[key] == -1
                  ? strings.aiMonitorInvalidPort
                  : null,
            ),
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            onChanged: (s) => update(() {
              final n = int.tryParse(s) ?? 0;
              values[key] = s.isEmpty
                  ? 0
                  : n > 0 && n <= 65535
                  ? n
                  : -1;
            }),
          );
          return AlertDialog(
            title: Text(strings.aiMonitorSettings),
            scrollable: true,
            content: SizedBox(
              width: 430,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 12,
                children: [
                  _aiSwitch(
                    context,
                    key: const ValueKey('ai-monitor-toggle'),
                    title: Text(strings.aiMonitorEnabled),
                    value: enabled,
                    onChanged: (v) => update(() => values['enabled'] = v),
                  ),
                  choices(strings.aiMonitorWarning, 'warning', [60, 70, 80]),
                  if (enabled) ...[
                    Text(
                      strings.aiMonitorAuto,
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    Text(strings.aiMonitorAutoHint),
                    for (final agent in ['codex', 'opencode'])
                      _aiSwitch(
                        context,
                        key: ValueKey('ai-monitor-auto-$agent'),
                        title: Text(_sessionClientLabel(agent)),
                        value: auto.contains(agent),
                        onChanged: (v) => update(() {
                          if (v) {
                            auto.add(agent);
                          } else {
                            auto.remove(agent);
                          }
                        }),
                      ),
                    if (auto.isNotEmpty) ...[
                      choices(strings.aiMonitorThreshold, 'automatic', [
                        85,
                        90,
                        95,
                      ]),
                      choices(strings.aiMonitorCooldown, 'cooldown', [
                        5,
                        15,
                        30,
                        60,
                      ]),
                    ],
                  ],
                  ExpansionTile(
                    key: const ValueKey('ai-monitor-advanced'),
                    tilePadding: EdgeInsets.zero,
                    maintainState: true,
                    title: Text(strings.aiMonitorAdvanced),
                    subtitle: Text(
                      values['codexPort'] == 0 && values['openCodePort'] == 0
                          ? strings.aiMonitorDiscovery
                          : strings.aiMonitorOverride,
                    ),
                    children: [
                      Text(strings.aiMonitorPortHint),
                      const SizedBox(height: 12),
                      port('Codex App Server', 'codexPort'),
                      const SizedBox(height: 12),
                      port('OpenCode', 'openCodePort'),
                    ],
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog),
                child: Text(strings.aiCancel),
              ),
              FilledButton(
                key: const ValueKey('ai-monitor-save'),
                onPressed: values.containsValue(-1)
                    ? null
                    : () {
                        if (!enabled) auto.clear();
                        values['autoClients'] = auto.toList();
                        Navigator.pop(dialog, MonitorOptions.fromJson(values));
                      },
                child: Text(strings.aiSave),
              ),
            ],
          );
        },
      ),
    );
    if (next == null || !mounted || !_localSessionsEnabled || _localServer) {
      return;
    }
    await _saveLocalPreferences(
      LocalPreferences(
        policy: _localPrefs.policy,
        marks: _localPrefs.marks,
        monitor: next,
      ),
    );
    if (mounted && _localPrefs.monitor == next && next.enabled) {
      _refreshLocalSessions();
    }
  }
}
