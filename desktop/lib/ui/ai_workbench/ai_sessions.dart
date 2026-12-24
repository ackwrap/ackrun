part of 'ai_workbench_page.dart';

String _shortSession(String key) =>
    key.length > 10 ? key.substring(0, 10) : key;

String _sessionClientLabel(String id) => switch (id) {
  'codex' => 'Codex CLI',
  'claude-code' || 'claude' => 'Claude Code',
  'claude-desktop' => 'Claude Desktop',
  'cursor' => 'Cursor CLI',
  'cursor-ide' => 'Cursor',
  'grok' => 'Grok Build',
  'copilot' => 'GitHub Copilot CLI',
  'gemini-cli' => 'Gemini CLI',
  'opencode' => 'OpenCode',
  'agy' => 'Antigravity CLI',
  'openai-client' => 'OpenAI',
  'responses-client' => 'Responses',
  'anthropic-client' => 'Anthropic',
  'gemini-client' => 'Gemini',
  'unknown' => strings.aiSessionUnknown,
  _ => id,
};

extension _ConversationReports on _AiWorkbenchPageState {
  Future<void> _reloadSessions({bool live = false}) async {
    final call = widget.call;
    if (call == null ||
        !available ||
        _tab != _Tab.sessions ||
        (live && (_sessionCursors.isNotEmpty || _loadingPage))) {
      return;
    }
    final stamp = ++_historyRevision;
    if (!live) {
      _updateState(() {
        _loadingPage = true;
        _historyError = null;
      });
    }
    try {
      final data = _Row.from(
        await call(
          ManagementRoute.postAiHistory,
          query: {'days': '$_period'},
          body: {
            'view': 'sessions',
            if (_sessionClient.isNotEmpty) 'client': _sessionClient,
            if (_sessionProject.isNotEmpty) 'project_id': _sessionProject,
            if (_sessionCursors.isNotEmpty) ..._sessionCursors.last,
          },
        ) as Map,
      );
      if (!mounted || stamp != _historyRevision || _tab != _Tab.sessions) {
        return;
      }
      if (data['sessions'] is! Map) {
        throw ApiException(strings.aiSessionVersion);
      }
      _updateState(() {
        _sessionData = data;
        _historyError = null;
      });
    } catch (e) {
      if (mounted && stamp == _historyRevision) {
        _updateState(() => _historyError = advancedToolError(e));
      }
    } finally {
      if (mounted && stamp == _historyRevision) {
        _updateState(() => _loadingPage = false);
      }
    }
  }

  void _openProjectSessions(String id) {
    _sessionClient = '';
    _sessionProject = id;
    _sessionCursors.clear();
    _sessionData = {};
    _go(_Tab.sessions);
  }

  AiLocalUsageSummary _localSummary(int days) {
    final day = _date(DateTime.now());
    if (_localSummaryDay != day) {
      _localSummaries.clear();
      _localSummaryDay = day;
    }
    return _localSummaries.putIfAbsent(
      days,
      () => summarizeLocalSessions(_localSessionsItems, days: days),
    );
  }

  void _resetLocalSessions() {
    _localReport.cancel();
    _clearLocalReport();
    _localGeneration++;
    _localSessionsEnabled = false;
    _localScanning = false;
    _localRefreshing = false;
    _localServer = false;
    _localError = null;
    _localSessionsQuery = '';
    _localPrefs = const LocalPreferences();
    _localPrefsReady = false;
  }

  void _clearLocalReport() {
    _monitor.reset();
    _monitorClient = null;
    _localReportReady = false;
    _localSummaries.clear();
    _localSource = const [];
    _localSessionsItems = const [];
    if (_localSessionsBucket != null) _localSessionsQuery = '';
    _localSessionsBucket = null;
    _insights = LocalInsights.analyze(const [], const LocalPreferences());
  }

  void _updateLocalPrices() {
    final prices = <String, LocalModelPrices?>{};
    for (final p in providers) {
      for (final spec in _rows(p['model_catalog'])) {
        final id = spec['id'];
        if (id is! String || id.isEmpty) continue;
        final rate = (
          input: _effectivePrice(spec, p, 'input'),
          output: _effectivePrice(spec, p, 'output'),
          read: _effectivePrice(spec, p, 'cache_read'),
          write: _effectivePrice(spec, p, 'cache_write'),
        );
        // The session may only identify a model. Never pick an arbitrary
        // provider if multiple accounts quote different rates for that ID.
        prices[id] = prices.containsKey(id) && prices[id] != rate ? null : rate;
      }
    }
    if (mapEquals(prices, _localPrices)) return;
    _localPrices = prices;
    if (_localReportReady) _setLocalItems(_localSource);
  }

  void _setLocalItems(List<AiLocalSessionEntry> items) {
    _localSource = items;
    _localSessionsItems = _localPrices.isEmpty
        ? items
        : [for (final item in items) item.priced(_localPrices)];
    _localSummaries.clear();
    _insights = LocalInsights.analyze(_localSessionsItems, _localPrefs);
    _localReportReady = true;
  }

