part of 'source_node_inspections.dart';

class SourceNodeTrace extends StatefulWidget {
  const SourceNodeTrace({
    super.key,
    required this.name,
    required this.uid,
    this.host = '',
    this.api,
    this.events,
    this.ready,
  });

  final String name, uid, host;
  final NodeInspectionsApi? api;
  final Stream<RealtimeEvent>? events;
  final bool Function()? ready;

  @override
  State<SourceNodeTrace> createState() => _SourceNodeTraceState();
}

class _SourceNodeTraceState extends State<SourceNodeTrace> {
  static const _maxSilence = Duration(seconds: 35);
  final _hops = <int, NodeTraceHop>{};
  StreamSubscription<RealtimeEvent>? _events;
  Timer? _idle;
  List<NodeGeoOption> _providers = const [];
  String _provider = NodeInspectionsApi.geoDisabled;
  String? _trace, _failure;
  NodeTracePhase? _terminal;
  String _resolvedIp = '';
  int _duration = 0;
  bool _connected = false,
      _starting = false,
      _canceling = false,
      _reached = false;

  bool get _supported =>
      widget.api != null &&
      widget.events != null &&
      LibraryNodeActions.supportsUid(widget.uid);

  @override
  void initState() {
    super.initState();
    _connected = widget.ready?.call() ?? false;
    if (!_supported) return;
    _events = widget.events!.listen(
      _event,
      onError: (_) => _disconnect(),
      onDone: _disconnect,
    );
    unawaited(_loadProviders());
  }

  @override
  void dispose() {
    _idle?.cancel();
    unawaited(_events?.cancel());
    if (_trace case final id?) unawaited(_cancelQuietly(id));
    super.dispose();
  }

  void _disconnect() {
    if (!mounted) return;
    if (_trace case final id?) {
      _end(
        NodeTracePhase.failed,
        strings.realTimeConnectionsHaveBeenDisconnected,
      );
      unawaited(_cancelQuietly(id));
    }
    setState(() => _connected = false);
  }

  Future<void> _loadProviders() async {
    try {
      final options = await widget.api!.geoOptions();
      if (mounted) setState(() => _providers = options);
    } catch (_) {
      // ICMP-only trace remains available if the optional settings read fails.
    }
  }

  void _watch(String id) {
    _idle?.cancel();
    _idle = Timer(_maxSilence, () {
      if (!mounted || id != _trace) return;
      unawaited(_cancelQuietly(id));
      _end(NodeTracePhase.failed, strings.backEndDoesNotReturnResults);
    });
  }

  Future<void> _start() async {
    if (!_supported || !_connected || _trace != null) return;
    final random = Random.secure();
    final id = List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    setState(() {
      _trace = id;
      _hops.clear();
      _resolvedIp = '';
      _duration = 0;
      _terminal = null;
      _reached = false;
      _failure = null;
      _starting = true;
    });
    _watch(id);
    try {
      await widget.api!.startTrace(widget.uid, id, _provider);
      if (!mounted ||
          ModalRoute.of(context)?.isCurrent != true ||
          (_trace != id && _terminal != NodeTracePhase.completed)) {
        // A close/disconnect can beat the start response. Cancel again once the
        // backend has acknowledged starting, even if the view is gone.
        await _cancelQuietly(id);
      } else if (_trace == id) {
        setState(() => _starting = false);
      }
    } catch (_) {
      if (mounted && _trace == id) {
        unawaited(_cancelQuietly(id));
        _end(NodeTracePhase.failed, strings.traceStartFailed);
      }
    }
  }

  Future<void> _cancelQuietly(String id) async {
    try {
      await widget.api!.cancelTrace(widget.uid, id);
    } catch (_) {
      // The backend may already have completed the trace.
    }
  }

  Future<void> _stop() async {
    final id = _trace;
    if (id == null || _canceling || _starting) return;
    setState(() => _canceling = true);
    try {
      await widget.api!.cancelTrace(widget.uid, id);
      // Leave the listener attached until the backend reports the terminal event.
    } catch (_) {
      if (mounted && _trace == id) {
        setState(() {
          _canceling = false;
          _failure = strings.cancellationCouldNotBeConfirmedAnd;
        });
      }
    }
  }

