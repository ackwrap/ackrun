part of 'overview_page.dart';

enum _ActivityKind { live, recent }

enum _FlowColumn { source, target, outbound, download, upload }

class _ActivityPanel extends StatefulWidget {
  const _ActivityPanel({super.key, required this.session});

  final DesktopSession session;

  @override
  State<_ActivityPanel> createState() => _ActivityPanelState();
}

class _TrafficInsightsDialog extends StatefulWidget {
  const _TrafficInsightsDialog({required this.session});

  final DesktopSession session;

  @override
  State<_TrafficInsightsDialog> createState() => _TrafficInsightsDialogState();
}

class _TrafficInsightsDialogState extends State<_TrafficInsightsDialog> {
  late final Object? _connection;
  String _query = '';
  String _dimension = 'domain';
  String _direction = 'all';
  TrafficInsightsSnapshot? _insights;
  bool _insightsLoading = false;
  bool _insightsClearing = false;
  String? _insightsError;
  Timer? _insightsTimer;
  Timer? _searchTimer;
  int _insightsSeq = 0;
  bool _insightsPending = false;

  @override
  void initState() {
    super.initState();
    _connection = widget.session.connectionIdentity;
    widget.session.addListener(_onSessionChanged);
    _syncInsightsPolling();
  }

  bool get _running =>
      widget.session.windowVisible &&
      identical(_connection, widget.session.connectionIdentity) &&
      widget.session.runtime?.isRunning == true &&
      widget.session.workspaceRequest != null;

  @override
  void dispose() {
    widget.session.removeListener(_onSessionChanged);
    _stopInsightsPolling();
    super.dispose();
  }

  void _onSessionChanged() {
    if (_running != (_insightsTimer != null)) {
      _syncInsightsPolling();
    }
  }

  void _stopInsightsPolling() {
    _insightsTimer?.cancel();
    _insightsTimer = null;
    _searchTimer?.cancel();
    _searchTimer = null;
    _insightsPending = false;
    _insightsLoading = false;
    _insightsSeq++;
  }

  void _syncInsightsPolling({String? dimension, String? direction}) {
    _stopInsightsPolling();
    setState(() {
      _dimension = dimension ?? _dimension;
      _direction = direction ?? _direction;
      _insights = null;
      _insightsError = null;
      _insightsLoading = _running;
    });
    if (!_running) return;
    unawaited(_fetchInsights(silent: true));
    _insightsTimer = Timer.periodic(const Duration(seconds: 4), (_) {
      if (!_insightsPending && !_insightsClearing) {
        unawaited(_fetchInsights(silent: true));
      }
    });
  }

  Future<void> _fetchInsights({required bool silent}) async {
    final request = widget.session.workspaceRequest;
    if (!_running || request == null) return;
    final seq = ++_insightsSeq;
    _insightsPending = true;
    if (!silent && mounted) {
      setState(() => _insightsLoading = true);
    }
    try {
      final query = <String, String>{
        'dimension': _dimension,
        'direction': _direction,
        'limit': '100',
      };
      final trimmed = _query.trim();
      if (trimmed.isNotEmpty) query['search'] = trimmed;
      final raw = await request('GET', const [
        'runtime',
        'traffic-insights',
      ], query: query);
      if (!mounted || seq != _insightsSeq) return;
      final parsed = _parseTrafficInsights(raw);
      setState(() {
        _insights = parsed;
        _insightsError = null;
        _insightsLoading = false;
      });
    } catch (err) {
      if (!mounted || seq != _insightsSeq) return;
      setState(() {
        _insightsError = _safeOverviewError(
          err,
          strings.trafficInsightsUnavailable,
        );
        _insightsLoading = false;
      });
    } finally {
      if (seq == _insightsSeq) _insightsPending = false;
    }
  }

  Future<void> _clearInsights() async {
    final request = widget.session.workspaceRequest;
    if (_insightsClearing || !_running || request == null) return;
    setState(() => _insightsClearing = true);
    try {
      await request('DELETE', const ['runtime', 'traffic-insights']);
      if (!mounted) return;
      setState(() => _insights = null);
      _notify(strings.trafficInsightsCleared);
      await _fetchInsights(silent: false);
    } catch (err) {
      if (!mounted) return;
      _notify(
        _safeOverviewError(err, strings.operationNotCompleteRefreshAndTry),
        isError: true,
      );
    } finally {
      if (mounted) setState(() => _insightsClearing = false);
    }
  }

