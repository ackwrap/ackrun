part of 'acktier_page.dart';

enum _AckTierLocalTab {
  peers,
  diagnostics,
  config,
  logs;

  String get label => switch (this) {
    peers => strings.ackTierOverviewTab,
    diagnostics => strings.ackTierDiagnosticsTab,
    config => strings.ackTierConfigTab,
    logs => strings.ackTierLogsTab,
  };
}

class _AckTierLocalWorkbench extends StatefulWidget {
  const _AckTierLocalWorkbench({
    required this.api,
    required this.files,
    required this.tab,
    required this.onTabChanged,
    required this.busy,
    required this.onStatusUpdated,
  });

  final AckTierApi api;
  final AckTierFiles files;
  final _AckTierLocalTab tab;
  final ValueChanged<_AckTierLocalTab> onTabChanged;
  final bool busy;
  final ValueChanged<AckTierStatus> onStatusUpdated;

  @override
  State<_AckTierLocalWorkbench> createState() => _AckTierLocalWorkbenchState();
}

class _AckTierLocalWorkbenchState extends State<_AckTierLocalWorkbench> {
  final _dialogs = SourceDialogScope();

  AckTierOverview? _overview;
  bool _loadingOverview = false;
  Object? _workbenchError;
  bool _peerBusy = false;

  final _pingTarget = TextEditingController();
  AckTierPingResult? _pingResult;
  bool _pingBusy = false;

  AckTierNetCheckResult? _netCheck;
  bool _netCheckBusy = false;

  final _dnsQuery = TextEditingController();
  AckTierDnsResult? _dnsResult;
  bool _dnsBusy = false;

  String _logsText = '';
  bool _loadingLogs = false;

  bool _loadingPrefs = false;
  bool _dirtyConfig = false;
  bool _applyingPrefs = false;
  bool _savingConfig = false;
  bool _ownerTrustConfigured = false;
  final _serverUrl = TextEditingController();
  final _hostname = TextEditingController();
  final _tlsCaFile = TextEditingController();
  final _relayMaxMbps = TextEditingController(text: '0');
  String _relayMode = 'off';
  bool _allowInsecureHttp = false;
  bool _enableUpnp = true;
  bool _enableLanDiscovery = true;
  final Map<String, bool> _listenerEnabled = {
    'udp': true,
    'hy2': false,
    'anytls': false,
    'tcp': false,
  };
  final Map<String, TextEditingController> _listenerAddr = {
    'udp': TextEditingController(text: '0.0.0.0:0'),
    'hy2': TextEditingController(text: '0.0.0.0:0'),
    'anytls': TextEditingController(text: '0.0.0.0:0'),
    'tcp': TextEditingController(text: '0.0.0.0:0'),
  };

  @override
  void initState() {
    super.initState();
    for (final c in [_serverUrl, _hostname, _tlsCaFile, _relayMaxMbps]) {
      c.addListener(_markDirty);
    }
    for (final c in _listenerAddr.values) {
      c.addListener(_markDirty);
    }
    unawaited(_loadOverview());
    unawaited(_loadPreferences());
  }

  void _markDirty() {
    if (!_applyingPrefs) {
      _dirtyConfig = true;
    }
  }

