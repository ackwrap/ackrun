part of 'ai_workbench_page.dart';

String _localViewName(LocalView v) => switch (v) {
  LocalView.all => strings.aiLocalAll,
  LocalView.unarchived => strings.aiLocalActive,
  LocalView.attention => strings.aiLocalPending,
  LocalView.archived => strings.aiLocalArchived,
  LocalView.snoozed => strings.aiLocalSnoozed,
};

String _signalName(LocalSignal s) => switch (s) {
  LocalSignal.context => strings.aiLocalCompress,
  LocalSignal.growth => strings.aiLocalGrowing,
  LocalSignal.largeInput => strings.aiLocalLargeInput,
  LocalSignal.tools => strings.aiLocalTools,
  LocalSignal.cache => strings.aiLocalCache,
  LocalSignal.empty => strings.aiLocalEmpty,
  LocalSignal.duplicate => strings.aiLocalDuplicate,
  LocalSignal.largeFile => strings.aiLocalLargeFile,
  LocalSignal.idle => strings.aiLocalIdle,
};

String _signalHelp(LocalSignal s) => switch (s) {
  LocalSignal.context => strings.aiLocalCompressHelp,
  LocalSignal.growth || LocalSignal.largeInput => strings.aiLocalGrowingHelp,
  LocalSignal.tools => strings.aiLocalToolsHelp,
  LocalSignal.cache => strings.aiLocalCacheHelp,
  LocalSignal.empty => strings.aiLocalEmptyHelp,
  LocalSignal.duplicate => strings.aiLocalDuplicateHelp,
  LocalSignal.largeFile => strings.aiLocalLargeFileHelp,
  LocalSignal.idle => strings.aiLocalIdleHelp,
};

String _signalEvidence(LocalFinding f, LocalSignal s, LocalPolicy p) {
  final e = f.item;
  final limit = strings.aiLocalThreshold;
  return switch (s) {
    LocalSignal.context =>
      '${_count(e.lastInput)} / ${_count(e.contextWindow)} Token · ${e.contextPercent}% · $limit ${p.contextPercent}%',
    LocalSignal.growth =>
      '${e.recentInputs.skip(e.recentInputs.length - 3).map(_count).join(" → ")} Token',
    LocalSignal.largeInput =>
      '${_count(e.lastInput)} Token · $limit ${_count(p.inputLimit)}',
    LocalSignal.tools =>
      '${strings.aiLocalSessionTools(e.repeatedTools)} · $limit ${p.toolLimit}',
    LocalSignal.cache =>
      '${localCacheRate(e)}% · ${strings.aiCacheRead} ${_count(e.cacheReadTokens)} Token',
    LocalSignal.empty =>
      '${strings.aiLocalSessionTurns(e.turns)} · ${localSize(e.fileBytes)}',
    LocalSignal.duplicate => '${e.projectName} · ${_localStamp(e.updatedAtMs)}',
    LocalSignal.largeFile =>
      '${localSize(e.fileBytes)} · $limit ${p.largeMiB} MiB',
    LocalSignal.idle =>
      '${strings.aiLocalInactive} ${f.idleDays} ${strings.aiLocalDuration} · $limit ${p.idleDays} ${strings.aiLocalDuration}',
  };
}

int _usageBaseline(AiLocalUsageSummary summary) {
  final today = _date(DateTime.now());
  final days = summary.days.where(
    (d) => d.day.compareTo(today) < 0 && d.totalTokens > 0,
  );
  if (days.length < 3) return 0;
  return (days.fold(0, (n, d) => n + d.totalTokens) / days.length).round();
}

extension _AiLocalInsightsView on _AiWorkbenchPageState {
  Widget _serverScanButton() => _aiAction(
    key: const ValueKey('ai-local-service-source'),
    label: _localServer ? strings.aiLocalReturn : strings.aiLocalService,
    icon: _localServer ? Icons.computer_outlined : Icons.dns_outlined,
    onPressed: () => _toggleLocalSessions(true, server: !_localServer),
  );