  void _notify(String message, {bool isError = false}) {
    AckwrapToastHost.show(
      context,
      message,
      kind: isError ? AckwrapToastKind.error : AckwrapToastKind.success,
    );
  }

  Future<void> _openQuickRule(_QuickRuleCandidate candidate) async {
    if (!candidate.hasCandidate || !_running) return;
    final message = await _showDesktopQuickRuleDialog(
      context,
      widget.session,
      candidate,
    );
    if (!mounted || message == null) return;
    _notify(message);
    unawaited(_fetchInsights(silent: false));
  }

  @override
  Widget build(BuildContext context) {
    final running = _running;
    final rows = _insights?.rows ?? const <TrafficInsightRow>[];
    const panelKey = ValueKey('traffic-insights-dialog');
    final mobile = AckwrapTokens.of(context).mobile;
    final iconStyle = mobile
        ? IconButton.styleFrom(minimumSize: const Size.square(44))
        : _panelIconStyle;
    final headerActions = <Widget>[
      IconButton(
        tooltip: strings.trafficInsightsRefresh,
        icon: const Icon(Icons.refresh_rounded, size: 18),
        style: iconStyle,
        onPressed: running && !_insightsLoading && !_insightsClearing
            ? () => unawaited(_fetchInsights(silent: false))
            : null,
      ),
      IconButton(
        tooltip: strings.trafficInsightsClear,
        icon: const Icon(Icons.delete_outline_rounded, size: 18),
        style: iconStyle,
        onPressed: running && !_insightsClearing ? _clearInsights : null,
      ),
    ];
    final search = TextField(
      key: const ValueKey('traffic-insights-search'),
      decoration: InputDecoration(
        contentPadding: mobile ? _insightFieldPadding : null,
        prefixIcon: const Icon(Icons.search_rounded, size: 17),
        hintText: strings.search,
      ),
      onChanged: (value) {
        _query = value;
        _searchTimer?.cancel();
        _searchTimer = Timer(
          const Duration(milliseconds: 200),
          () => unawaited(_fetchInsights(silent: true)),
        );
      },
    );
    final warning = _insightsError != null && rows.isNotEmpty
        ? Text(
            strings.trafficInsightsUnavailable,
            style: TextStyle(color: AckwrapTokens.of(context).error),
          )
        : null;
    if (mobile) {
      return _mobileInsights(
        context,
        panelKey: panelKey,
        actions: headerActions,
        search: search,
        warning: warning,
        rows: rows,
      );
    }
    return AckwrapDialog(
      panelKey: panelKey,
      size: AckwrapDialogSize.wide,
      autoFocusInput: false,
      title: Text(strings.trafficInsights),
      headerActions: headerActions,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          _insightsToolbar(context),
          search,
          ?warning,
          if (rows.isEmpty)
            SizedBox(
              height: 200,
              child: Center(child: _insightsBody(context, running, rows)),
            )
          else
            LayoutBuilder(
              builder: (context, constraints) => SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                primary: false,
                child: SizedBox(
                  width: math.max(
                    constraints.maxWidth,
                    MediaQuery.textScalerOf(context).scale(520),
                  ),
                  child: _insightsBody(context, running, rows),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _ActivityPanelState extends State<_ActivityPanel> {
  _ActivityKind _kind = _ActivityKind.live;
  bool _searching = false;
  String _query = '';

  Future<void> _openQuickRule(_QuickRuleCandidate candidate) async {
    if (!candidate.hasCandidate || widget.session.workspaceRequest == null) {
      return;
    }
    final message = await _showDesktopQuickRuleDialog(
      context,
      widget.session,
      candidate,
    );
    if (!mounted || message == null) return;
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final activity = session.activity;
    final running = session.runtime?.isRunning == true;
    final canQuickRule = session.workspaceRequest != null;
    final source = _kind == _ActivityKind.live
        ? activity?.flows ?? const <DesktopFlow>[]
        : session.recentFlows;
    final term = _query.trim().toLowerCase();
    final rows = source
        .where(
          (row) =>
              term.isEmpty ||
              [
                row.source,
                row.target,
                row.outbound,
                row.rule,
              ].any((value) => value.toLowerCase().contains(term)),
        )
        .toList(growable: false);
    final tabs = [
      (
        _ActivityKind.live,
        strings.connectInRealTime,
        activity?.activeCount.toString() ?? '—',
      ),
      (
        _ActivityKind.recent,
        strings.latestRequest,
        '${session.recentFlows.length}',
      ),
    ];
    final buttons = [
      for (final (kind, label, count) in tabs)
        _activityTab(context, kind, label, count),
      TextButton.icon(
        key: const ValueKey('open-traffic-insights'),
        style: ackwrapButtonStyle(context, variant: AckwrapButtonVariant.ghost)
            .copyWith(
              shape: const WidgetStatePropertyAll(StadiumBorder()),
              minimumSize: WidgetStatePropertyAll(
                Size(0, AckwrapTokens.of(context).controlHeight(26)),
              ),
              padding: const WidgetStatePropertyAll(
                EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              ),
              backgroundColor: WidgetStatePropertyAll(
                AckwrapTokens.of(context).inset,
              ),
              textStyle: WidgetStatePropertyAll(theme.textTheme.labelMedium),
            ),
        onPressed: () => showDialog<void>(
          context: context,
          builder: (_) => _TrafficInsightsDialog(session: session),
        ),
        icon: const Icon(Icons.bar_chart_rounded, size: 15),
        label: Text(strings.trafficInsights),
      ),
    ];

    return Padding(
      padding: const EdgeInsets.all(13),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          Row(
            children: [
              Expanded(
                child: Wrap(spacing: 4, runSpacing: 4, children: buttons),
              ),
              IconButton(
                tooltip: _searching
                    ? strings.closeSearch
                    : strings.searchConnections,
                icon: Icon(
                  _searching ? Icons.close_rounded : Icons.search_rounded,
                  size: 17,
                ),
                style: _panelIconStyle,
                onPressed: () {
                  setState(() {
                    _searching = !_searching;
                    if (!_searching) _query = '';
                  });
                },
              ),
            ],
          ),
          if (_searching)
            TextField(
              autofocus: true,
              onChanged: (value) => setState(() => _query = value),
              decoration: InputDecoration(
                hintText: strings.searchBySourceTargetOrExport,
              ),
            ),
          DesktopMotionCue(
            trigger: (
              _kind,
              running,
              session.activityUnavailable,
              Object.hashAll(rows.map((row) => row.id)),
            ),
            builder: DesktopMotion.fade,
            child: rows.isEmpty
                ? _OverviewEmpty(
                    icon: Icons.swap_horiz_rounded,
                    sticker: CreamSticker.fish,
                    swimming: session.coreStopped,
                    message: !running
                        ? strings.showConnectionsAfterStartingCore
                        : session.activityUnavailable
                        ? strings.connectionNotAvailableRefresh
                        : source.isNotEmpty
                        ? strings.noConnectionMatching
                        : activity == null
                        ? strings.waitingToReadConnections
                        : _kind == _ActivityKind.live
                        ? strings.noActiveConnectionForMoment
                        : strings.noRecentConnection,
                  )
                : LayoutBuilder(
                    builder: (context, constraints) {
                      final compact =
                          constraints.maxWidth <
                          MediaQuery.textScalerOf(context).scale(445);
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _FlowRow(compact: compact, showAction: canQuickRule),
                          const Divider(height: 1),
                          ConstrainedBox(
                            constraints: BoxConstraints(
                              maxHeight: _listHeight(context, 196),
                            ),
                            child: ListView.separated(
                              primary: false,
                              shrinkWrap: true,
                              itemCount: rows.length,
                              padding: EdgeInsets.zero,
                              separatorBuilder: (_, _) =>
                                  const Divider(height: 1),
                              itemBuilder: (_, index) {
                                final flow = rows[index];
                                final candidate = _QuickRuleCandidate(
                                  domain: flow.host,
                                  ip: flow.destinationIP,
                                  processName: flow.processName,
                                  currentRule: flow.rule,
                                  currentOutbound: flow.outbound,
                                );
                                return _FlowRow(
                                  compact: compact,
                                  flow: flow,
                                  showAction: canQuickRule,
                                  onQuickRule:
                                      canQuickRule && candidate.hasCandidate
                                      ? () => _openQuickRule(candidate)
                                      : null,
                                );
                              },
                            ),
                          ),
                        ],
                      );
                    },
                  ),
          ),
          if (_kind == _ActivityKind.recent)
            Text(
              strings.onlyMostRecentConnectionsObservedOn(
                DashboardConnections.flowLimit.toString(),
              ),
              style: theme.textTheme.bodySmall?.copyWith(color: colors.outline),
            ),
        ],
      ),
    );
  }

  Widget _activityTab(
    BuildContext context,
    _ActivityKind kind,
    String label,
    String count,
  ) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context);
    final selected = _kind == kind;
    final style = ackwrapButtonStyle(
      context,
      variant: AckwrapButtonVariant.ghost,
    );
    return Semantics(
      selected: selected,
      child: TextButton(
        style: style.copyWith(
          shape: WidgetStatePropertyAll(const StadiumBorder()),
          minimumSize: WidgetStatePropertyAll(Size(0, t.controlHeight(26))),
          padding: const WidgetStatePropertyAll(
            EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          ),
          foregroundColor: WidgetStatePropertyAll(
            selected ? t.text : t.secondary,
          ),
          backgroundColor: WidgetStatePropertyAll(
            selected ? t.amberSoft : t.inset,
          ),
          textStyle: WidgetStatePropertyAll(theme.textTheme.labelMedium),
        ),
        onPressed: () => setState(() => _kind = kind),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: 6,
          children: [
            Flexible(
              child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
            Container(
              constraints: const BoxConstraints(minWidth: 18),
              padding: const EdgeInsets.symmetric(horizontal: 4),
              decoration: BoxDecoration(
                color: selected && !t.dark && !t.glass
                    ? const Color(0xfff0bd59)
                    : t.amberSoft,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                count,
                textAlign: TextAlign.center,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: t.accentHover,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

extension on _TrafficInsightsDialogState {
  List<(String, String)> get _dimensions => [
    ('domain', strings.trafficInsightsDimDomain),
    ('source', strings.trafficInsightsDimSource),
    ('ip', strings.trafficInsightsDimIp),
    ('outbound', strings.trafficInsightsDimOutbound),
  ];
  List<(String, String)> get _directions => [
    ('all', strings.trafficInsightsDirAll),
    ('proxy', strings.trafficInsightsDirProxy),
    ('direct', strings.trafficInsightsDirDirect),
    if ((_insights?.summary.blockedConnections ?? 0) > 0 ||
        _direction == 'block')
      ('block', strings.trafficInsightsDirBlock),
  ];

  _QuickRuleCandidate _insightCandidate(TrafficInsightRow row) {
    final primaryExit = row.exits.firstOrNull;
    return _QuickRuleCandidate(
      preferredType: row.dimension == 'source'
          ? 'process_name'
          : row.dimension == 'ip'
          ? 'ip_cidr'
          : '',
      domain: row.sampleDomain,
      ip: row.sampleIP,
      processName: row.sampleProcess,
      currentRule: row.latestMatch?.rule ?? '',
      currentDirection:
          row.latestMatch?.direction ?? primaryExit?.direction ?? '',
      currentOutbound: row.latestMatch?.outbound ?? primaryExit?.outbound ?? '',
    );
  }

  Widget _insightsToolbar(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context);
    final summary = _insights?.summary;

    Widget filters(
      List<(String, String)> options,
      String selected,
      ValueChanged<String> change,
    ) => Wrap(
      spacing: 4,
      runSpacing: 4,
      children: [
        for (final (key, label) in options)
          Semantics(
            selected: key == selected,
            child: TextButton(
              style: TextButton.styleFrom(
                backgroundColor: key == selected ? t.amberSoft : t.inset,
                foregroundColor: key == selected ? t.text : t.secondary,
                minimumSize: const Size(0, 32),
                padding: const EdgeInsets.symmetric(horizontal: 10),
                shape: const StadiumBorder(),
                textStyle: theme.textTheme.labelMedium,
              ),
              onPressed: () {
                if (selected != key) change(key);
              },
              child: Text(label),
            ),
          ),
      ],
    );

    return Wrap(
      spacing: 20,
      runSpacing: 10,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        filters(
          _dimensions,
          _dimension,
          (key) => _syncInsightsPolling(dimension: key),
        ),
        filters(
          _directions,
          _direction,
          (key) => _syncInsightsPolling(direction: key),
        ),
        if (summary != null && summary.totalConnections > 0)
          Text(
            strings.trafficInsightsSummarySplit(
              formatDashboardBytes(summary.proxyBytes),
              formatDashboardBytes(summary.directBytes),
            ),
            style: theme.textTheme.bodySmall?.copyWith(
              color: t.tertiary,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
      ],
    );
  }

  Widget _insightsBody(
    BuildContext context,
    bool running,
    List<TrafficInsightRow> rows,
  ) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context);
    if (!running) {
      return _OverviewEmpty(
        icon: Icons.analytics_outlined,
        sticker: CreamSticker.fish,
        swimming: true,
        message: strings.showConnectionsAfterStartingCore,
      );
    }
    if (_insightsError != null && rows.isEmpty) {
      return _OverviewEmpty(
        icon: Icons.analytics_outlined,
        message: strings.trafficInsightsUnavailable,
      );
    }
    if (rows.isEmpty) {
      return _OverviewEmpty(
        icon: Icons.analytics_outlined,
        sticker: CreamSticker.fish,
        message: _insightsLoading && _insights == null
            ? strings.loading
            : (_query.trim().isNotEmpty || _direction != 'all')
            ? strings.trafficInsightsNoMatch
            : strings.trafficInsightsEmpty,
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 3),
          child: Row(
            children: [
              Expanded(
                flex: 4,
                child: Text(
                  strings.trafficInsightsGroup,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: t.secondary,
                  ),
                ),
              ),
              Expanded(
                flex: 5,
                child: Text(
                  strings.trafficInsightsOutboundRule,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: t.secondary,
                  ),
                ),
              ),
              Expanded(
                flex: 2,
                child: Text(
                  strings.trafficInsightsConns,
                  textAlign: TextAlign.end,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: t.secondary,
                  ),
                ),
              ),
              Expanded(
                flex: 3,
                child: Text(
                  strings.trafficInsightsTraffic,
                  textAlign: TextAlign.end,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: t.secondary,
                  ),
                ),
              ),
              const SizedBox(width: 28),
            ],
          ),
        ),
        const Divider(height: 1),
        ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: math.min(MediaQuery.sizeOf(context).height * .55, 560),
          ),
          child: ListView.separated(
            primary: false,
            shrinkWrap: true,
            padding: EdgeInsets.zero,
            itemCount: rows.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (context, index) {
              final row = rows[index];
              final candidate = _insightCandidate(row);
              final direction = candidate.currentDirection;
              final ruleText = candidate.currentRule;
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 3),
                child: Row(
                  children: [
                    Expanded(
                      flex: 4,
                      child: Row(
                        spacing: 4,
                        children: [
                          Expanded(
                            child: Text(
                              row.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                          if (row.activeConnections > 0)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5,
                                vertical: 1,
                              ),
                              decoration: BoxDecoration(
                                color: t.inset,
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                '${row.activeConnections}',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: t.success,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    Expanded(
                      flex: 5,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Row(
                              spacing: 4,
                              children: [
                                Icon(
                                  Icons.circle,
                                  size: 6,
                                  color: direction == 'direct'
                                      ? t.success
                                      : direction == 'block'
                                      ? t.error
                                      : t.download,
                                ),
                                Flexible(
                                  child: Text(
                                    candidate.currentOutbound.isEmpty
                                        ? '—'
                                        : candidate.currentOutbound,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodySmall,
                                  ),
                                ),
                                if (row.exits.length > 1)
                                  Text(
                                    '+${row.exits.length - 1}',
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: t.tertiary,
                                    ),
                                  ),
                              ],
                            ),
                            if (ruleText.isNotEmpty)
                              Tooltip(
                                message: ruleText,
                                child: Text(
                                  ruleText,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: t.tertiary,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    Expanded(
                      flex: 2,
                      child: Text(
                        '${row.connections}',
                        textAlign: TextAlign.end,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    Expanded(
                      flex: 3,
                      child: Text(
                        formatDashboardBytes(
                          row.downloadBytes + row.uploadBytes,
                        ),
                        textAlign: TextAlign.end,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    SizedBox(
                      width: 28,
                      child: candidate.hasCandidate
                          ? IconButton(
                              key: ValueKey('insight-quick-rule-${row.key}'),
                              tooltip: strings.quickRuleActionTooltip,
                              icon: const Icon(Icons.add_rounded, size: 15),
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(
                                minWidth: 24,
                                minHeight: 24,
                              ),
                              onPressed: () => _openQuickRule(candidate),
                            )
                          : const SizedBox.shrink(),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

TrafficInsightsSnapshot _parseTrafficInsights(Object? data) {
  if (data is! Map<String, Object?>) {
    throw ApiException(strings.responseDoesNotMatchAckwrapApi);
  }
  int asInt(Object? v) => v is int ? v : (v is num ? v.toInt() : 0);
  String asStr(Object? v) => v is String ? v : '';

  final rawSummary = data['summary'] as Map<String, Object?>? ?? const {};
  final summary = TrafficInsightsSummary(
    totalUploadBytes: asInt(rawSummary['total_upload_bytes']),
    totalDownloadBytes: asInt(rawSummary['total_download_bytes']),
    totalConnections: asInt(rawSummary['total_connections']),
    activeConnections: asInt(rawSummary['active_connections']),
    blockedConnections: asInt(rawSummary['blocked_connections']),
    proxyBytes: asInt(rawSummary['proxy_bytes']),
    directBytes: asInt(rawSummary['direct_bytes']),
    evicted: rawSummary['evicted'] == true,
  );

  final rawRows = data['rows'] as List<Object?>? ?? const [];
  final rows = <TrafficInsightRow>[];
  for (final item in rawRows) {
    if (item is! Map<String, Object?>) continue;
    final rawExits = item['exits'] as List<Object?>? ?? const [];
    final exits = <TrafficInsightExit>[
      for (final rawExit in rawExits)
        if (rawExit is Map<String, Object?>)
          TrafficInsightExit(
            outbound: asStr(rawExit['outbound']),
            direction: asStr(rawExit['direction']),
            uploadBytes: asInt(rawExit['upload_bytes']),
            downloadBytes: asInt(rawExit['download_bytes']),
            connections: asInt(rawExit['connections']),
          ),
    ];
    TrafficInsightMatch? latestMatch;
    if (item['latest_match'] case final Map<String, Object?> m) {
      final rawChain = m['chain'] as List<Object?>? ?? const [];
      latestMatch = TrafficInsightMatch(
        rule: asStr(m['rule']),
        outbound: asStr(m['outbound']),
        direction: asStr(m['direction']),
        chain: [
          for (final c in rawChain)
            if (c is String) c,
        ],
        atMs: asInt(m['at']),
      );
    }
    rows.add(
      TrafficInsightRow(
        key: asStr(item['key']),
        label: asStr(item['label']),
        dimension: asStr(item['dimension']),
        uploadBytes: asInt(item['upload_bytes']),
        downloadBytes: asInt(item['download_bytes']),
        connections: asInt(item['connections']),
        activeConnections: asInt(item['active_connections']),
        blockedCount: asInt(item['blocked_count']),
        lastSeenAtMs: asInt(item['last_seen_at']),
        exits: exits,
        latestMatch: latestMatch,
        sampleDomain: asStr(item['sample_domain']),
        sampleIP: asStr(item['sample_ip']),
        sampleProcess: asStr(item['sample_process']),
        sampleSourceIP: asStr(item['sample_source_ip']),
      ),
    );
  }

  return TrafficInsightsSnapshot(
    coreRunning: data['core_running'] == true,
    dimension: asStr(data['dimension']),
    direction: asStr(data['direction']),
    summary: summary,
    rows: rows,
  );
}

class _OverviewEmpty extends StatelessWidget {
  const _OverviewEmpty({
    required this.message,
    required this.icon,
    this.sticker,
    this.swimming = false,
  });

  final String message;
  final IconData icon;
  final CreamSticker? sticker;
  final bool swimming;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 17, horizontal: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        spacing: 7,
        children: [
          if (sticker case final kind?)
            DesktopMotionLoop(
              active: swimming,
              duration: const Duration(milliseconds: 3700),
              builder: (_, phase, child) => Transform.translate(
                key: const ValueKey('dashboard-empty-fish'),
                offset: Offset(
                  .9 * math.sin(2 * math.pi * phase),
                  -.35 * (1 - math.cos(2 * math.pi * phase)),
                ),
                child: child,
              ),
              child: AckwrapCreamSticker(kind, width: 31),
            )
          else
            Icon(icon, size: 17, color: theme.colorScheme.outline),
          Flexible(
            child: Text(
              message,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.outline,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _FlowRow extends StatelessWidget {
  const _FlowRow({
    required this.compact,
    this.flow,
    this.showAction = false,
    this.onQuickRule,
  });

  final bool compact;
  final DesktopFlow? flow;
  final bool showAction;
  final VoidCallback? onQuickRule;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final t = AckwrapTokens.of(context);
    final data = flow;
    final columns = [
      if (!compact) (_FlowColumn.source, strings.source, data?.source, 3),
      (_FlowColumn.target, strings.objective, data?.target, 4),
      if (!compact)
        (
          _FlowColumn.outbound,
          strings.trafficInsightsOutboundRule,
          data?.outbound,
          4,
        ),
      (
        _FlowColumn.download,
        strings.download,
        data == null ? null : formatDashboardBytes(data.downloadBytes),
        2,
      ),
      (
        _FlowColumn.upload,
        strings.upload,
        data == null ? null : formatDashboardBytes(data.uploadBytes),
        2,
      ),
    ];
    Widget cell(_FlowColumn column, String heading, String? value) {
      final label = Text(
        data == null ? heading : (value == null || value.isEmpty ? '—' : value),
        textAlign:
            column == _FlowColumn.download || column == _FlowColumn.upload
            ? TextAlign.end
            : TextAlign.start,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodySmall?.copyWith(
          color: data == null ? colors.outline : colors.onSurface,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      );
      if (data != null &&
          column == (compact ? _FlowColumn.target : _FlowColumn.source)) {
        return Row(
          spacing: 3,
          children: [
            const AckwrapCreamSticker(CreamSticker.fish, width: 20),
            Expanded(child: label),
          ],
        );
      }
      if (column != _FlowColumn.outbound || value == null || value.isEmpty) {
        return label;
      }
      final pill = Align(
        alignment: AlignmentDirectional.centerStart,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
          decoration: BoxDecoration(
            color: t.inset,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 5,
            children: [
              Icon(
                Icons.circle,
                size: 6,
                color: value.toLowerCase() == 'direct' ? t.success : t.download,
              ),
              Flexible(child: label),
            ],
          ),
        ),
      );
      if (data == null || data.rule.isEmpty) return pill;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          pill,
          Text(
            data.rule,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelSmall?.copyWith(color: t.tertiary),
          ),
        ],
      );
    }

    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: data != null ? 42 : 0),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 7),
        child: Row(
          children: [
            for (final (column, heading, value, width) in columns)
              Expanded(
                flex: width,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  child: Tooltip(
                    message:
                        data != null && compact && column == _FlowColumn.target
                        ? strings.sourceExports(
                            (value ?? '—').toString(),
                            (data.source.isEmpty ? '—' : data.source)
                                .toString(),
                            (data.outbound.isEmpty ? '—' : data.outbound)
                                .toString(),
                          )
                        : data != null &&
                              column == _FlowColumn.outbound &&
                              data.rule.isNotEmpty
                        ? '${value ?? '—'} · ${data.rule}'
                        : value ?? heading,
                    excludeFromSemantics: data == null || !compact,
                    child: cell(column, heading, value),
                  ),
                ),
              ),
            if (showAction)
              SizedBox(
                width: 28,
                child: data != null && onQuickRule != null
                    ? IconButton(
                        tooltip: strings.quickRuleActionTooltip,
                        icon: const Icon(Icons.add_rounded, size: 15),
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 24,
                          minHeight: 24,
                        ),
                        onPressed: onQuickRule,
                      )
                    : const SizedBox.shrink(),
              ),
          ],
        ),
      ),
    );
  }
}

class _PolicyPanel extends StatefulWidget {
  const _PolicyPanel({super.key, required this.session});

  final DesktopSession session;

  @override
  State<_PolicyPanel> createState() => _PolicyPanelState();
}

class _PolicyPanelState extends State<_PolicyPanel> {
  bool _searching = false;
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final groups = session.groups;
    final term = _query.trim().toLowerCase();
    final visible = groups
        ?.where((g) => g.name.toLowerCase().contains(term))
        .toList();
    final running = session.runtime?.isRunning == true;
    return AckwrapCard(
      child: Padding(
        padding: const EdgeInsets.all(13),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 6,
          children: [
            Row(
              spacing: 7,
              children: [
                Tooltip(
                  message: strings.viewAllProxyGroups,
                  child: InkWell(
                    onTap: running
                        ? () => session.goTo(DesktopPage.groups)
                        : null,
                    child: _PanelLabel(
                      Icons.layers_outlined,
                      strings.proxyGroups,
                    ),
                  ),
                ),
                if (groups != null)
                  AckwrapStatusPill(label: '${groups.length}'),
                const AckwrapCreamSticker(CreamSticker.bag, width: 19),
                const Spacer(),
                IconButton(
                  tooltip: _searching
                      ? strings.disableGroupSearch
                      : strings.searchProxyGroup,
                  icon: Icon(
                    _searching ? Icons.close_rounded : Icons.search_rounded,
                    size: 16,
                  ),
                  style: _panelIconStyle,
                  onPressed: () => setState(() {
                    _searching = !_searching;
                    if (!_searching) _query = '';
                  }),
                ),
                IconButton(
                  tooltip: strings.openProxyGroupPanel,
                  icon: const Icon(Icons.open_in_full_rounded, size: 15),
                  style: _panelIconStyle,
                  onPressed: running
                      ? () => showDesktopProxyWorkbenchDialog(context, session)
                      : null,
                ),
              ],
            ),
            if (_searching)
              TextField(
                autofocus: true,
                onChanged: (value) => setState(() => _query = value),
                decoration: InputDecoration(hintText: strings.searchProxyGroup),
              ),
            DesktopMotionCue(
              trigger: (
                running,
                session.groupsError,
                visible == null
                    ? null
                    : Object.hashAll(visible.map((g) => (g.name, g.selected))),
              ),
              builder: DesktopMotion.fade,
              child: visible == null || visible.isEmpty
                  ? _OverviewEmpty(
                      icon: Icons.layers_outlined,
                      message: !running
                          ? strings.coreNotRunning
                          : session.groupsError != null
                          ? strings.proxyGroupNotAvailable
                          : visible == null && session.dashboardApi != null
                          ? strings.readingPolicyGroup
                          : term.isNotEmpty
                          ? strings.noProxyGroupMatching
                          : strings.noProxyGroupCurrentlyConfigured,
                    )
                  : ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: _listHeight(context, 230),
                      ),
                      child: ListView.separated(
                        primary: false,
                        shrinkWrap: true,
                        padding: EdgeInsets.zero,
                        itemCount: visible.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 6),
                        itemBuilder: (context, index) => DesktopProxyGroupRow(
                          group: visible[index],
                          mascot: index % 3 == 0
                              ? CreamSticker.panda
                              : CreamSticker.koala,
                          onTap: () => showDesktopProxyMembers(
                            context,
                            session,
                            visible[index],
                          ),
                        ),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