  File? get _localPreferenceFile {
    final home = _nativeIntegrator.homeDirectoryOverride;
    return home == null
        ? desktopPreferenceFile('ai-local-analysis.json')
        : File('${home.path}${Platform.pathSeparator}ai-local-analysis.json');
  }

  void _toggleLocalSessions(bool enabled, {bool server = false}) {
    if (_clearingIndex) return;
    final clearIndex = !enabled && !_localServer && _usesLocalReader;
    _updateState(() {
      _resetLocalSessions();
      _localSessionsEnabled = enabled;
      _localServer = enabled && server;
      _clearingIndex = clearIndex;
    });
    if (clearIndex) unawaited(_clearIndex());
    if (enabled) unawaited(_scanRecords());
  }

  bool get _usesLocalReader =>
      widget.localReport != null ||
      (_nativeIntegrator.homeDirectoryOverride == null &&
          _localReport.program != null);

  Future<void> _clearIndex() async {
    try {
      await _localReport.clearIndex();
    } catch (_) {
      if (mounted) _updateState(() => _localError = strings.aiLocalIndexFailed);
    } finally {
      if (mounted) _updateState(() => _clearingIndex = false);
    }
  }

  Future<void> _restoreIndex() async {
    if (!_usesLocalReader || _clearingIndex) return;
    final stamp = ++_localGeneration;
    try {
      final items = await _localReport.restore(strings.aiSessionUntitled);
      if (items == null || !mounted || stamp != _localGeneration) return;
      _updateState(() {
        _localSessionsEnabled = true;
        _readLocalPreferences();
        _setLocalItems(items);
      });
      _syncMonitor(fresh: false);
    } catch (_) {
      if (mounted && stamp == _localGeneration) {
        _updateState(() => _localError = strings.aiLocalIndexFailed);
      }
    }
  }

  void _readLocalPreferences() {
    try {
      _localPrefs = LocalPreferences.read(_localPreferenceFile);
      _localPrefsReady = true;
    } catch (_) {
      _localPrefsReady = false;
      _localError = strings.aiLocalPrefFailed;
    }
    _insights = LocalInsights.analyze(_localSessionsItems, _localPrefs);
  }

  void _refreshLocalSessions() {
    if (_localSessionsEnabled && !_localBusy) {
      unawaited(_scanRecords());
    }
  }

  Future<void> _scanRecords({bool background = false}) async {
    final stamp = ++_localGeneration;
    _updateState(() {
      _localScanning = !background;
      _localRefreshing = background;
      _localError = null;
      _readLocalPreferences();
    });
    try {
      final untitled = strings.aiSessionUntitled;
      final home = _nativeIntegrator.homeDirectoryOverride;
      final List<AiLocalSessionEntry> parsed;
      if (_localServer) {
        final resp = await widget.call!(
          ManagementRoute.postAiPreview,
          body: const {'action': 'local_agents_scan'},
        );
        final local = resp is Map ? resp['local_agents'] : null;
        parsed = AiLocalReport.parse(
          local is Map ? local['sessions'] : null,
          untitled,
        );
      } else if (home != null && widget.localReport == null) {
        parsed = scanLocalNativeSessions(
          homeDirectoryOverride: home,
          untitled: untitled,
          maxFiles: 0x7fffffff,
        );
      } else {
        parsed = await _localReport.scan(untitled);
      }
      if (!mounted || stamp != _localGeneration) return;
      _updateState(() {
        _setLocalItems(parsed);
        if (!background && _localSessionsBucket != null) {
          _localSessionsQuery = "";
          _localSessionsBucket = null;
        }
        if (!_localServer && _localReport.saveFailed) {
          _localError ??= strings.aiLocalIndexFailed;
        }
      });
      _syncMonitor(fresh: true);
    } catch (_) {
      if (mounted && stamp == _localGeneration) {
        _updateState(() {
          if (_localServer || _localReport.savedAt == null) _clearLocalReport();
          _localError = strings.aiLocalScanFailed;
        });
      }
    } finally {
      if (mounted && stamp == _localGeneration) {
        _updateState(() {
          _localScanning = false;
          _localRefreshing = false;
        });
      }
    }
  }

  void _openLocalSessionFiltered(AiLocalUsageBucket bucket) {
    _updateState(() {
      _localSessionsQuery = bucket.key;
      _localSessionsBucket = bucket;
    });
    _go(_Tab.sessions);
  }