  Widget _stopScanButton() => _aiAction(
    key: const ValueKey('ai-local-stop'),
    icon: Icons.stop_circle_outlined,
    label: strings.aiLocalStop,
    onPressed: () => _toggleLocalSessions(false),
  );

  List<Widget> _localNotices() => [
    if (_localServer)
      AckwrapNotice(message: strings.aiLocalServerHint)
    else if (_localSessionsEnabled && _localReport.program == null)
      AckwrapNotice(message: strings.aiLocalFallback),
    if (!_localServer && _localReportReady && _localReport.savedAt != null)
      Text(
        '${strings.aiLocalIndexTime} · ${_localStamp(_localReport.savedAt!)}',
        style: Theme.of(context).textTheme.bodySmall,
      ),
    if (_localError != null)
      AckwrapNotice(message: _localError!, isError: true),
    if (_localScanning) ...[
      const LinearProgressIndicator(),
      Text(strings.aiLocalScanBusy),
    ],
    if (_localSessionsEnabled &&
        (!_localReportReady ||
            (_tab != _Tab.overview && (_localServer || _localScanning))))
      Wrap(
        spacing: 8,
        runSpacing: 6,
        children: [
          if (!_localReportReady && !_localScanning)
            _aiAction(
              key: const ValueKey('ai-local-sessions-scan'),
              label: strings.aiLocalSessionsScan,
              icon: Icons.refresh_rounded,
              onPressed: _localBusy ? null : _refreshLocalSessions,
            ),
          if (_localServer || (available && _tab == _Tab.overview))
            _serverScanButton(),
          _stopScanButton(),
        ],
      ),
  ];

  Future<void> _saveLocalPreferences(LocalPreferences next) async {
    if (_localBusy || !_localPrefsReady) return;
    final stamp = _localGeneration;
    _updateState(() => _localSaving = true);
    final file = _localPreferenceFile;
    try {
      await next.write(file);
      if (!mounted ||
          stamp != _localGeneration ||
          !_localSessionsEnabled ||
          file?.path != _localPreferenceFile?.path) {
        return;
      }
      _updateState(() {
        _localPrefs = next;
        _insights = LocalInsights.analyze(_localSessionsItems, next);
        if (_localError == strings.aiLocalPrefFailed) _localError = null;
      });
      _syncMonitor(fresh: false);
    } catch (_) {
      if (mounted && stamp == _localGeneration) {
        _updateState(() => _localError = strings.aiLocalPrefFailed);
      }
    } finally {
      if (mounted) _updateState(() => _localSaving = false);
    }
  }

  List<Widget> _localMarkActions(
    BuildContext dialog,
    LocalFinding f,
    int stamp,
  ) {
    Widget button(String label, LocalView view) => TextButton(
      key: ValueKey('ai-local-mark-${view.name}'),
      onPressed: _localSaving || !_localPrefsReady
          ? null
          : () {
              Navigator.pop(dialog);
              if (stamp != _localGeneration || !_localSessionsEnabled) return;
              unawaited(
                _saveLocalPreferences(
                  _localPrefs.mark(f.item, view, DateTime.now()),
                ),
              );
            },
      child: Text(label),
    );
    return [
      if (f.view == LocalView.snoozed || f.view == LocalView.archived)
        button(strings.aiLocalRestore, LocalView.all),
      if (f.view == LocalView.attention)
        button(strings.aiLocalSnooze, LocalView.snoozed),
      if (f.view != LocalView.archived)
        button(strings.aiLocalArchive, LocalView.archived),
    ];
  }

