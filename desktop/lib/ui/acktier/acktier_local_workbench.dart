part of 'acktier_page.dart';

enum _MeshTab {
  overview(Icons.dashboard_outlined),
  peers(Icons.hub_outlined),
  policy(Icons.verified_user_outlined),
  diagnostics(Icons.monitor_heart_outlined),
  config(Icons.settings_outlined),
  logs(Icons.description_outlined);

  const _MeshTab(this.icon);

  final IconData icon;

  String get label => switch (this) {
    overview => strings.ackTierOverviewTab,
    peers => strings.ackTierPeersTab,
    policy => strings.ackTierPolicy,
    diagnostics => strings.ackTierDiagnosticsTab,
    config => strings.ackTierConfigTab,
    logs => strings.ackTierLogsTab,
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

class _AckTierLocalWorkbenchState extends State<_AckTierLocalWorkbench> {
  final _dialogs = SourceDialogScope();
  final _nodeDialogs = SourceDialogScope();
  late final _node = AckwrapNodeBackend(widget.api, runP2PStart: _runP2PStart);
  final _telemetry = tier.NodeTelemetryBuffer();
  final _logWindow = _AckTierLogWindow();
  final _visited = {_MeshTab.values.first};
  _MeshTab _tab = _MeshTab.values.first;
  AckTierStatus? _status;
  AckTierTrustedNodeStatus? _trustedStatus;
  List<AckTierDevice>? _hostCenterDevices;
  bool _hostCenterAvailable = false;
  bool _authProbed = false;
  bool _probeAgain = false;
  AckwrapTrustedNodeDriver? _trustedDriverCache;
  String _trustedDriverUrl = '';
  Object? _loadError;
  Object? _actionError;
  Timer? _poll;
  int _generation = 0;
  int _enrollment = 0;
  int _policyRefresh = 0;
  bool _readingLogs = false;
  Object? _logError;
  bool _reading = false;
  bool _readAgain = false;
  bool _busy = false;
  String _target = '';
  String _lastUrl = '';
  String _lastTrustPath = '';

  bool get _isTrustedSigner =>
      _trustedStatus?.supported == true && _trustedStatus?.paired == true;

  bool get _isP2PActive => _status?.p2p?['enabled'] == true;

  bool get _isP2PAdmin => _isP2PActive && _status?.p2p?['isAdmin'] == true;

  bool get _isHostCenterAvailable =>
      !_isTrustedSigner && !_isP2PActive && _hostCenterAvailable;

  bool get _canManagePolicy =>
      _isTrustedSigner || _isP2PAdmin || _isHostCenterAvailable;

  AckwrapTrustedNodeDriver _driverFor(AckTierTrustedNodeStatus trusted) {
    final current = _trustedDriverCache;
    if (current != null && _trustedDriverUrl == trusted.serverUrl) {
      return current;
    }
    _trustedDriverUrl = trusted.serverUrl;
    return _trustedDriverCache = AckwrapTrustedNodeDriver(
      widget.api,
      initialServerUrl: trusted.serverUrl,
      initialVersionText: trusted.versionText,
    );
  }

  void _reconcilePolicyTabAccess() {
    if (!_canManagePolicy) {
      _visited.remove(_MeshTab.policy);
      if (_tab == _MeshTab.policy) {
        _tab = _MeshTab.overview;
        _visited.add(_MeshTab.overview);
      }
    }
  }

  @override
  void initState() {
    super.initState();
    _refresh(probeAuth: true);
  }

  @override
  void didUpdateWidget(_AckTierLocalWorkbench oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.visible) {
      if (oldWidget.visible) _invalidate();
    } else if (!oldWidget.visible ||
        widget.refreshRevision != oldWidget.refreshRevision) {
      _refresh(probeAuth: true);
    }
  }

  void _switchTab(_MeshTab next) {
    if (next == _MeshTab.policy && !_canManagePolicy) {
      next = _MeshTab.overview;
    }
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
    _dialogs.dispose();
    super.dispose();
  }

  void _invalidate() {
    _generation++;
    _poll?.cancel();
    _reading = _readAgain = _probeAgain = false;
    _node.clear();
    _nodeDialogs.dispose();
    _telemetry.resetTelemetry();
    _readingLogs = false;
    _target = '';
  }

  // Serialize status/overview reads. A write finishing during a poll needs
  // one more read, even if the outstanding response looks successful.
  Future<void> _refresh({bool probeAuth = false}) async {
    if (!mounted || !widget.visible || _busy) return;
    if (_reading) {
      _readAgain = true;
      if (probeAuth) _probeAgain = true;
      return;
    }
    _poll?.cancel();
    _reading = true;
    final shouldProbe = probeAuth || !_authProbed;
    final generation = _generation;
    var statusReceived = false;
    bool current() => mounted && generation == _generation;
    try {
      final statusFuture = widget.api.status();
      final Future<AckTierTrustedNodeStatus>? trustedFuture = shouldProbe
          ? widget.api.trustedNodeStatus().then<AckTierTrustedNodeStatus>(
              (value) => value,
              onError: (_) => (
                supported: false,
                paired: false,
                versionText: '',
                version: 0,
                expiresAt: null,
                serverUrl: '',
                policy: null,
                trust: null,
                trustJson: null,
              ),
            )
          : null;
      final Future<List<AckTierDevice>?>? devicesFuture =
          shouldProbe && !_isTrustedSigner && !_isP2PActive
          ? widget.api.devices().then<List<AckTierDevice>?>(
              (value) => value,
              onError: (_) => null,
            )
          : null;

      final status = await statusFuture;
      if (!current()) return;
      statusReceived = true;
      if (_status == null) {
        setState(() => _status = status);
      } else {
        _status = status;
      }

      if (shouldProbe) {
        final trusted = await trustedFuture!;
        final devices =
            !(trusted.supported && trusted.paired) &&
                status.p2p?['enabled'] != true &&
                devicesFuture != null
            ? await devicesFuture
            : null;
        if (!current()) return;
        _trustedStatus = trusted;
        _hostCenterDevices = devices;
        _hostCenterAvailable = devices != null;
        _authProbed = true;
      }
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
      if (!statusReceived) _status = null;
      _node.clear();
      _loadError = error;
    } finally {
      if (current()) {
        setState(() {
          _reading = false;
          _reconcilePolicyTabAccess();
          if (_node.nodeStatus == null) {
            _nodeDialogs.dispose();
            _target = '';
            _telemetry.resetTelemetry();
          } else if (!_readAgain) {
            _telemetry.recordSample(_node.nodeStatus!);
          }
        });
        if (_readAgain) {
          final nextProbe = _probeAgain;
          _readAgain = false;
          _probeAgain = false;
          unawaited(_refresh(probeAuth: nextProbe));
        } else {
          unawaited(_loadLogs());
          _poll = Timer(const Duration(seconds: 4), _refresh);
        }
      }
    }
  }

  bool get _showLogs =>
      widget.visible &&
      _tab == _MeshTab.logs &&
      _status?.state != AckTierState.unsupported &&
      !_telemetry.paused;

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
      if (mounted && status != null) {
        _status = status;
        _reconcilePolicyTabAccess();
      }
    } catch (error) {
      if (mounted) _actionError = error;
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _reconcilePolicyTabAccess();
        });
        unawaited(_refresh(probeAuth: true));
      }
    }
  }

  Future<tier.Json> _runP2PStart(
    Future<tier.Json> Function(bool replace) start,
  ) async {
    if (!mounted ||
        _busy ||
        !widget.visible ||
        _status == null ||
        (_status!.mode.isNotEmpty && _status!.p2p == null)) {
      throw tier.AppFailure('ackwrap', strings.ackTierP2PConflict);
    }
    final network = _status!.p2p?['networkId'];
    final saved = _status!.p2pSaved;
    final replace = saved || network != null;
    if (replace) {
      final confirmed = await _dialogs.show<bool>(
        context,
        (_) => AdvancedEditDialog<bool>(
          title: strings.ackTierP2PReplace,
          label: strings.ackTierP2PReplace,
          active: () => mounted && widget.visible,
          variant: AckwrapButtonVariant.danger,
          content: (_) => Text(strings.ackTierP2PReplaceHint),
          submit: () async => true,
        ),
      );
      final current = _status;
      if (confirmed != true ||
          !mounted ||
          !widget.visible ||
          _busy ||
          current == null ||
          current.p2pSaved != saved ||
          (current.mode.isNotEmpty && current.p2p == null) ||
          current.p2p?['networkId'] != network) {
        throw tier.AppFailure('ackwrap', strings.ackTierP2PKept);
      }
    }
    setState(() {
      _invalidate();
      _busy = true;
      _actionError = null;
    });
    try {
      return await start(replace);
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        unawaited(_refresh(probeAuth: true));
      }
    }
  }

  Future<void> _handleTrustedPaired(String serverUrl) async {
    _lastUrl = serverUrl;
    if (_status?.state == AckTierState.stopped ||
        _status?.state == AckTierState.error) {
      try {
        _status = await widget.api.start(
          serverUrl: serverUrl,
          authKey: '',
          trustPath: '',
        );
      } on ApiException catch (error) {
        if (mounted) {
          AckwrapToastHost.show(context, error.message);
        }
      }
    }
    await _refresh(probeAuth: true);
    if (!mounted) return;
    _ackTierSuccess(context, strings.ackTierTrustedPairedSuccess);
    if (_canManagePolicy) {
      _switchTab(_MeshTab.policy);
    }
  }

  Future<AckTierStatus?> _start([String? url]) async {
    if (url == null && _status?.p2pSaved == true) return widget.api.resumeP2P();
    if (url == null && _lastUrl.isEmpty) {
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
        initialUrl: url ?? _lastUrl,
        initialTrustPath: url == null || url == _lastUrl ? _lastTrustPath : '',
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
      _trustedStatus = null;
      _trustedDriverCache = null;
      _trustedDriverUrl = '';
      _hostCenterDevices = null;
      _hostCenterAvailable = false;
      _authProbed = false;
      _tab = _MeshTab.overview;
      _visited
        ..clear()
        ..add(_MeshTab.overview);
      _actionError = _loadError = null;
    });
    _refresh(probeAuth: true);
  }

  void _p2pDeleted() {
    setState(() {
      _visited.remove(_MeshTab.policy);
      _tab = _MeshTab.overview;
      _visited.add(_MeshTab.overview);
    });
    _refresh(probeAuth: true);
  }

  void _manualRefresh() {
    setState(() {
      _actionError = null;
      if (_tab == _MeshTab.policy) _policyRefresh++;
    });
    _refresh(probeAuth: true);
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
    final address = _node.nodeStatus?['ipv4'];
    final canManagePolicy = _canManagePolicy;
    final visibleTabs = [
      for (final tab in _MeshTab.values)
        if (tab != _MeshTab.policy || canManagePolicy) tab,
    ];
    final compact = _ackTierCompact(context);
    final summary = [
      if (address is String && address.isNotEmpty)
        address
      else if (mode.isNotEmpty)
        mode,
      if (status != null && status.interfaceName.isNotEmpty)
        status.interfaceName,
    ].join(' · ');

    return Column(
      key: const ValueKey('acktier-page'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: insets.copyWith(bottom: compact ? 6 : 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: compact ? 6 : 8,
            children: [
              if (compact) ...[
                Row(
                  key: const ValueKey('acktier-toolbar'),
                  spacing: 6,
                  children: [
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 136),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: AlignmentDirectional.centerStart,
                        child: tier.CockpitStatusPill(
                          label: label,
                          dot: true,
                          compact: true,
                          tone: authorized
                              ? tier.PillTone.ok
                              : tier.PillTone.neutral,
                        ),
                      ),
                    ),
                    Expanded(
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        spacing: 6,
                        children: [
                          if (summary.isEmpty)
                            const SizedBox.shrink()
                          else
                            Flexible(
                              child: Text(
                                summary,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ),
                          Flexible(
                            flex: 3,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              spacing: 6,
                              children: [
                                AckwrapIconAction(
                                  label: strings.refresh,
                                  icon: Icons.refresh_rounded,
                                  size: AckwrapButtonSize.toolbar,
                                  onPressed: disabled ? null : _manualRefresh,
                                ),
                                if (running || state == AckTierState.error)
                                  Flexible(
                                    child: AckwrapActionButton(
                                      label: strings.ackTierStop,
                                      icon: Icons.stop_rounded,
                                      size: AckwrapButtonSize.toolbar,
                                      onPressed: disabled
                                          ? null
                                          : () => _run(widget.api.stop),
                                    ),
                                  ),
                                if (state == AckTierState.stopped ||
                                    state == AckTierState.error)
                                  Flexible(
                                    child: AckwrapActionButton(
                                      label: status?.p2pSaved == true
                                          ? strings.ackTierP2PResume
                                          : strings.ackTierStart,
                                      icon: Icons.play_arrow_rounded,
                                      size: AckwrapButtonSize.toolbar,
                                      variant: AckwrapButtonVariant.primary,
                                      onPressed: disabled
                                          ? null
                                          : () => _run(_start),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                Semantics(
                  container: true,
                  explicitChildNodes: true,
                  label: strings.ackTierPage,
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: AckwrapTabStrip(
                      key: const ValueKey('acktier-tabs'),
                      selected: visibleTabs.indexOf(_tab),
                      wrap: false,
                      children: [
                        for (final tab in visibleTabs)
                          AckwrapChoice(
                            key: ValueKey('acktier-tab-${tab.name}'),
                            label: tab.label,
                            icon: tab.icon,
                            tab: true,
                            selected: tab == _tab,
                            onPressed: () => _switchTab(tab),
                          ),
                      ],
                    ),
                  ),
                ),
              ] else
                tier.CockpitToolbar(
                  key: const ValueKey('acktier-toolbar'),
                  leading: Semantics(
                    container: true,
                    explicitChildNodes: true,
                    label: strings.ackTierPage,
                    child: AckwrapTabStrip(
                      key: const ValueKey('acktier-tabs'),
                      selected: visibleTabs.indexOf(_tab),
                      wrap: true,
                      children: [
                        for (final tab in visibleTabs)
                          AckwrapChoice(
                            key: ValueKey('acktier-tab-${tab.name}'),
                            label: tab.label,
                            icon: tab.icon,
                            tab: true,
                            selected: tab == _tab,
                            onPressed: () => _switchTab(tab),
                          ),
                      ],
                    ),
                  ),
                  trailing: [
                    tier.CockpitStatusPill(
                      label: label,
                      dot: true,
                      compact: true,
                      tone: authorized
                          ? tier.PillTone.ok
                          : tier.PillTone.neutral,
                    ),
                    if (mode.isNotEmpty) Text(mode),
                    if (status != null && status.interfaceName.isNotEmpty)
                      SelectableText(status.interfaceName),
                    if (address is String && address.isNotEmpty)
                      SelectableText(address),
                    AckwrapActionButton(
                      label: strings.refresh,
                      icon: Icons.refresh_rounded,
                      onPressed: disabled ? null : _manualRefresh,
                    ),
                    if (running || state == AckTierState.error)
                      AckwrapActionButton(
                        label: strings.ackTierStop,
                        icon: Icons.stop_rounded,
                        onPressed: disabled
                            ? null
                            : () => _run(widget.api.stop),
                      ),
                    if (state == AckTierState.stopped ||
                        state == AckTierState.error)
                      AckwrapActionButton(
                        label: status?.p2pSaved == true
                            ? strings.ackTierP2PResume
                            : strings.ackTierStart,
                        icon: Icons.play_arrow_rounded,
                        variant: AckwrapButtonVariant.primary,
                        onPressed: disabled ? null : () => _run(_start),
                      ),
                  ],
                ),
              if ((_actionError ?? _loadError) case final error?)
                _ackTierError(error)
              else if (pending)
                AckwrapNotice(
                  message: status?.p2p != null
                      ? strings.ackTierP2PWaiting
                      : strings.ackTierAwaitingOwner,
                )
              else if (state == AckTierState.error)
                AckwrapNotice(
                  message: strings.ackTierRuntimeError,
                  isError: true,
                )
              else if (state == AckTierState.unsupported)
                Text(strings.ackTierUnsupported),
            ],
          ),
        ),
        Expanded(
          child: tier.AckTierWorkbenchLayout(
            maxWidth: double.infinity,
            padding: insets,
            child: IndexedStack(
              key: ValueKey(_enrollment),
              sizing: StackFit.expand,
              index: _tab.index,
              children: [
                for (final tab in _MeshTab.values)
                  if (_visited.contains(tab) &&
                      (tab != _MeshTab.policy || canManagePolicy))
                    TickerMode(
                      enabled: _tab == tab && widget.visible,
                      child: _page(tab),
                    )
                  else
                    const SizedBox.shrink(),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _page(_MeshTab tab) {
    if (tab == _MeshTab.policy) {
      if (_isP2PAdmin) {
        return _AckTierP2PPolicyPanel(
          api: widget.api,
          backend: _node,
          p2pStatus: _status?.p2p,
          nodeStatus: _node.nodeStatus,
          refreshRevision: widget.refreshRevision + _policyRefresh,
          onRefreshWorkbench: () => _refresh(probeAuth: true),
        );
      }
      if (_isTrustedSigner) {
        final trusted = _trustedStatus!;
        final driver = _driverFor(trusted);
        final version = trusted.version > 0
            ? trusted.version
            : (trusted.versionText.isNotEmpty && trusted.versionText != '0'
                  ? 1
                  : 0);
        return tier.TrustedAclStudio(
          identity: tier.TrustedNodeIdentity(
            directory: driver.directory,
            version: version,
            publicKey: trusted.trust?['publicKey'] as String?,
            centerUrl: trusted.serverUrl.isEmpty ? null : trusted.serverUrl,
          ),
          centerUrl: trusted.serverUrl.isEmpty ? null : trusted.serverUrl,
          driver: driver,
          status: _node.nodeStatus,
          initialPolicy: trusted.policy,
          showExitInfo: false,
          visible: _tab == _MeshTab.policy && widget.visible,
          onPolicyPublished: () => _refresh(probeAuth: true),
        );
      }
      if (_isHostCenterAvailable) {
        return _AckTierCenterPanel(
          api: widget.api,
          files: widget.files,
          status: _node.nodeStatus,
          initialDevices: _hostCenterDevices,
          refreshRevision: widget.refreshRevision + _policyRefresh,
        );
      }
      return const SizedBox.shrink();
    }
    if (_status?.state == AckTierState.unsupported) {
      return const SizedBox.shrink();
    }
    if (tab == _MeshTab.config) {
      return _AckTierConfig(
        api: widget.api,
        backend: _node,
        trustedStatus: _trustedStatus,
        onTrustedPaired: _handleTrustedPaired,
        onOpenPolicy: _canManagePolicy
            ? () => _switchTab(_MeshTab.policy)
            : null,
        onRefresh: () => _refresh(probeAuth: true),
        onResumeP2P: () => _run(widget.api.resumeP2P),
        files: widget.files,
        status: _node.nodeStatus,
        runtime: _status,
        busy: _busy || !widget.visible || _status == null,
        onJoin: switch (_status?.state) {
          AckTierState.stopped ||
          AckTierState.error => (url) => _run(() => _start(url)),
          _ => null,
        },
        onRestart: switch (_status?.state) {
          AckTierState.running ||
          AckTierState.reconnecting => () => _run(widget.api.restart),
          _ => null,
        },
        onSaved: (url) {
          if (url != _lastUrl) _lastTrustPath = '';
          _lastUrl = url;
          _refresh(probeAuth: true);
        },
        onDeleted: _enrollmentDeleted,
        onP2PDeleted: _p2pDeleted,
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
    final canManage = _canManagePolicy;
    if (tab == _MeshTab.peers) {
      return tier.LocalNodePeersTab(
        client: _node,
        status: status,
        mesh: _node.meshStatus,
        showExitInfo: false,
        capabilities: AckwrapNodeBackend.capabilities,
        onManageNetwork: canManage ? () => _switchTab(_MeshTab.policy) : null,
        onRefresh: _refresh,
      );
    }
    if (tab == _MeshTab.overview) {
      return tier.LocalNodeOverview(
        status: status,
        apiUrl: 'Ackwrap',
        busy: _busy,
        showExitInfo: false,
        onRefresh: _refresh,
        onPing: _node.ping,
        onOpenConfig: () => _switchTab(_MeshTab.config),
        onOpenPolicy: canManage ? () => _switchTab(_MeshTab.policy) : null,
        onOpenDiagnostics: (target) {
          _target = target;
          _switchTab(_MeshTab.diagnostics);
        },
        rxSeries: _telemetry.rxSeries,
        txSeries: _telemetry.txSeries,
        showRecentEvents: false,
        events: const [],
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