  void _end(NodeTracePhase phase, [String? message]) {
    _idle?.cancel();
    setState(() {
      _trace = null;
      _terminal = phase;
      _starting = false;
      _canceling = false;
      _failure = message;
    });
  }

  void _event(RealtimeEvent event) {
    if (!mounted) return;
    if (event.type == 'local.realtime.disconnected') {
      _disconnect();
    } else if (event.type == 'local.realtime.connected') {
      setState(() => _connected = true);
    } else if (event.trace case final trace?
        when trace.id == _trace && trace.uid == widget.uid) {
      setState(() {
        if (trace.targetIp.isNotEmpty) _resolvedIp = trace.targetIp;
        _duration = trace.duration;
        _reached = trace.reached;
        if (trace.hop case final hop?) _hops[hop.ttl] = hop;
      });
      switch (trace.phase) {
        case NodeTracePhase.started:
        case NodeTracePhase.hop:
          _watch(trace.id);
        case NodeTracePhase.completed:
        case NodeTracePhase.canceled:
          _end(trace.phase);
        case NodeTracePhase.failed:
          _end(trace.phase, switch (trace.failure) {
            NodeTraceFailure.icmpPermission => strings.traceIcmpPermission,
            NodeTraceFailure.resolution => strings.traceResolutionFailed,
            NodeTraceFailure.other || null => strings.traceUnknownFailure,
          });
      }
    }
  }

  String get _status => _canceling
      ? strings.cancelingTracking
      : _starting
      ? strings.startingRouteTracking
      : _trace != null
      ? strings.gotItJumpsFollowing(_hops.length.toString())
      : _terminal == NodeTracePhase.completed
      ? _reached
            ? strings.trackCompleteTargetReached
            : strings.trackCompleteTargetNotReached
      : _terminal == NodeTracePhase.canceled
      ? strings.trackCancelled
      : !_supported
      ? strings.currentConnectionNotAvailable
      : !_connected
      ? strings.connectingToRealTimeChannel
      : _terminal == NodeTracePhase.failed
      ? strings.traceFailed
      : strings.prepareToStartTracking;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final mobile = t.mobile || _hasTraceVpnScope(context);
    final target = [
      if (widget.host.isNotEmpty) widget.host,
      if (_resolvedIp.isNotEmpty && _resolvedIp != widget.host) _resolvedIp,
    ].join(' → ');
    final hops = _hops.values.toList()..sort((a, b) => a.ttl.compareTo(b.ttl));
    List<(String, Widget)> fields(NodeTraceHop hop, {bool compact = false}) {
      Widget cell(String value) {
        final text = value.isEmpty ? '--' : value;
        return compact ? Text(text) : AckwrapTableText(text);
      }

      return [
        ('IP', cell(hop.ip.isEmpty ? '*' : hop.ip)),
        (strings.asnLine, _TraceLine(geo: hop.geo, compact: compact)),
        (strings.region, cell(hop.geo?.location ?? '')),
        (strings.reverseDns, cell(hop.hostname)),
        (
          'RTT',
          cell(hop.rtt == null ? '' : '${hop.rtt!.toStringAsFixed(2)} ms'),
        ),
      ];
    }