  List<Widget> _localDetails(LocalFinding f) {
    final e = f.item;
    final clientID = e.client == 'claude-code' ? 'claude' : e.client;
    final status = !_localServer && _environment == 'native'
        ? _cliStatuses.where((s) => s.client.id == clientID).firstOrNull
        : null;
    return [
      if (status != null &&
          status.activeModel.isNotEmpty &&
          e.model.isNotEmpty &&
          status.activeModel != e.model)
        Text(
          '${strings.aiLocalRecorded} · ${e.model}\n${strings.aiLocalConfigured} · ${status.activeModel}',
        ),

      if (e.filePath.isNotEmpty)
        SelectableText(
          e.filePath,
          style: Theme.of(context).textTheme.bodySmall,
        ),
      Wrap(
        spacing: 12,
        runSpacing: 6,
        children: [
          if (e.updatedAtMs > 0) Text(_localStamp(e.updatedAtMs)),
          if (e.partial) Text(strings.aiLocalPartial),
          if (e.sharedStore)
            Text(strings.aiLocalShared)
          else if (e.fileBytes > 0)
            Text(localSize(e.fileBytes)),
          if (e.totalTokens == 0) Text(strings.aiUsageMissing),
          if (e.totalTokens > 0 && !e.costKnown) Text(strings.aiRateMissing),
          if (e.contextPercent != null)
            Text(
              '${strings.aiLocalContext} · ${_count(e.lastInput)} / ${_count(e.contextWindow)} · ${e.contextPercent}%',
            ),
          if (e.peakInput > 0)
            Text(
              '${strings.aiLocalPeak} · ${_count(e.peakInput)} Token${e.peakAtMs > 0 ? " · ${_localStamp(e.peakAtMs)}" : ""}',
            ),
          if (e.compactions > 0)
            Text('${strings.aiLocalCompactions} · ${e.compactions}'),
          if (e.reasoningTokens > 0)
            Text('${strings.aiLocalReasoning} · ${_count(e.reasoningTokens)}'),
        ],
      ),
      for (final signal in f.signals)
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 4,
          children: [
            Text(
              '${_signalName(signal)} · ${_signalEvidence(f, signal, _localPrefs.policy)}',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            Text(_signalHelp(signal)),
          ],
        ),
      if (!e.fromBackend)
        Text(
          strings.aiLocalIndexHelp,
          style: Theme.of(context).textTheme.bodySmall,
        ),
    ];
  }