  @override
  void dispose() {
    _dialogs.dispose();
    _pingTarget.dispose();
    _dnsQuery.dispose();
    _serverUrl.dispose();
    _hostname.dispose();
    _tlsCaFile.dispose();
    _relayMaxMbps.dispose();
    for (final c in _listenerAddr.values) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _AckTierLocalWorkbench oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tab != widget.tab) {
      if (widget.tab == _AckTierLocalTab.logs && _logsText.isEmpty) {
        unawaited(_loadLogs());
      } else if (widget.tab == _AckTierLocalTab.config) {
        unawaited(_loadPreferences());
      } else if (widget.tab == _AckTierLocalTab.peers) {
        unawaited(_loadOverview());
      }
    }
  }

  Future<void> _loadOverview() async {
    if (_loadingOverview) return;
    setState(() => _loadingOverview = true);
    try {
      final result = await widget.api.overview();
      if (!mounted) return;
      setState(() {
        _overview = result;
        _workbenchError = null;
      });
    } on ApiException {
      // Older fixtures or stopped backend may omit overview telemetry.
    } finally {
      if (mounted) setState(() => _loadingOverview = false);
    }
  }

  Future<void> _loadPreferences() async {
    if (_loadingPrefs) return;
    setState(() => _loadingPrefs = true);
    try {
      final prefs = await widget.api.preferences();
      if (!mounted || _dirtyConfig) return;
      setState(() {
        _applyingPrefs = true;
        _serverUrl.text = prefs.serverUrl;
        _hostname.text = prefs.hostname;
        _tlsCaFile.text = prefs.tlsCaFile;
        _relayMode = prefs.relayMode;
        _relayMaxMbps.text = prefs.relayMaxMbps == prefs.relayMaxMbps.roundToDouble()
            ? prefs.relayMaxMbps.round().toString()
            : prefs.relayMaxMbps.toString();
        _allowInsecureHttp = prefs.allowInsecureHttp;
        _enableUpnp = prefs.enableUpnp;
        _enableLanDiscovery = prefs.enableLanDiscovery;
        _ownerTrustConfigured = prefs.ownerTrustConfigured;
        _applyListener('udp', prefs.listeners.udp);
        _applyListener('hy2', prefs.listeners.hy2);
        _applyListener('anytls', prefs.listeners.anytls);
        _applyListener('tcp', prefs.listeners.tcp);
        _applyingPrefs = false;
      });
    } on ApiException {
      // Preserve form inputs if preferences endpoint is unavailable in fixture.
    } finally {
      if (mounted) setState(() => _loadingPrefs = false);
    }
  }

  void _applyListener(String protocol, String value) {
    final trimmed = value.trim();
    _listenerEnabled[protocol] = trimmed.isNotEmpty;
    _listenerAddr[protocol]!.text = trimmed.isNotEmpty ? trimmed : '0.0.0.0:0';
  }

  AckTierTransportListeners _collectListeners() => (
    udp: _listenerEnabled['udp'] == true
        ? (_listenerAddr['udp']!.text.trim().isEmpty
              ? '0.0.0.0:0'
              : _listenerAddr['udp']!.text.trim())
        : '',
    hy2: _listenerEnabled['hy2'] == true
        ? (_listenerAddr['hy2']!.text.trim().isEmpty
              ? '0.0.0.0:0'
              : _listenerAddr['hy2']!.text.trim())
        : '',
    anytls: _listenerEnabled['anytls'] == true
        ? (_listenerAddr['anytls']!.text.trim().isEmpty
              ? '0.0.0.0:0'
              : _listenerAddr['anytls']!.text.trim())
        : '',
    tcp: _listenerEnabled['tcp'] == true
        ? (_listenerAddr['tcp']!.text.trim().isEmpty
              ? '0.0.0.0:0'
              : _listenerAddr['tcp']!.text.trim())
        : '',
  );

  Future<void> _saveUnifiedConfig() async {
    if (_savingConfig || widget.busy) return;
    final relayMax = double.tryParse(_relayMaxMbps.text.trim()) ?? 0;
    setState(() {
      _savingConfig = true;
      _workbenchError = null;
    });
    try {
      await widget.api.saveTransportListeners(_collectListeners());
      final saved = await widget.api.savePreferences(
        serverUrl: _serverUrl.text.trim(),
        hostname: _hostname.text.trim(),
        tlsCaFile: _tlsCaFile.text.trim(),
        allowInsecureHttp: _allowInsecureHttp,
        enableUpnp: _enableUpnp,
        enableLanDiscovery: _enableLanDiscovery,
        relayMode: _relayMode,
        relayMaxMbps: relayMax < 0 ? 0 : relayMax,
      );
      if (!mounted) return;
      setState(() {
        _dirtyConfig = false;
        _serverUrl.text = saved.serverUrl;
        _hostname.text = saved.hostname;
        _tlsCaFile.text = saved.tlsCaFile;
        _ownerTrustConfigured = saved.ownerTrustConfigured;
      });
      _ackTierSuccess(context, strings.ackTierConfigSaved);
    } catch (error) {
      if (mounted) setState(() => _workbenchError = error);
    } finally {
      if (mounted) setState(() => _savingConfig = false);
    }
  }

  Future<void> _importTrust() async {
    final saved = await _dialogs.show<bool>(
      context,
      (_) => _AckTierTrustDialog(
        active: () => mounted,
        files: widget.files,
        onSave: widget.api.saveOwnerTrust,
      ),
    );
    if (mounted && saved == true) {
      setState(() => _ownerTrustConfigured = true);
      _ackTierSuccess(context, strings.ackTierTrustSaved);
    }
  }

  Future<void> _deleteEnrollment() async {
    final deleted = await _dialogs.show<bool>(
      context,
      (_) => AdvancedEditDialog<bool>(
        title: strings.ackTierDeleteEnrollment,
        label: strings.delete,
        active: () => mounted,
        variant: AckwrapButtonVariant.danger,
        content: (_) => Text(strings.ackTierDeleteEnrollmentHint),
        submit: () async {
          await widget.api.deleteEnrollment();
          final status = await widget.api.status();
          if (mounted) widget.onStatusUpdated(status);
          return true;
        },
      ),
    );
    if (!mounted || deleted != true) return;
    setState(() {
      _serverUrl.text = '';
      _hostname.text = '';
      _ownerTrustConfigured = false;
      _workbenchError = null;
    });
    await _loadOverview();
    if (mounted) _ackTierSuccess(context, strings.ackTierEnrollmentDeleted);
  }

  Future<void> _updatePeerPath(
    Future<void> Function() save,
    String successMessage,
  ) async {
    if (_peerBusy) return;
    setState(() {
      _peerBusy = true;
      _workbenchError = null;
    });
    try {
      await save();
      await _loadOverview();
      if (mounted) _ackTierSuccess(context, successMessage);
    } catch (error) {
      if (mounted) setState(() => _workbenchError = error);
    } finally {
      if (mounted) setState(() => _peerBusy = false);
    }
  }

  Widget _peerRelayPicker(AckTierPeer peer, List<AckTierPeer> peers) {
    final directLocked = const [
      'udp',
      'hy2',
      'anytls',
      'tcp',
    ].contains(peer.peerTransport);
    final candidates = peers.where(
      (candidate) =>
          candidate.nodePublicKey.isNotEmpty &&
          candidate.nodePublicKey != peer.nodePublicKey &&
          ((candidate.online && candidate.canRelay) ||
              candidate.nodePublicKey == peer.peerRelay),
    );
    return DropdownButton<String>(
      key: ValueKey('peer-relay-${peer.name}'),
      value: peer.peerRelay,
      hint: Text(strings.ackTierPeerRelay),
      items: [
        DropdownMenuItem(value: 'auto', child: Text(strings.automatic)),
        for (final candidate in candidates)
          DropdownMenuItem(
            value: candidate.nodePublicKey,
            enabled: !directLocked && candidate.online && candidate.canRelay,
            child: Text(
              candidate.name.isEmpty ? candidate.ipv4 : candidate.name,
            ),
          ),
        if (peer.peerRelay != 'auto' &&
            !candidates.any(
              (candidate) => candidate.nodePublicKey == peer.peerRelay,
            ))
          DropdownMenuItem(
            value: peer.peerRelay,
            enabled: false,
            child: Text(strings.ackTierPeerRelayUnavailable),
          ),
      ],
      onChanged: _peerBusy
          ? null
          : (relay) {
              if (relay == null || relay == peer.peerRelay) return;
              unawaited(
                _updatePeerPath(
                  () => widget.api.setPeerRelay(peer.nodePublicKey, relay),
                  strings.ackTierPeerRelayUpdated,
                ),
              );
            },
    );
  }

  Future<void> _runPing([String? target]) async {
    final value = (target ?? _pingTarget.text).trim();
    if (value.isEmpty || _pingBusy) return;
    setState(() {
      _pingBusy = true;
      _workbenchError = null;
    });
    try {
      final result = await widget.api.ping(value);
      if (mounted) setState(() => _pingResult = result);
    } catch (error) {
      if (mounted) setState(() => _workbenchError = error);
    } finally {
      if (mounted) setState(() => _pingBusy = false);
    }
  }

  Future<void> _runNetCheck() async {
    if (_netCheckBusy) return;
    setState(() {
      _netCheckBusy = true;
      _workbenchError = null;
    });
    try {
      final result = await widget.api.netcheck();
      await _loadOverview();
      if (mounted) setState(() => _netCheck = result);
    } catch (error) {
      if (mounted) setState(() => _workbenchError = error);
    } finally {
      if (mounted) setState(() => _netCheckBusy = false);
    }
  }

  Future<void> _notifyNetworkChange() async {
    if (_netCheckBusy) return;
    setState(() {
      _netCheckBusy = true;
      _workbenchError = null;
    });
    try {
      await widget.api.notifyNetworkChange();
      final result = await widget.api.netcheck();
      await _loadOverview();
      if (mounted) setState(() => _netCheck = result);
    } catch (error) {
      if (mounted) setState(() => _workbenchError = error);
    } finally {
      if (mounted) setState(() => _netCheckBusy = false);
    }
  }

  Future<void> _lookupDns() async {
    final query = _dnsQuery.text.trim();
    if (query.isEmpty || _dnsBusy) return;
    setState(() {
      _dnsBusy = true;
      _workbenchError = null;
    });
    try {
      final result = await widget.api.lookupDns(query);
      if (mounted) setState(() => _dnsResult = result);
    } catch (error) {
      if (mounted) setState(() => _workbenchError = error);
    } finally {
      if (mounted) setState(() => _dnsBusy = false);
    }
  }

  Future<void> _loadLogs() async {
    if (_loadingLogs) return;
    setState(() => _loadingLogs = true);
    try {
      final text = await widget.api.logs();
      if (mounted) {
        setState(() {
          _logsText = text;
          _workbenchError = null;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _workbenchError = error);
    } finally {
      if (mounted) setState(() => _loadingLogs = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 12,
    children: [
      if (_workbenchError case final error?) _ackTierError(error),
      switch (widget.tab) {
        _AckTierLocalTab.peers => _buildPeersTab(context),
        _AckTierLocalTab.diagnostics => _buildDiagnosticsTab(context),
        _AckTierLocalTab.config => _buildConfigTab(context),
        _AckTierLocalTab.logs => _buildLogsTab(context),
      },
    ],
  );

  Widget? _peerRoles(AckTierPeer peer, AckTierOverview overview) {
    const defaultRoutes = {'0.0.0.0/0', '::/0'};
    final subnets = peer.approvedRoutes.where(
      (route) => !defaultRoutes.contains(route),
    );
    final selectedExit =
        overview.exitNode.isNotEmpty &&
        [peer.name, peer.ipv4, peer.ipv6, peer.nodePublicKey].contains(
          overview.exitNode,
        );
    final activeExit = overview.exitNodeState == 'reachable';
    final tags = <Widget>[
      if (selectedExit)
        AckwrapStatusPill(
          label: activeExit
              ? strings.ackTierTagActiveExit
              : strings.ackTierTagSelectedExit,
          highlight: activeExit,
        )
      else if (peer.approvedRoutes.any(defaultRoutes.contains))
        AckwrapStatusPill(label: strings.ackTierTagExitCapable),
      if (peer.canRelay)
        AckwrapStatusPill(label: strings.ackTierTagCanRelay, highlight: true),
      if (subnets.isNotEmpty)
        Tooltip(
          message: subnets.join(', '),
          child: AckwrapStatusPill(label: strings.ackTierTagSubnet),
        ),
    ];
    if (tags.isEmpty) return null;
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 6,
      runSpacing: 4,
      children: [Text('${strings.ackTierTags}:'), ...tags],
    );
  }

  Widget _buildPeersTab(BuildContext context) {
    final overview = _overview;
    final theme = Theme.of(context);
    final control = switch (overview?.controlMapPath) {
      'direct' => strings.ackTierControlDirect,
      'relay' => [strings.ackTierControlRelay, overview!.controlViaRelay]
          .where((part) => part.isNotEmpty)
          .join(' · '),
      'disconnected' => strings.ackTierControlDisconnected,
      _ => '',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        if (_loadingOverview) const LinearProgressIndicator(),
        if (control.isNotEmpty)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: AckwrapStatusPill(
              label: control,
              highlight: overview?.controlMapPath == 'direct',
            ),
          ),
        if (overview != null && overview.networkAuthorized)
          Wrap(
            spacing: 12,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (overview.ipv4.isNotEmpty)
                SelectableText('${strings.ackTierVirtualIpv4}: ${overview.ipv4}'),
              if (overview.ipv6.isNotEmpty)
                SelectableText('${strings.ackTierVirtualIpv6}: ${overview.ipv6}'),
              for (final proto in const ['udp', 'hy2', 'anytls', 'tcp'])
                if (overview.activeProtocols[proto] case final addr?)
                  AckwrapStatusPill(
                    label: '${proto.toUpperCase()} $addr',
                    highlight: true,
                  ),
            ],
          ),
        if (overview == null || overview.peers.isEmpty)
          Text(strings.ackTierNoPeers, style: theme.textTheme.bodySmall)
        else
          for (final peer in overview.peers)
            Card(
              margin: EdgeInsets.zero,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 6,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(peer.name, style: theme.textTheme.titleSmall),
                        AckwrapStatusPill(
                          label: peer.online
                              ? strings.ackTierOnline
                              : strings.ackTierOffline,
                          highlight: peer.online,
                        ),
                        if (peer.ipv4.isNotEmpty) SelectableText(peer.ipv4),
                      ],
                    ),
                    if (_peerRoles(peer, overview) case final roles?) roles,
                    Text(
                      [
                        if (peer.activePath.isNotEmpty) peer.activePath,
                        if (peer.pathHops.isNotEmpty)
                          [
                            peer.pathHops.first.from,
                            for (final hop in peer.pathHops)
                              if (hop.protocol.isEmpty)
                                '→ ${hop.to}'
                              else
                                '—${hop.protocol.toUpperCase()}→ ${hop.to}',
                          ].join(' ')
                        else if (peer.meshHops.isNotEmpty)
                          peer.meshHops.replaceAll('->', ' → '),
                        if (peer.online)
                          if (peer.rttMillis.isFinite && peer.rttMillis > 0)
                            '${peer.rttMillis.toStringAsFixed(1)} ms'
                          else
                            '—',
                        if (peer.online)
                          '${(peer.lossRate * 100).toStringAsFixed(1)}%',
                      ].join(' · '),
                      style: theme.textTheme.bodySmall,
                    ),
                    Wrap(
                      spacing: 10,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (peer.nodePublicKey.isNotEmpty)
                          DropdownButton<String>(
                            key: ValueKey('peer-proto-${peer.name}'),
                            value: const ['auto', 'udp', 'hy2', 'anytls', 'tcp']
                                    .contains(peer.peerTransport)
                                ? peer.peerTransport
                                : null,
                            hint: Text(strings.ackTierPeerTransport),
                            items: [
                              DropdownMenuItem(
                                value: 'auto',
                                child: Text(strings.automatic),
                              ),
                              const DropdownMenuItem(
                                value: 'udp',
                                child: Text('UDP'),
                              ),
                              const DropdownMenuItem(
                                value: 'hy2',
                                child: Text('HY2'),
                              ),
                              const DropdownMenuItem(
                                value: 'anytls',
                                child: Text('AnyTLS'),
                              ),
                              const DropdownMenuItem(
                                value: 'tcp',
                                child: Text('TCP'),
                              ),
                            ],
                            onChanged: _peerBusy
                                ? null
                                : (value) {
                                    if (value != null) {
                                      unawaited(
                                        _updatePeerPath(
                                          () => widget.api.setPeerTransport(
                                            peer: peer.nodePublicKey,
                                            protocol: value,
                                          ),
                                          strings.ackTierPeerTransportUpdated,
                                        ),
                                      );
                                    }
                                  },
                          ),
                        if (peer.nodePublicKey.isNotEmpty &&
                            peer.peerRelay.isNotEmpty)
                          Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(strings.ackTierPeerRelay),
                              _peerRelayPicker(peer, overview.peers),
                            ],
                          ),
                        AckwrapActionButton(
                          label: strings.ackTierPingAction,
                          icon: Icons.network_ping_rounded,
                          onPressed: _pingBusy
                              ? null
                              : () {
                                  _pingTarget.text = peer.name;
                                  widget.onTabChanged(_AckTierLocalTab.diagnostics);
                                  unawaited(_runPing(peer.name));
                                },
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
      ],
    );
  }

  Widget _buildDiagnosticsTab(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            AckwrapActionButton(
              label: strings.ackTierRunNetCheck,
              icon: Icons.radar_rounded,
              variant: AckwrapButtonVariant.primary,
              onPressed: _netCheckBusy ? null : _runNetCheck,
            ),
            AckwrapActionButton(
              label: strings.ackTierNotifyNetworkChange,
              icon: Icons.sync_rounded,
              onPressed: _netCheckBusy ? null : _notifyNetworkChange,
            ),
          ],
        ),
        if (_netCheckBusy) const LinearProgressIndicator(),
        if (_netCheck case final check?)
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 4,
            children: [
              Text(
                'Relay: ${check.relayConnected ? 'OK' : 'Offline'}',
                style: theme.textTheme.bodySmall,
              ),
              for (final c in check.candidates)
                SelectableText('${c.protocol.toUpperCase()} ${c.address} (${c.source})'),
            ],
          ),
        Row(
          spacing: 8,
          children: [
            Expanded(
              child: advancedTextField(
                strings.ackTierPingTarget,
                _pingTarget,
                enabled: !_pingBusy,
              ),
            ),
            AckwrapActionButton(
              label: strings.ackTierPingAction,
              icon: Icons.network_ping_rounded,
              onPressed: _pingBusy ? null : () => _runPing(),
            ),
          ],
        ),
        if (_pingResult case final ping?)
          Text(
            '${ping.targetName} (${ping.targetIp}): ${ping.rttMillis} ms · ${ping.via}',
            style: theme.textTheme.bodyMedium,
          ),
        Row(
          spacing: 8,
          children: [
            Expanded(
              child: advancedTextField(
                strings.ackTierDnsQuery,
                _dnsQuery,
                enabled: !_dnsBusy,
              ),
            ),
            AckwrapActionButton(
              label: strings.ackTierDnsLookup,
              icon: Icons.dns_rounded,
              onPressed: _dnsBusy ? null : _lookupDns,
            ),
          ],
        ),
        if (_dnsResult case final dns?)
          SelectableText(
            '${dns.fqdn}: ${[if (dns.ipv4.isNotEmpty) dns.ipv4, if (dns.ipv6.isNotEmpty) dns.ipv6].join(' · ')}',
          ),
      ],
    );
  }

  Widget _buildConfigTab(BuildContext context) {
    final theme = Theme.of(context);
    final disabled = _savingConfig || widget.busy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        if (_loadingPrefs || _savingConfig) const LinearProgressIndicator(),
        Text(strings.ackTierTransportListeners, style: theme.textTheme.titleSmall),
        Text(
          strings.ackTierTransportListenersHint,
          style: theme.textTheme.bodySmall,
        ),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            for (final item in const [
              ('udp', 'UDP'),
              ('hy2', 'HY2'),
              ('anytls', 'AnyTLS'),
              ('tcp', 'TCP'),
            ])
              SizedBox(
                width: 240,
                child: Card(
                  margin: EdgeInsets.zero,
                  child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: 8,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(item.$2, style: theme.textTheme.titleSmall),
                            Switch(
                              key: ValueKey('acktier-listener-switch-${item.$1}'),
                              value: _listenerEnabled[item.$1] == true,
                              onChanged: disabled
                                  ? null
                                  : (value) => setState(() {
                                      _dirtyConfig = true;
                                      _listenerEnabled[item.$1] = value;
                                    }),
                            ),
                          ],
                        ),
                        if (_listenerEnabled[item.$1] == true)
                          TextField(
                            key: ValueKey('acktier-listener-addr-${item.$1}'),
                            controller: _listenerAddr[item.$1],
                            enabled: !disabled,
                            decoration: const InputDecoration(
                              isDense: true,
                              hintText: '0.0.0.0:0',
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
        advancedTextField(
          strings.ackTierServerUrl,
          _serverUrl,
          enabled: !disabled,
          hint: 'https://mesh.example.com',
        ),
        advancedTextField(
          strings.ackTierHostname,
          _hostname,
          enabled: !disabled,
          hint: strings.ackTierHostnameHint,
        ),
        advancedTextField(
          strings.ackTierTlsCaFile,
          _tlsCaFile,
          enabled: !disabled,
        ),
        DropdownButtonFormField<String>(
          initialValue: _relayMode,
          decoration: InputDecoration(labelText: strings.ackTierRelayMode),
          items: [
            DropdownMenuItem(value: 'off', child: Text(strings.ackTierRelayOff)),
            DropdownMenuItem(
              value: 'auto',
              child: Text(strings.ackTierRelayAuto),
            ),
            DropdownMenuItem(value: 'on', child: Text(strings.ackTierRelayOn)),
          ],
          onChanged: disabled
              ? null
              : (value) {
                  if (value != null) setState(() => _relayMode = value);
                },
        ),
        advancedTextField(
          strings.ackTierRelayMaxMbps,
          _relayMaxMbps,
          enabled: !disabled,
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(strings.ackTierEnableUpnp),
          value: _enableUpnp,
          onChanged: disabled
              ? null
              : (value) => setState(() => _enableUpnp = value),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(strings.ackTierEnableLanDiscovery),
          value: _enableLanDiscovery,
          onChanged: disabled
              ? null
              : (value) => setState(() => _enableLanDiscovery = value),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(strings.ackTierAllowInsecureHttp),
          value: _allowInsecureHttp,
          onChanged: disabled
              ? null
              : (value) => setState(() => _allowInsecureHttp = value),
        ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          alignment: WrapAlignment.spaceBetween,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                AckwrapActionButton(
                  label: strings.ackTierSaveConfig,
                  icon: Icons.save_rounded,
                  variant: AckwrapButtonVariant.primary,
                  onPressed: disabled ? null : _saveUnifiedConfig,
                ),
                AckwrapActionButton(
                  label: strings.ackTierImportTrust,
                  icon: Icons.verified_user_outlined,
                  onPressed: disabled ? null : _importTrust,
                ),
                if (_ownerTrustConfigured)
                  const AckwrapStatusPill(label: 'owner-trust.json', highlight: true),
              ],
            ),
            AckwrapActionButton(
              label: strings.ackTierDeleteEnrollment,
              icon: Icons.delete_outline_rounded,
              onPressed: disabled ? null : _deleteEnrollment,
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildLogsTab(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 8,
    children: [
      Align(
        alignment: Alignment.centerRight,
        child: AckwrapActionButton(
          label: strings.refresh,
          icon: Icons.refresh_rounded,
          onPressed: _loadingLogs ? null : _loadLogs,
        ),
      ),
      if (_loadingLogs) const LinearProgressIndicator(),
      if (_logsText.trim().isEmpty && !_loadingLogs)
        Text(strings.ackTierNoLogs)
      else
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: AckwrapTokens.of(context).inset,
            borderRadius: BorderRadius.circular(10),
          ),
          child: SelectableText(
            _logsText,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
    ],
  );
}

class _AckTierTrustDialog extends StatefulWidget {
  const _AckTierTrustDialog({
    required this.active,
    required this.files,
    required this.onSave,
  });

  final bool Function() active;
  final AckTierFiles files;
  final Future<void> Function(String content) onSave;

  @override
  State<_AckTierTrustDialog> createState() => _AckTierTrustDialogState();
}

class _AckTierTrustDialogState extends State<_AckTierTrustDialog> {
  final _content = TextEditingController();

  @override
  void dispose() {
    _content.dispose();
    super.dispose();
  }

  Future<void> _pickFile() async {
    final text = await widget.files.readOwnerTrust();
    if (mounted && text != null) {
      setState(() => _content.text = text);
    }
  }

  @override
  Widget build(BuildContext context) => AdvancedEditDialog<bool>(
    title: strings.ackTierImportTrust,
    label: strings.save,
    active: widget.active,
    content: (saving) => Column(
      spacing: 10,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: AckwrapActionButton(
            label: strings.ackTierReadPolicy,
            icon: Icons.folder_open_rounded,
            onPressed: saving ? null : _pickFile,
          ),
        ),
        TextField(
          key: const ValueKey('acktier-trust-json-input'),
          controller: _content,
          enabled: !saving,
          minLines: 4,
          maxLines: 8,
          decoration: const InputDecoration(
            hintText: '{"publicKey":"...","minimumVersion":1}',
          ),
        ),
      ],
    ),
    submit: () async {
      await widget.onSave(_content.text);
      return true;
    },
  );
}