  Future<void> _showLocalSessionPreview(AiLocalSessionEntry item) async {
    if (_localBusy || !_localReportReady) return;
    final stamp = _localGeneration;
    final preview = ++_previewRevision;
    var messages = item.previewMessages;
    var failed = false;
    if (item.localReport) {
      try {
        messages = await _localReport.preview(item);
      } catch (_) {
        failed = true;
      }
    } else if (item.fromBackend) {
      try {
        final resp = await widget.call!(
          ManagementRoute.postAiPreview,
          body: {
            'action': 'local_agents_preview',
            'id': item.sessionId,
            'sample': item.filePath,
          },
        );
        if (resp is Map && resp['local_agents_preview'] is List) {
          final loaded = <AiLocalSessionMessage>[
            for (final m in (resp['local_agents_preview'] as List))
              if (m is Map && (m['text'] as String? ?? '').trim().isNotEmpty)
                AiLocalSessionMessage(
                  role: (m['role'] as String? ?? 'assistant').trim(),
                  text: (m['text'] as String).trim(),
                ),
          ];
          if (loaded.isNotEmpty) messages = loaded;
        }
      } catch (_) {
        failed = true;
      }
    } else {
      try {
        messages = loadLocalSessionPreview(item);
      } catch (_) {
        failed = true;
      }
    }
    if (!mounted || stamp != _localGeneration || preview != _previewRevision) {
      return;
    }
    final finding = _insights.findings[item.identity];

    await _showAiDialog<void>(
      context: context,
      builder: (dialog) {
        final t = AckwrapTokens.of(dialog);
        return AlertDialog(
          key: const ValueKey('ai-local-session-preview-dialog'),
          title: Text(item.title, maxLines: 2, overflow: TextOverflow.ellipsis),
          scrollable: true,
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 12,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    _tag(
                      dialog,
                      _sessionClientLabel(item.client),
                      active: true,
                    ),
                    if (item.projectName.isNotEmpty)
                      _tag(dialog, item.projectName),
                    if (item.gitBranch.isNotEmpty)
                      _tag(
                        dialog,
                        '${strings.aiLocalSessionBranch}: ${item.gitBranch}',
                      ),
                    if (item.model.isNotEmpty) _tag(dialog, item.model),
                    if (item.turns > 0)
                      _tag(dialog, strings.aiLocalSessionTurns(item.turns)),
                    if (item.toolCalls > 0)
                      _tag(dialog, strings.aiLocalSessionTools(item.toolCalls)),
                  ],
                ),
                if (failed)
                  AckwrapNotice(
                    message: strings.aiLocalPreviewFailed,
                    isError: true,
                  ),
                if (finding != null) ..._localDetails(finding),
                if (item.projectPath.isNotEmpty)
                  Text(
                    item.projectPath,
                    style: Theme.of(dialog).textTheme.bodySmall
                        ?.copyWith(color: t.secondary),
                  ),
                if (item.totalTokens > 0 || item.costKnown)
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      border: Border.all(color: t.line),
                      borderRadius: BorderRadius.circular(t.radiusSmall),
                    ),
                    child: Wrap(
                      spacing: 16,
                      runSpacing: 6,
                      children: [
                        Text(
                          '${strings.aiLocalUsageTotalTokens}: ${_count(item.totalTokens)}',
                          style: Theme.of(dialog).textTheme.bodySmall,
                        ),
                        Text(
                          'In ${_count(item.inputTokens)} / Out ${_count(item.outputTokens)}',
                          style: Theme.of(dialog).textTheme.bodySmall,
                        ),
                        if (item.cacheReadTokens > 0 ||
                            item.cacheWriteTokens > 0)
                          Text(
                            'Cache R ${_count(item.cacheReadTokens)} / W ${_count(item.cacheWriteTokens)}',
                            style: Theme.of(dialog).textTheme.bodySmall,
                          ),
                        if (item.reasoningTokens > 0)
                          Text(
                            'Reasoning ${_count(item.reasoningTokens)}',
                            style: Theme.of(dialog).textTheme.bodySmall,
                          ),
                        if (item.costKnown)
                          Text(
                            '${strings.aiLocalUsageEstimatedCost}: ${_cost(item.estimatedCostUsd)}',
                            style: Theme.of(dialog).textTheme.bodySmall
                                ?.copyWith(fontWeight: FontWeight.w600),
                          ),
                      ],
                    ),
                  ),
                if (messages.isEmpty)
                  Text(
                    strings.aiLocalSessionPreviewEmpty,
                    style: Theme.of(dialog).textTheme.bodySmall,
                  )
                else
                  for (final msg in messages)
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: msg.role == 'user' ? t.accentWash : null,
                        border: Border.all(
                          color: msg.role == 'user' ? t.accentBorder : t.line,
                        ),
                        borderRadius: BorderRadius.circular(t.radiusSmall),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 4,
                        children: [
                          Text(
                            msg.role == 'user'
                                ? strings.aiLocalSessionUser
                                : strings.aiLocalSessionAssistant,
                            style: Theme.of(dialog).textTheme.labelSmall
                                ?.copyWith(
                                  color: msg.role == 'user'
                                      ? t.accent
                                      : t.secondary,
                                ),
                          ),
                          Text(msg.text),
                        ],
                      ),
                    ),
              ],
            ),
          ),
          actions: [
            if (finding != null && !item.fromBackend && !failed)
              ..._localMarkActions(dialog, finding, stamp),
            TextButton(
              onPressed: () {
                _copy(item.sessionId, strings.aiSessionIdCopied);
              },
              child: Text(strings.aiCopySessionId),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog),
              child: Text(strings.close),
            ),
          ],
        );
      },
    );
  }

  Widget _localSessionsSection() => _AiLocalSessionsCard(
    enabled: _localSessionsEnabled,
    query: _localSessionsQuery,
    items: _localSessionsItems,
    bucket: _localSessionsBucket,
    insights: _insights,
    onToggle: _toggleLocalSessions,
    onQueryChanged: (q) => _updateState(() {
      _localSessionsQuery = q;
      _localSessionsBucket = null;
    }),
    onRefresh: _localBusy ? null : _refreshLocalSessions,
    onCopyId: (id) => _copy(id, strings.aiSessionIdCopied),
    onPreview: _showLocalSessionPreview,
  );

  void _sessionPage({int step = 0, String? client, String? project}) {
    _updateState(() {
      if (client != null) _sessionClient = client;
      if (project != null) _sessionProject = project;
      if (step == 1) {
        _sessionCursors.add({
          'snapshot_id': _sessionData['sessions']['snapshot_id'],
          'before_id': _sessionData['next_id'],
          'before_time': _sessionData['next_time'],
        });
      } else if (step < 0) {
        _sessionCursors.removeLast();
      } else {
        _sessionCursors.clear();
      }
      _sessionData = {};
      _projectNotice = null;
    });
    unawaited(_reloadSessions());
  }

  Future<void> _resumeConversation(
    _Row project,
    AiCliClient client,
    String key,
  ) async {
    final ok = await _showAiDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(strings.aiSessionResume),
        scrollable: true,
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 8,
          children: [
            Text(
              "${project['name']} · ${client.displayName} · ${_shortSession(key)}",
            ),
            Text(project['directory']),
            Text(strings.aiSessionResumeHint),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(strings.cancel),
          ),
          FilledButton(
            key: const ValueKey('ai-session-confirm'),
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(strings.aiSessionResume),
          ),
        ],
      ),
    );
    if (mounted && ok == true) {
      await _launchProject(project, client, resumeSession: key);
    }
  }

  Widget _sessionFilter(
    String name,
    String current,
    Map<String, String> options,
    ValueChanged<String> change,
  ) => SizedBox(
    width: 258,
    child: _aiSelect(
      key: ValueKey('ai-session-$name-$current'),
      value: current,
      label: name == 'client'
          ? strings.aiSessionClient
          : strings.aiSessionProject,
      items: [
        for (final e in options.entries)
          DropdownMenuItem(
            value: e.key,
            child: Text(e.value, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: (v) {
        if (v != null && v != current) change(v);
      },
    ),
  );

  Widget _sessionsSection() {
    final data = _Row.from(_sessionData['sessions'] as Map? ?? const {});
    final sessions = _rows(data['items']);
    final projects = {for (final p in _allProjects) p['id'] as String: p};
    final summary = _Row.from(data['summary'] as Map? ?? const {});
    return AdvancedToolSection(
      title: strings.aiSessionContext,
      description: strings.aiSessionsHint,
      actions: _windowActions(_period, _changePeriod),
      child: Column(
        spacing: 12,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 10,
            crossAxisAlignment: WrapCrossAlignment.end,
            children: [
              _sessionFilter('client', _sessionClient, {
                '': strings.aiSessionAllClients,
                for (final id in [
                  'codex',
                  'claude-code',
                  'claude-desktop',
                  'cursor',
                  'copilot',
                  'agy',
                  'opencode',
                  'responses-client',
                  'openai-client',
                  'anthropic-client',
                  'gemini-client',
                  'unknown',
                ])
                  id: _sessionClientLabel(id),
              }, (v) => _sessionPage(client: v)),
              _sessionFilter('project', _sessionProject, {
                '': strings.aiSessionAllProjects,
                for (final p in projects.values)
                  p['id']:
                      "${p['name']} · ${p['environment']} · ${p['client']}",
                if (_sessionProject.isNotEmpty &&
                    !projects.containsKey(_sessionProject))
                  _sessionProject: strings.aiSessionRemoved,
              }, (v) => _sessionPage(project: v)),
              AckwrapIconAction(
                key: const ValueKey('ai-session-refresh'),
                size: AckwrapButtonSize.field,
                label: strings.aiSessionRefresh,
                onPressed: _loadingPage ? null : () => _sessionPage(),
                icon: Icons.refresh,
              ),
            ],
          ),
          if (_projectNotice != null)
            AckwrapNotice(message: _projectNotice!, isError: _projectFailed),
          if (data.isNotEmpty) ...[
            Wrap(
              spacing: 12,
              runSpacing: 6,
              children: [
                _tag(
                  context,
                  "${strings.aiSessions} · ${_count(data['total'] ?? 0)}",
                  active: true,
                ),
                Text(
                  "${strings.aiSessionUnassigned}  ${_count(data['unassigned'] ?? 0)}",
                ),
              ],
            ),
            _SessionStats(stats: summary),
            Text(
              strings.aiSessionMeasured,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            if (sessions.isEmpty) Text(strings.aiSessionNone),
            for (final item in sessions) _sessionCard(item, projects),
          ],
          if (_sessionCursors.isNotEmpty || _sessionData['next_id'] != null)
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                IconButton(
                  key: const ValueKey('ai-session-prev'),
                  tooltip: strings.aiPrev,
                  onPressed: _loadingPage || _sessionCursors.isEmpty
                      ? null
                      : () => _sessionPage(step: -1),
                  icon: const Icon(Icons.chevron_left),
                ),
                Text('${_sessionCursors.length + 1}'),
                IconButton(
                  key: const ValueKey('ai-session-next'),
                  tooltip: strings.aiNext,
                  onPressed: _loadingPage || _sessionData['next_id'] == null
                      ? null
                      : () => _sessionPage(step: 1),
                  icon: const Icon(Icons.chevron_right),
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _sessionCard(_Row item, Map<String, _Row> projects) {
    final r = _Row.from(item['latest'] as Map);
    final id = r['session_key'] as String;
    final project = projects[r['project_id']];
    final name =
        project?['name'] ??
        (r['project_id'] == null
            ? strings.aiSessionNoProject
            : strings.aiSessionRemoved);
    final client = AiCliClient.values
        .where((c) => c.id == project?['client'])
        .firstOrNull;
    final points = _rows(item['points']);
    final t = AckwrapTokens.of(context);
    final disabled = _busy || _launching != null;
    final canResume =
        item['can_resume'] == true && project != null && client != null;
    return DecoratedBox(
      key: ValueKey('ai-session-row-$id'),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(t.radiusMedium),
        border: Border.all(color: t.line),
      ),
      child: ExpansionTile(
        key: ValueKey('ai-session-expand-$id'),
        tilePadding: const EdgeInsets.symmetric(horizontal: 12),
        childrenPadding: const EdgeInsets.fromLTRB(12, 2, 12, 12),
        expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
        title: Text(
          "${_sessionClientLabel(r['client'] ?? 'unknown')} · $name",
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: Text(
          [
            _shortSession(id),
            _localStamp(r['time']),
            if ((r['model'] ?? '') != '') r['model'],
            "${strings.aiRequests} ${_count(item['requests'])}",
            if ((item['compactions'] ?? 0) > 0) strings.aiSessionCompactDone,
          ].join('  ·  '),
        ),
        children: [
          Text("${strings.aiSessionFirst}  ${_localStamp(item['first'])}"),
          const SizedBox(height: 10),
          _SessionStats(stats: item),
          if (points.isNotEmpty) _SessionTrend(points: points),
          const Divider(),
          Text(
            "${strings.aiSessionLast} · ${r['provider'] ?? ''}  ${r['model'] ?? ''}",
            style: Theme.of(context).textTheme.titleSmall,
          ),
          _ContextBreakdown(request: r),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              _aiAction(
                key: ValueKey('ai-session-details-$id'),
                label: strings.aiSessionDetails,
                onPressed: () => _openHistoryFiltered('session', id),
              ),
              if ((item['compactions'] ?? 0) > 0 ||
                  (item['compact_requests'] ?? 0) > 0)
                _aiAction(
                  key: ValueKey('ai-session-events-$id'),
                  label: strings.aiSessionEvents,
                  onPressed: () => _openHistoryFiltered(
                    'session',
                    id,
                    compactionsOnly: true,
                  ),
                ),
              if (canResume && project['environment'] == _environment)
                _aiAction(
                  key: ValueKey('ai-session-resume-$id'),
                  label: strings.aiSessionResume,
                  icon: Icons.terminal_rounded,
                  onPressed: disabled || !running
                      ? null
                      : () => _resumeConversation(project, client, id),
                ),
              if (canResume && project['environment'] != _environment)
                _aiAction(
                  label: strings.aiClients,
                  onPressed: () => _go(_Tab.clients),
                ),
            ],
          ),
          if (!canResume)
            Text(
              strings.aiSessionNoResume,
              style: Theme.of(context).textTheme.bodySmall,
            )
          else if (project['environment'] != _environment)
            Text(
              "${strings.aiSessionSwitchEnvironment}  ${project['environment']}",
            )
          else if (!running)
            Text(strings.aiProjectConnect),
        ],
      ),
    );
  }
}

class _SessionStats extends StatelessWidget {
  const _SessionStats({required this.stats});
  final _Row stats;
  @override
  Widget build(BuildContext context) {
    final count = stats['requests'] as int? ?? 0;
    String measured(String key, {bool money = false}) {
      final n = stats[money ? 'priced' : '${key}_samples'] as int? ?? 0;
      if (n == 0) return strings.aiSessionUnknown;
      final text = money
          ? _cost(stats['cost'] ?? 0)
          : _count(stats['${key}_tokens'] ?? 0);
      return n < count ? '$text ($n/$count)' : text;
    }

    final base = stats['cache_base'] as num? ?? 0;
    final rate = base == 0
        ? strings.aiSessionUnknown
        : '${((stats['cache_hits'] ?? 0) * 100 / base).toStringAsFixed(1)}%';
    final metrics = [
      (strings.aiRequests, _count(count)),
      (strings.aiFailed, _count(stats['failed'] ?? 0)),
      (strings.aiSessionReported, measured('input')),
      (strings.aiOutput, measured('output')),
      (strings.aiCacheRead, measured('cache_read')),
      (strings.aiCacheWrite, measured('cache_write')),
      (strings.aiCacheHitRate, rate),
      (strings.aiSpent, measured('cost', money: true)),
      (strings.aiSessionCompactAsked, _count(stats['compact_requests'] ?? 0)),
      (strings.aiSessionCompactDone, _count(stats['compactions'] ?? 0)),
    ];
    return Wrap(
      spacing: 20,
      runSpacing: 12,
      children: [
        for (final (label, value) in metrics)
          ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 100, maxWidth: 210),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: Theme.of(context).textTheme.bodySmall),
                Text(value, style: Theme.of(context).textTheme.titleSmall),
              ],
            ),
          ),
      ],
    );
  }
}

