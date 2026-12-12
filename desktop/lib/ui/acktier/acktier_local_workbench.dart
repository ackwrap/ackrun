part of 'acktier_page.dart';

enum _MeshTab {
  peers,
  overview,
  diagnostics,
  config,
  logs,
  center;

  String get label => switch (this) {
    peers => strings.ackTierPeersTab,
    overview => strings.ackTierOverviewTab,
    diagnostics => strings.ackTierDiagnosticsTab,
    config => strings.ackTierConfigTab,
    logs => strings.ackTierLogsTab,
    center => strings.ackTierCenter,
  };
}

// The toolkit opens path editors and menus on the host navigator. Captured
// themes follow those popups, even when the originating page is unmounted.
class _AckTierNodeDialogs extends InheritedTheme {
  const _AckTierNodeDialogs({required this.scope, required super.child});

  final SourceDialogScope scope;

  @override
  Widget wrap(BuildContext context, Widget child) {
    final route = ModalRoute.of(context);
    if (route is PopupRoute<dynamic>) scope.track(route);
    return _AckTierNodeDialogs(scope: scope, child: child);
  }

  @override
  bool updateShouldNotify(_AckTierNodeDialogs oldWidget) =>
      oldWidget.scope != scope;
}

class _AckTierLocalWorkbench extends StatefulWidget {
  const _AckTierLocalWorkbench({
    super.key,
    required this.api,
    required this.files,
    required this.visible,
    required this.refreshRevision,
  });

  final AckTierApi api;
  final AckTierFiles files;
  final bool visible;
  final int refreshRevision;

  @override
  State<_AckTierLocalWorkbench> createState() => _AckTierLocalWorkbenchState();
}