    final provider = AckwrapSelect<String>(
      fieldKey: const ValueKey('node-trace-provider'),
      label: strings.geoApi,
      showLabel: false,
      contentPadding: mobile ? _MobileGeoControls.fieldPadding : null,
      value: _provider,
      items: [
        DropdownMenuItem(
          value: NodeInspectionsApi.geoDisabled,
          child: Text(strings.closeGeoQuery),
        ),
        for (final p in _providers)
          DropdownMenuItem(
            value: p.key,
            child: Text(p.label, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: _trace != null || _providers.isEmpty
          ? null
          : (key) {
              if (key != null) setState(() => _provider = key);
            },
    );
    final action = _trace != null
        ? AckwrapActionButton(
            usePlatformIcon: true,
            label: strings.stopTracing,
            onPressed: _starting || _canceling ? null : _stop,
          )
        : AckwrapActionButton(
            usePlatformIcon: true,
            label: _terminal != null ? strings.retrace : strings.startTracking,
            icon: Icons.refresh,
            onPressed: _connected && _supported ? _start : null,
          );
    return _panel(
      mobile,
      Column(
        spacing: 12,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (mobile) ...[
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 3,
              children: [
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  children: [
                    Text(
                      _status,
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    if (_duration > 0)
                      Text(
                        '$_duration ms',
                        semanticsLabel: '${strings.time2} $_duration ms',
                        style: TextStyle(
                          color: t.secondary,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                  ],
                ),
                Text(
                  target.isEmpty ? 'ICMP' : 'ICMP · $target',
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: t.secondary),
                ),
              ],
            ),
            _MobileGeoControls(provider, action),
          ] else ...[
            _InspectionTiles([
              (strings.objective, target),
              (strings.agreement, 'ICMP'),
              (
                strings.status,
                switch (_terminal) {
                  NodeTracePhase.completed => strings.completed,
                  NodeTracePhase.failed => strings.toastFailure,
                  NodeTracePhase.canceled => strings.traceCanceledLabel,
                  _ => _trace != null ? strings.tracking : '—',
                },
              ),
              (strings.time2, _duration > 0 ? '$_duration ms' : '--'),
            ], columns: 4),
            _InspectionBox(
              child: OverflowBar(
                spacing: 8,
                overflowSpacing: 8,
                alignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(_status),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(strings.geoApi),
                      SizedBox(width: 151, child: provider),
                      action,
                    ],
                  ),
                ],
              ),
            ),
          ],
          if (_failure case final failure?)
            AckwrapNotice(message: failure, isError: true),
          if (mobile || MediaQuery.sizeOf(context).width < 640)
            DecoratedBox(
              decoration: BoxDecoration(
                color: t.card,
                borderRadius: BorderRadius.circular(t.radiusMedium),
              ),
              child: AckwrapMobileTable(
                columns: [
                  const AckwrapMobileColumn(
                    '#',
                    width: 32,
                    align: TextAlign.center,
                    cellAlignment: Alignment.center,
                    scaleWidth: false,
                  ),
                  const AckwrapMobileColumn('IP'),
                  AckwrapMobileColumn(
                    'RTT',
                    width: mobile ? 72 : 58,
                    align: TextAlign.end,
                    cellAlignment: AlignmentDirectional.centerEnd,
                  ),
                  const AckwrapMobileColumn(
                    '',
                    width: 28,
                    cellAlignment: Alignment.center,
                    scaleWidth: false,
                    horizontalPadding: 0,
                  ),
                ],
                rowCount: hops.length,
                rowKey: (index) => ValueKey(hops[index].ttl),
                empty: AckwrapEmptyState.table(
                  message: strings.thereSNoTrace,
                  verticalPadding: 28,
                  center: true,
                ),
                cells: (_, index, scope) {
                  final hop = hops[index];
                  final ipText = hop.ip.isEmpty ? '*' : hop.ip;
                  final location = hop.geo?.location ?? '';
                  final asn = hop.geo?.asn ?? '';
                  final whois = hop.geo?.whois ?? '';
                  final owner = hop.geo?.owner ?? '';
                  final asnLabel = asn.isEmpty
                      ? whois
                      : (asn.toUpperCase().startsWith('AS') ? asn : 'AS$asn');
                  final geoSummary = [
                    if (location.isNotEmpty) location,
                    if (asnLabel.isNotEmpty) asnLabel,
                    if (asnLabel.isEmpty && owner.isNotEmpty) owner,
                  ].join(' · ');
                  final subtitle = geoSummary.isNotEmpty
                      ? geoSummary
                      : hop.hostname;
                  final latency = Text(
                    hop.rtt == null
                        ? '--'
                        : '${hop.rtt!.toStringAsFixed(1)} ms',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.end,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: hop.rtt == null ? t.tertiary : t.text,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  );
                  return [
                    Text(
                      '${hop.ttl}',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: t.secondary,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    AckwrapMobileTitleCell(
                      title: ipText,
                      monospaceTitle: hop.ip.isNotEmpty,
                      subtitle: subtitle.isEmpty ? null : subtitle,
                    ),
                    if (mobile)
                      FittedBox(fit: BoxFit.scaleDown, child: latency)
                    else
                      latency,
                    AckwrapMobileChevron(
                      expanded: scope.expanded,
                      onTap: scope.toggleExpanded,
                      label: strings.details,
                    ),
                  ];
                },
                expandedBuilder: (_, index) => AckwrapMobileDetailDrawer(
                  items: [
                    for (final (label, value) in fields(
                      hops[index],
                      compact: true,
                    ))
                      AckwrapMobileDetailItem(label, value),
                  ],
                ),
              ),
            )
          else
            ClipRRect(
              borderRadius: BorderRadius.circular(t.radiusLarge),
              child: ColoredBox(
                color: t.card,
                child: AckwrapTable(
                  columns: [
                    (strings.jump, 64),
                    ('IP', 240),
                    (strings.asnLine, 360),
                    (strings.region, 240),
                    (strings.reverseDns, 330),
                    ('RTT', 150),
                  ],
                  minimumWidth: 1384,
                  cardViewportWidth: 640,
                  cellInset: 12,
                  shrinkWrap: true,
                  rowCount: hops.length,
                  cells: (_, index) => [
                    Text('${hops[index].ttl}'),
                    for (final (_, value) in fields(hops[index])) value,
                  ],
                  compactRow: (_, index) => AckwrapTableCard(
                    title: strings.noJumps((hops[index].ttl).toString()),
                    fields: [
                      AckwrapFormColumns(
                        columns: 2,
                        minViewportWidth: 0,
                        minColumnWidth: 84,
                        children: [
                          for (final (label, value) in fields(
                            hops[index],
                            compact: true,
                          ))
                            AckwrapTableField(label, value),
                        ],
                      ),
                    ],
                    actions: const [],
                  ),
                  empty: AckwrapEmptyState.table(
                    message: strings.thereSNoTrace,
                    verticalPadding: 40,
                    center: true,
                  ),
                ),
              ),
            ),
          Text(
            strings.sendsIcmpFromBackendWhenThird,
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(color: t.tertiary),
          ),
        ],
      ),
    );
  }

  Widget _panel(bool mobile, Widget content) {
    const panelKey = ValueKey('node-trace-dialog');
    final title = strings.routeTracking2(widget.name);
    if (mobile) {
      return _MobileInspection(
        panelKey: panelKey,
        title: title,
        child: content,
      );
    }
    return AckwrapDialog(
      panelKey: panelKey,
      width: 1540,
      focusClose: true,
      reserveScrollbarSpace: true,
      title: AckwrapFlagText(
        title,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      content: content,
    );
  }
}

class _TraceLine extends StatelessWidget {
  const _TraceLine({required this.geo, required this.compact});

  final NodeGeo? geo;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final asn = geo?.asn ?? '';
    final whois = geo?.whois ?? '';
    final owner = geo?.owner ?? '';
    if (asn.isEmpty && whois.isEmpty && owner.isEmpty) return const Text('--');

    final asnLabel = asn.isEmpty
        ? '*'
        : asn.toUpperCase().startsWith('AS')
        ? asn
        : 'AS$asn';
    Widget line(String text, TextStyle style) => compact
        ? Text(text, style: style)
        : DefaultTextStyle.merge(style: style, child: AckwrapTableText(text));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 4,
      children: [
        line(
          whois.isEmpty ? asnLabel : '$asnLabel [$whois]',
          TextStyle(color: t.success, fontWeight: FontWeight.w600),
        ),
        if (owner.isNotEmpty) line(owner, TextStyle(color: t.tertiary)),
      ],
    );
  }
}

bool _hasTraceVpnScope(BuildContext context) {
  var found = false;
  context.visitAncestorElements((element) {
    if (element.widget.runtimeType.toString() == 'SystemVpnScope') {
      found = true;
      return false;
    }
    return true;
  });
  return found;
}