class _ContextBreakdown extends StatelessWidget {
  const _ContextBreakdown({required this.request});
  final _Row request;
  @override
  Widget build(BuildContext context) {
    final ctx = _Row.from(request['context'] as Map? ?? const {});
    final parts = _Row.from(ctx['parts'] as Map? ?? const {});
    final total = ctx['input_known'] == true
        ? (request['input_tokens'] as num? ?? 0) +
              (request['cache_read_tokens'] as num? ?? 0) +
              (request['cache_write_tokens'] as num? ?? 0)
        : null;
    final window = ctx['window'] as num? ?? 0;
    final fill = total != null && window > 0 ? total / window : null;
    final t = AckwrapTokens.of(context);
    final labels = {
      'system': strings.aiSessionSystem,
      'tools': strings.aiSessionTools,
      'history': strings.aiSessionHistory,
      'tool_output': strings.aiSessionResults,
      'prompt': strings.aiSessionPrompt,
      'images': strings.aiSessionImages,
      'unattributed': strings.aiSessionOther,
    };
    final sum = labels.keys.fold<num>(0, (n, k) => n + (parts[k] as num? ?? 0));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 7,
      children: [
        if (ctx['compact_request'] == true) Text(strings.aiSessionCompactAsked),
        if (ctx['compacted'] == true) Text(strings.aiSessionCompactDone),
        if (ctx['has_compaction'] == true)
          Text(strings.aiSessionCompactedInput),
        Text(
          [
            strings.aiSessionWindow,
            total == null ? strings.aiSessionUnknown : _count(total),
            '/',
            window > 0 ? _count(window) : strings.aiSessionUnknown,
            if (fill != null) '(${(fill * 100).toStringAsFixed(1)}%)',
          ].join(' '),
        ),
        if (fill != null)
          LinearProgressIndicator(
            value: fill.clamp(0.0, 1.0),
            color: fill >= .9 ? t.warning : t.accent,
          ),
        Text(
          strings.aiSessionParts,
          style: Theme.of(context).textTheme.titleSmall,
        ),
        if (sum <= 0)
          Text(strings.aiSessionUnknown)
        else ...[
          for (final e in labels.entries)
            if ((parts[e.key] as num? ?? 0) > 0)
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 3,
                children: [
                  Row(
                    children: [
                      Expanded(child: Text(e.value)),
                      Text('≈ ${_count(parts[e.key])}'),
                    ],
                  ),
                  LinearProgressIndicator(
                    value: (parts[e.key] as num) / sum,
                    minHeight: 4,
                    color: t.accent,
                  ),
                ],
              ),
          Text(
            parts['partial'] == true
                ? strings.aiSessionPartial
                : strings.aiSessionPartsHint,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ],
    );
  }
}