  Widget _findingRow(
    LocalFinding f, {
    bool compact = false,
    LocalSignal? selected,
  }) {
    final item = f.item;
    final t = AckwrapTokens.of(context);
    final signal = selected ?? f.signals.first;
    return InkWell(
      key: ValueKey('ai-local-finding-${item.client}-${item.sessionId}'),
      borderRadius: BorderRadius.circular(t.radiusSmall),
      onTap: _localBusy ? null : () => _showLocalSessionPreview(item),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          border: Border.all(color: t.line),
          borderRadius: BorderRadius.circular(t.radiusSmall),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 6,
                children: [
                  Text(
                    item.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: t.accentWash,
                          borderRadius: BorderRadius.circular(t.radiusSmall),
                        ),
                        child: Text(
                          _signalName(signal),
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(color: t.accent),
                        ),
                      ),
                      Text(_signalEvidence(f, signal, _localPrefs.policy)),
                      Text(
                        _sessionClientLabel(item.client),
                        style: TextStyle(color: t.secondary),
                      ),
                      if (item.projectName.isNotEmpty)
                        Text(
                          item.projectName,
                          style: TextStyle(color: t.secondary),
                        ),
                      if (f.signals.length > 1)
                        Text(
                          '${strings.aiLocalInsights} × ${f.signals.length}',
                          style: TextStyle(color: t.tertiary),
                        ),
                    ],
                  ),
                  if (!compact)
                    Text(
                      _signalHelp(signal),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            const Icon(Icons.chevron_right_rounded, size: 18),
          ],
        ),
      ),
    );
  }

  Widget _localInsightsCard() {
    if (!_localSessionsEnabled) return _overviewLocalAgentsCard();
    final pending = _insights.pending;
    return AdvancedToolSection(
      key: const ValueKey('ai-local-insights'),
      title: '${strings.aiLocalInsights} · ${pending.length}',
      description: strings.aiLocalInsightsHint,
      actions: [
        _aiAction(
          label: strings.aiLocalRules,
          key: const ValueKey('ai-local-rules'),
          icon: Icons.tune_rounded,
          onPressed: _localBusy || !_localPrefsReady ? null : _editPolicy,
        ),
        _aiAction(
          label: strings.aiLocalOverviewSessions,
          icon: Icons.forum_outlined,
          onPressed: () => _go(_Tab.sessions),
        ),
        _aiAction(
          label: strings.aiLocalSessionsScan,
          icon: Icons.refresh_rounded,
          onPressed: _localBusy ? null : _refreshLocalSessions,
        ),
      ],
      child: pending.isEmpty
          ? Text(
              _localScanning
                  ? strings.aiLocalScanBusy
                  : _localError != null
                  ? _localError!
                  : _localSessionsItems.isEmpty
                  ? strings.aiLocalSessionsEmpty
                  : strings.aiLocalNoAdvice,
            )
          : _LocalFindingsList(
              items: pending,
              builder: (f, s) => _findingRow(f, selected: s),
            ),
    );
  }

  Future<void> _editPolicy() async {
    final values = _localPrefs.policy.toJson();
    final next = await _showAiDialog<LocalPolicy>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (context, update) {
          Widget field(String label, String id, List<int> options) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 6,
            children: [
              Text(label, style: Theme.of(context).textTheme.titleSmall),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final n in options)
                    AckwrapChoice(
                      key: ValueKey('ai-local-rule-$id-$n'),
                      label: _count(n),
                      selected: values[id] == n,
                      onPressed: () => update(() => values[id] = n),
                    ),
                ],
              ),
            ],
          );
          return AlertDialog(
            title: Text(strings.aiLocalRules),
            scrollable: true,
            content: SizedBox(
              width: 430,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 14,
                children: [
                  field(strings.aiLocalRuleContext, 'context', [
                    60,
                    70,
                    80,
                    90,
                    95,
                  ]),
                  field(strings.aiLocalRuleIdle, 'days', [
                    7,
                    14,
                    30,
                    60,
                    90,
                    180,
                  ]),
                  field(strings.aiLocalRuleFile, 'size', [
                    1,
                    5,
                    10,
                    25,
                    50,
                    100,
                  ]),
                  field(strings.aiLocalRuleInput, 'input', [
                    16000,
                    32000,
                    64000,
                    128000,
                  ]),
                  field(strings.aiLocalRuleTools, 'tools', [2, 3, 5, 10]),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog),
                child: Text(strings.aiCancel),
              ),
              FilledButton(
                key: const ValueKey('ai-local-save-rules'),
                onPressed: () =>
                    Navigator.pop(dialog, LocalPolicy.fromJson(values)),
                child: Text(strings.aiSave),
              ),
            ],
          );
        },
      ),
    );
    if (next != null && mounted && _localSessionsEnabled) {
      await _saveLocalPreferences(
        LocalPreferences(
          policy: next,
          marks: _localPrefs.marks,
          monitor: _localPrefs.monitor,
        ),
      );
    }
  }
}

class _LocalFindingsList extends StatefulWidget {
  const _LocalFindingsList({required this.items, required this.builder});
  final List<LocalFinding> items;
  final Widget Function(LocalFinding, LocalSignal?) builder;
  @override
  State<_LocalFindingsList> createState() => _LocalFindingsState();
}

class _LocalFindingsState extends State<_LocalFindingsList> {
  LocalSignal? _filter;
  int _limit = 20;
  @override
  Widget build(BuildContext context) {
    final counts = <LocalSignal, int>{};
    for (final f in widget.items) {
      for (final s in f.signals) {
        counts[s] = (counts[s] ?? 0) + 1;
      }
    }
    final filter = counts.containsKey(_filter) ? _filter : null;
    final matches = widget.items.where(
      (f) => filter == null || f.signals.contains(filter),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final s in <LocalSignal?>[
              null,
              ...LocalSignal.values.where(counts.containsKey),
            ])
              AckwrapChoice(
                label: s == null
                    ? strings.aiLocalAll
                    : '${_signalName(s)} · ${counts[s]}',
                selected: filter == s,
                onPressed: () => setState(() {
                  _filter = s;
                  _limit = 20;
                }),
              ),
          ],
        ),
        for (final f in matches.take(_limit)) widget.builder(f, filter),
        if (matches.length > _limit)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: _aiAction(
              label: strings.aiLocalMore,
              onPressed: () => setState(() => _limit += 20),
            ),
          ),
      ],
    );
  }
}