class _AckTierLocalWorkbenchState extends State<_AckTierLocalWorkbench>
    with SingleTickerProviderStateMixin {
  final _dialogs = SourceDialogScope();
  final _nodeDialogs = SourceDialogScope();
  late final _tabs = cockpit.TabController(
    length: _MeshTab.values.length,
    vsync: this,
  );
  late final _node = AckwrapNodeBackend(widget.api);
  final _telemetry = tier.NodeTelemetryBuffer();
  final _logWindow = _AckTierLogWindow();
  final _visited = <_MeshTab>{_MeshTab.peers};
  _MeshTab _tab = _MeshTab.peers;
  AckTierStatus? _status;
  Object? _loadError;
  Object? _actionError;
  Timer? _poll;
  int _generation = 0;
  int _enrollment = 0;
  bool _readingLogs = false;
  Object? _logError;
  bool _reading = false;
  bool _readAgain = false;
  bool _busy = false;
  String _target = '';
  String _lastUrl = '';
  String _lastTrustPath = '';

  @override
  void initState() {
    super.initState();
    _tabs.addListener(_switchTab);
    _refresh();
  }

  @override
  void didUpdateWidget(_AckTierLocalWorkbench oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.visible) {
      if (oldWidget.visible) _invalidate();
    } else if (!oldWidget.visible ||
        widget.refreshRevision != oldWidget.refreshRevision) {
      _refresh();
    }
  }

  void _switchTab() {
    final next = _MeshTab.values[_tabs.index];
    if (next == _tab) return;
    setState(() {
      if (_tab == _MeshTab.diagnostics) _target = '';
      _tab = next;
      _visited.add(next);
    });
    _loadLogs();
  }

  @override
  void dispose() {
    _invalidate();
    _tabs.dispose();
    _dialogs.dispose();
    super.dispose();
  }

  void _invalidate() {
    _generation++;
    _poll?.cancel();
    _reading = _readAgain = false;
    _node.clear();
    _nodeDialogs.dispose();
    _telemetry.resetTelemetry();
    _readingLogs = false;
    _target = '';
  }

  // Serialize status/overview reads. A write finishing during a poll needs
  // one more read, even if the outstanding response looks successful.
  Future<void> _refresh() async {
    if (!mounted || !widget.visible || _busy) return;
    if (_reading) {
      _readAgain = true;
      return;
    }
    _poll?.cancel();
    _reading = true;
    final generation = _generation;
    bool current() => mounted && generation == _generation;
    try {
      final status = await widget.api.status();
      if (!current()) return;
      _status = status;
      if (status.state == AckTierState.running &&
          !status.awaitingAuthorization) {
        await _node.refresh(current: () => current() && !_readAgain);
      } else {
        _node.clear();
      }
      if (!current()) return;
      _loadError = null;
    } catch (error) {
      if (!current()) return;
      _node.clear();
      _loadError = error;
    } finally {
      if (current()) {
        setState(() {
          _reading = false;
          if (_node.nodeStatus == null) {
            _nodeDialogs.dispose();
            _target = '';
            _telemetry.resetTelemetry();
          } else if (!_readAgain) {
            _telemetry.recordSample(_node.nodeStatus!);
          }
        });
        if (_readAgain) {
          _readAgain = false;
          unawaited(_refresh());
        } else {
          unawaited(_loadLogs());
          _poll = Timer(const Duration(seconds: 4), _refresh);
        }
      }
    }
  }

  bool get _showLogs =>
      widget.visible &&
      _status?.state != AckTierState.unsupported &&
      !_telemetry.paused &&
      (_tab == _MeshTab.logs ||
          (_tab == _MeshTab.overview && _node.nodeStatus != null));

  Future<void> _loadLogs() async {
    if (!_showLogs || _readingLogs || _busy) return;
    _readingLogs = true;
    final generation = _generation;
    try {
      final logs = await widget.api.logs();
      if (!mounted || generation != _generation || !_showLogs) return;
      setState(() {
        _telemetry.ingestDaemonLogs(_logWindow.update(logs));
        _logError = null;
      });
    } catch (error) {
      if (mounted && generation == _generation && _showLogs) {
        setState(() => _logError = error);
      }
    } finally {
      if (generation == _generation) _readingLogs = false;
    }
  }

  Future<void> _run(Future<AckTierStatus?> Function() operation) async {
    if (_busy || !widget.visible) return;
    setState(() {
      _invalidate();
      _busy = true;
      _actionError = null;
    });
    try {
      final status = await operation();
      if (mounted && status != null) _status = status;
    } catch (error) {
      if (mounted) _actionError = error;
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        unawaited(_refresh());
      }
    }
  }

  Future<AckTierStatus?> _start() async {
    if (_lastUrl.isEmpty) {
      try {
        _lastUrl = (await widget.api.preferences()).serverUrl;
      } on ApiException {
        // Manual enrollment is still possible without saved preferences.
      }
      if (!mounted || !widget.visible) return null;
    }
    return _dialogs.show<AckTierStatus>(
      context,
      (_) => _AckTierStartDialog(
        active: () => mounted,
        files: widget.files,
        initialUrl: _lastUrl,
        initialTrustPath: _lastTrustPath,
        start: (url, key, path, content) async {
          _lastUrl = url;
          _lastTrustPath = path;
          try {
            return await widget.api.start(
              serverUrl: url,
              authKey: key,
              trustPath: path,
              trustContent: content,
            );
          } on ApiException catch (error) {
            if (!mounted ||
                (error.code != null &&
                    error.code != 'ACKTIER_AWAITING_OWNER')) {
              rethrow;
            }
            final confirmed = await widget.api.status().onError<ApiException>(
              (_, _) => throw error,
            );
            if (error.code == 'ACKTIER_AWAITING_OWNER' ||
                confirmed.awaitingAuthorization ||
                confirmed.state == AckTierState.running &&
                    !confirmed.awaitingAuthorization) {
              return confirmed;
            }
            rethrow;
          }
        },
      ),
    );
  }

  void _enrollmentDeleted() {
    setState(() {
      _invalidate();
      _telemetry.reset();
      _logWindow.clear();
      _logError = null;
      _enrollment++;
      _lastUrl = _lastTrustPath = '';
      _status = null;
      _actionError = _loadError = null;
    });
    _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final status = _status;
    final state = status?.state;
    final pending = status?.awaitingAuthorization == true;
    final authorized = _node.nodeStatus != null;
    final label = switch (state) {
      _ when pending => strings.ackTierAwaitingApproval,
      AckTierState.running when authorized => strings.running,
      AckTierState.running ||
      AckTierState.reconnecting => strings.ackTierReconnecting,
      AckTierState.stopped => strings.stopped,
      AckTierState.error => strings.error,
      AckTierState.unsupported => strings.ackTierUnsupportedStatus,
      _ => _reading ? strings.checking : strings.unknown,
    };
    final mode = switch (status?.mode) {
      'standalone' => strings.ackTierStandalone,
      'shared' => strings.ackTierSharedTun,
      _ => '',
    };
    final running =
        state == AckTierState.running || state == AckTierState.reconnecting;
    final disabled = _busy || !widget.visible;
    final insets =
        WorkspacePageInsets.maybeOf(context) ??
        WorkspacePageInsets.forWidth(MediaQuery.sizeOf(context).width);
    return Column(
      key: const ValueKey('acktier-page'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: insets.copyWith(bottom: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 8,
            children: [
              tier.CockpitToolbar(
                leading: Wrap(
                  spacing: 10,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      strings.ackTierLocal,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    tier.CockpitStatusPill(
                      label: label,
                      dot: true,
                      tone: authorized
                          ? tier.PillTone.ok
                          : tier.PillTone.neutral,
                    ),
                    if (mode.isNotEmpty) Text(mode),
                    if (status != null && status.interfaceName.isNotEmpty)
                      SelectableText(status.interfaceName),
                  ],
                ),
                trailing: [
                  AckwrapActionButton(
                    label: strings.refresh,
                    icon: Icons.refresh_rounded,
                    onPressed: disabled
                        ? null
                        : () {
                            setState(() => _actionError = null);
                            _refresh();
                          },
                  ),
                  if (running)
                    AckwrapActionButton(
                      label: strings.ackTierRestart,
                      icon: Icons.restart_alt_rounded,
                      onPressed: disabled
                          ? null
                          : () => _run(widget.api.restart),
                    ),
                  if (running || state == AckTierState.error)
                    AckwrapActionButton(
                      label: strings.ackTierStop,
                      icon: Icons.stop_rounded,
                      onPressed: disabled ? null : () => _run(widget.api.stop),
                    ),
                  if (state == AckTierState.stopped ||
                      state == AckTierState.error)
                    AckwrapActionButton(
                      label: strings.ackTierStart,
                      icon: Icons.play_arrow_rounded,
                      variant: AckwrapButtonVariant.primary,
                      onPressed: disabled ? null : () => _run(_start),
                    ),
                ],
              ),
              if (_busy || (_reading && status == null))
                const LinearProgressIndicator(),
              if ((_actionError ?? _loadError) case final error?)
                _ackTierError(error)
              else if (pending)
                AckwrapNotice(message: strings.ackTierAwaitingOwner)
              else if (state == AckTierState.error)
                AckwrapNotice(
                  message: strings.ackTierRuntimeError,
                  isError: true,
                )
              else if (state == AckTierState.unsupported)
                Text(strings.ackTierUnsupported),
              tier.CockpitTabStrip(
                controller: _tabs,
                tabs: [
                  for (final tab in _MeshTab.values)
                    cockpit.Tab(text: tab.label),
                ],
              ),
            ],
          ),
        ),
        Expanded(
          child: IndexedStack(
            key: ValueKey(_enrollment),
            sizing: StackFit.expand,
            index: _tab.index,
            children: [
              for (final tab in _MeshTab.values)
                if (_visited.contains(tab))
                  TickerMode(
                    enabled: _tab == tab && widget.visible,
                    child: _page(tab),
                  )
                else
                  const SizedBox.shrink(),
            ],
          ),
        ),
      ],
    );
  }

  Widget _page(_MeshTab tab) {
    if (tab == _MeshTab.center) {
      return AdvancedToolScroll(
        children: [_AckTierCenterPanel(widget.api, widget.files)],
      );
    }
    if (_status?.state == AckTierState.unsupported) {
      return const SizedBox.shrink();
    }
    if (tab == _MeshTab.config) {
      return _AckTierConfig(
        api: widget.api,
        files: widget.files,
        status: _node.nodeStatus,
        busy: _busy || !widget.visible,
        onSaved: (url) {
          _lastUrl = url;
          _refresh();
        },
        onDeleted: _enrollmentDeleted,
      );
    }
    if (tab == _MeshTab.logs) {
      return _withLogError(
        LayoutBuilder(
          builder: (context, size) {
            final compact =
                size.maxWidth < MediaQuery.textScalerOf(context).scale(580);
            return tier.LocalNodeLogsTab(
              entries: compact
                  ? _telemetry.logs.map(_compactLog).toList()
                  : _telemetry.logs,
              paused: _telemetry.paused,
              onTogglePause: () {
                setState(() => _telemetry.paused = !_telemetry.paused);
                _loadLogs();
              },
              onClear: () => setState(() {
                _logWindow.clear();
                _telemetry.clearLogs();
              }),
            );
          },
        ),
      );
    }
    final status = _node.nodeStatus;
    if (status == null) {
      if (_loadError != null ||
          _status == null ||
          _busy ||
          _status!.awaitingAuthorization ||
          _status!.state == AckTierState.error) {
        return const SizedBox.shrink();
      }
      return AckwrapEmptyState(
        message: strings.ackTierNotAuthorized,
        icon: Icons.hub_outlined,
      );
    }
    return _AckTierNodeDialogs(
      scope: _nodeDialogs,
      child: _nodePage(tab, status),
    );
  }

  Widget _nodePage(_MeshTab tab, tier.Json status) {
    if (tab == _MeshTab.peers) {
      return tier.LocalNodePeersTab(
        client: _node,
        status: status,
        mesh: _node.meshStatus,
        capabilities: AckwrapNodeBackend.capabilities,
        onRefresh: _refresh,
      );
    }
    if (tab == _MeshTab.overview) {
      return _withLogError(
        tier.LocalNodeOverview(
          status: status,
          apiUrl: 'Ackwrap',
          busy: _busy,
          showExitControls: false,
          onRefresh: _refresh,
          onPing: _node.ping,
          onOpenLogs: () => _tabs.animateTo(_MeshTab.logs.index),
          onOpenConfig: () => _tabs.animateTo(_MeshTab.config.index),
          onOpenDiagnostics: (target) {
            _target = target;
            _tabs.animateTo(_MeshTab.diagnostics.index);
          },
          rxSeries: _telemetry.rxSeries,
          txSeries: _telemetry.txSeries,
          events: _telemetry.recentOverviewEvents(),
        ),
      );
    }
    return tier.LocalNodeDiagnosticsTab(
      client: _node,
      status: status,
      capabilities: AckwrapNodeBackend.capabilities,
      initialTarget: _target,
      onRefresh: _refresh,
    );
  }

  Widget _withLogError(Widget child) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (_logError != null) _ackTierError(_logError),
      Expanded(child: child),
    ],
  );
}