class _SessionTrend extends StatelessWidget {
  const _SessionTrend({required this.points});
  final List<_Row> points;
  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final peak = points
        .map((p) => p['input'])
        .whereType<num>()
        .fold<num>(1, (a, b) => a > b ? a : b);
    String event(_Row p) => p['compacted'] == true
        ? strings.aiSessionCompactDone
        : p['compact_request'] == true
        ? strings.aiSessionCompactAsked
        : p['inferred'] == true
        ? strings.aiSessionInferred
        : '';
    String caption(_Row p) => [
      _localStamp(p['time']),
      p['input'] == null ? strings.aiSessionUnknown : _count(p['input']),
      if (event(p).isNotEmpty) event(p),
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Column(
        spacing: 6,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            strings.aiSessionRecent,
            style: Theme.of(context).textTheme.titleSmall,
          ),
          Text(
            strings.aiSessionRecentHint,
            style: Theme.of(context).textTheme.bodySmall,
          ),
          SizedBox(
            height: 76,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (final p in points)
                  Expanded(
                    child: Tooltip(
                      message: caption(p),
                      child: Align(
                        alignment: Alignment.bottomCenter,
                        child: Container(
                          width: 28,
                          margin: const EdgeInsets.symmetric(horizontal: 1),
                          height: p['input'] == null
                              ? 2
                              : 4 + 70 * (p['input'] as num) / peak,
                          color: event(p).isNotEmpty
                              ? t.warning
                              : p['input'] == null
                              ? t.line
                              : t.accent,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          for (final p in points)
            if (event(p).isNotEmpty)
              Text(caption(p), style: Theme.of(context).textTheme.bodySmall),
          if (points.any((p) => p['inferred'] == true))
            Text(
              strings.aiSessionInferredHint,
              style: Theme.of(context).textTheme.bodySmall,
            ),
        ],
      ),
    );
  }
}

class _AiLocalSessionsCard extends StatefulWidget {
  const _AiLocalSessionsCard({
    required this.enabled,
    required this.query,
    required this.items,
    required this.insights,
    required this.bucket,
    required this.onToggle,
    required this.onQueryChanged,
    required this.onRefresh,
    required this.onCopyId,
    required this.onPreview,
  });

  final bool enabled;
  final String query;
  final List<AiLocalSessionEntry> items;
  final LocalInsights insights;
  final AiLocalUsageBucket? bucket;
  final ValueChanged<bool> onToggle;
  final ValueChanged<String> onQueryChanged;
  final VoidCallback? onRefresh;
  final ValueChanged<String> onCopyId;
  final ValueChanged<AiLocalSessionEntry> onPreview;

  @override
  State<_AiLocalSessionsCard> createState() => _AiLocalSessionsCardState();
}

class _AiLocalSessionsCardState extends State<_AiLocalSessionsCard> {
  late LocalView _view = widget.query.trim().isEmpty
      ? LocalView.unarchived
      : LocalView.all;
  LocalOrder _order = LocalOrder.latest;
  int _limit = 20;
  late final _query = TextEditingController(text: widget.query);

  @override
  void didUpdateWidget(covariant _AiLocalSessionsCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.query != widget.query || widget.items != oldWidget.items) {
      _limit = 20;
    }
    if (!widget.enabled) _view = LocalView.unarchived;
    if (oldWidget.query != widget.query && _query.text != widget.query) {
      _view = widget.query.trim().isEmpty
          ? LocalView.unarchived
          : LocalView.all;
      _query.text = widget.query;
    }
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final visible =
        (widget.bucket?.members.toList() ??
                filterLocalSessions(widget.items, widget.query))
            .where(
              (e) => switch (_view) {
                LocalView.all => true,
                LocalView.unarchived =>
                  widget.insights.findings[e.identity]?.view !=
                      LocalView.archived,
                _ => widget.insights.findings[e.identity]?.view == _view,
              },
            )
            .toList()
          ..sort(
            (a, b) => switch (_order) {
              LocalOrder.latest => b.updatedAtMs.compareTo(a.updatedAtMs),
              LocalOrder.tokens => b.totalTokens.compareTo(a.totalTokens),
              LocalOrder.bytes => (b.sharedStore ? 0 : b.fileBytes).compareTo(
                a.sharedStore ? 0 : a.fileBytes,
              ),
            },
          );
    final shown = visible.take(_limit).toList();
    return AdvancedToolSection(
      key: const ValueKey('ai-local-sessions-card'),
      title: strings.aiLocalSessionsTitle,
      description: strings.aiLocalSessionsHint,
      actions: [
        if (widget.enabled)
          _aiAction(
            key: const ValueKey('ai-local-sessions-scan'),
            label: strings.aiLocalSessionsScan,
            icon: Icons.refresh_rounded,
            onPressed: widget.onRefresh,
          ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          _aiSwitch(
            context,
            key: const ValueKey('ai-local-sessions-enable'),
            value: widget.enabled,
            onChanged: widget.onToggle,
            title: Text(strings.aiLocalSessionsEnable),
          ),
          if (widget.enabled) ...[
            TextField(
              key: const ValueKey('ai-local-sessions-search'),
              controller: _query,
              onChanged: widget.onQueryChanged,
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search_rounded),
                hintText: strings.aiLocalSessionsSearch,
                suffixIcon: widget.query.isEmpty
                    ? null
                    : IconButton(
                        onPressed: () {
                          _query.clear();
                          widget.onQueryChanged('');
                        },
                        icon: const Icon(Icons.close_rounded, size: 18),
                      ),
              ),
            ),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                for (final v in LocalView.values)
                  AckwrapChoice(
                    key: ValueKey('ai-local-view-${v.name}'),
                    label: _localViewName(v),
                    selected: _view == v,
                    onPressed: () => setState(() {
                      _view = v;
                      _limit = 20;
                    }),
                  ),
                const SizedBox(width: 8),
                for (final order in LocalOrder.values)
                  AckwrapChoice(
                    key: ValueKey('ai-local-sort-${order.name}'),
                    label: switch (order) {
                      LocalOrder.latest => strings.aiLocalLatest,
                      LocalOrder.tokens => strings.aiLocalUsageTotalTokens,
                      LocalOrder.bytes => strings.aiLocalBytes,
                    },
                    selected: _order == order,
                    onPressed: () => setState(() {
                      _order = order;
                      _limit = 20;
                    }),
                  ),
              ],
            ),
            Text(
              strings.aiLocalIndexHelp,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            if (visible.isNotEmpty)
              Text(
                strings.aiLocalSessionsCount(shown.length, visible.length),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            if (visible.isEmpty)
              Text(strings.aiLocalSessionsEmpty)
            else
              AdvancedToolGrid(
                spacing: 10,
                children: [
                  for (final item in shown)
                    InkWell(
                      key: ValueKey('ai-local-session-${item.sessionId}'),
                      borderRadius: BorderRadius.circular(t.radiusSmall),
                      onTap: widget.onRefresh == null
                          ? null
                          : () => widget.onPreview(item),
                      child: Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          border: Border.all(color: t.line),
                          borderRadius: BorderRadius.circular(t.radiusSmall),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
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
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleSmall,
                                  ),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 4,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    children: [
                                      _tag(
                                        context,
                                        _sessionClientLabel(item.client),
                                      ),
                                      if (item.projectName.isNotEmpty)
                                        _tag(context, item.projectName),
                                      if (item.gitBranch.isNotEmpty)
                                        _tag(
                                          context,
                                          item.gitBranch,
                                          active: true,
                                        ),
                                      if (item.partial)
                                        _tag(context, strings.aiLocalPartial),
                                      if (item.sharedStore)
                                        _tag(context, strings.aiLocalShared)
                                      else if (item.fileBytes > 0)
                                        _tag(
                                          context,
                                          localSize(item.fileBytes),
                                        ),
                                      if (item.contextPercent != null)
                                        _tag(
                                          context,
                                          '${strings.aiLocalContext} ${item.contextPercent}%',
                                        ),
                                      if (widget.insights.findings[item
                                              .identity]
                                          case final finding?)
                                        if (finding.view != LocalView.all)
                                          _tag(
                                            context,
                                            finding.view == LocalView.attention
                                                ? _signalName(
                                                    finding.signals.first,
                                                  )
                                                : _localViewName(finding.view),
                                            active: true,
                                          ),
                                      if (item.model.isNotEmpty)
                                        _tag(context, item.model),
                                      Text(
                                        item.totalTokens > 0
                                            ? '${_count(item.totalTokens)} Token'
                                            : strings.aiUsageMissing,
                                        style: Theme.of(context)
                                            .textTheme
                                            .bodySmall,
                                      ),
                                      if (item.costKnown)
                                        Text(
                                          _cost(item.estimatedCostUsd),
                                          style: Theme.of(context)
                                              .textTheme
                                              .bodySmall
                                              ?.copyWith(
                                                fontWeight: FontWeight.w600,
                                              ),
                                        ),
                                      if (item.turns > 0)
                                        Text(
                                          strings.aiLocalSessionTurns(
                                            item.turns,
                                          ),
                                          style: Theme.of(context)
                                              .textTheme
                                              .bodySmall,
                                        ),
                                      Text(
                                        MaterialLocalizations.of(
                                          context,
                                        ).formatShortDate(
                                          DateTime.fromMillisecondsSinceEpoch(
                                            item.updatedAtMs,
                                          ),
                                        ),
                                        style: Theme.of(context)
                                            .textTheme
                                            .bodySmall,
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              key: ValueKey(
                                'ai-local-session-preview-${item.sessionId}',
                              ),
                              tooltip: strings.aiLocalSessionPreview,
                              icon: const Icon(
                                Icons.visibility_outlined,
                                size: 16,
                              ),
                              onPressed: () => widget.onPreview(item),
                            ),
                            IconButton(
                              key: ValueKey(
                                'ai-local-session-copy-${item.sessionId}',
                              ),
                              tooltip: strings.aiCopySessionId,
                              icon: const Icon(Icons.copy_rounded, size: 16),
                              onPressed: () => widget.onCopyId(item.sessionId),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            if (visible.length > shown.length)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: _aiAction(
                  key: const ValueKey('ai-local-more'),
                  label: strings.aiLocalMore,
                  onPressed: () => setState(() => _limit += 20),
                ),
              ),
          ],
        ],
      ),
    );
  }
}
