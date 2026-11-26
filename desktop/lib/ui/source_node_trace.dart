part of 'source_node_inspections.dart';

class SourceNodeTrace extends StatefulWidget {
  const SourceNodeTrace({
    super.key,
    required this.name,
    required this.uid,
    this.api,
    this.events,
    this.ready,
  });

  final String name, uid;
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
  String _target = '';
  int _duration = 0;
  bool _connected = false,
      _starting = false,
      _canceling = false,
      _done = false,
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
      _end('实时连接已断开，本次追踪已停止接收结果。');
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
      _end('后端长时间未返回追踪结果，请重试。');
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
      _target = '';
      _duration = 0;
      _done = false;
      _reached = false;
      _failure = null;
      _starting = true;
    });
    _watch(id);
    try {
      await widget.api!.startTrace(widget.uid, id, _provider);
      if (!mounted ||
          ModalRoute.of(context)?.isCurrent != true ||
          (_trace != id && !_done)) {
        // A close/disconnect can beat the start response. Cancel again once the
        // backend has acknowledged starting, even if the view is gone.
        await _cancelQuietly(id);
      } else if (_trace == id) {
        setState(() => _starting = false);
      }
    } catch (_) {
      if (mounted && _trace == id) {
        unawaited(_cancelQuietly(id));
        _end('无法启动路由追踪，请检查后端连接与 ICMP 权限。');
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
          _failure = '无法确认取消，仍在等候后端结果。';
        });
      }
    }
  }

  void _end(String? message, {bool done = false}) {
    _idle?.cancel();
    setState(() {
      _trace = null;
      _done = done;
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
        if (trace.targetIp.isNotEmpty) _target = trace.targetIp;
        _duration = trace.duration;
        _reached = trace.reached;
        if (trace.hop case final hop?) _hops[hop.ttl] = hop;
      });
      switch (trace.phase) {
        case NodeTracePhase.started:
        case NodeTracePhase.hop:
          _watch(trace.id);
        case NodeTracePhase.completed:
          _end(null, done: true);
        case NodeTracePhase.failed:
          _end('后端追踪失败，请检查节点地址解析和后端的 ICMP 权限。');
        case NodeTracePhase.canceled:
          _end('追踪已取消。');
      }
    }
  }

  String get _status => _canceling
      ? '正在取消追踪'
      : _starting
      ? '正在启动路由追踪'
      : _trace != null
      ? '已收到 ${_hops.length} 跳，正在继续追踪'
      : _done
      ? _reached
            ? '追踪完成，已到达目标'
            : '追踪完成，未到达目标'
      : !_supported
      ? '当前连接不可用'
      : !_connected
      ? '正在连接实时通道'
      : _failure != null
      ? '追踪已停止'
      : '准备开始追踪';

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final hops = _hops.values.toList()..sort((a, b) => a.ttl.compareTo(b.ttl));
    List<(String, Widget)> fields(NodeTraceHop hop, {bool compact = false}) {
      Widget cell(String value) {
        final text = value.isEmpty ? '--' : value;
        return compact ? Text(text) : AckwrapTableText(text);
      }

      return [
        (
          'IP',
          cell(
            hop.ip.isEmpty
                ? '*'
                : hop.ip == _target
                ? '目标地址已隐藏'
                : hop.ip,
          ),
        ),
        ('ASN / 线路', _TraceLine(geo: hop.geo, compact: compact)),
        ('地区', cell(hop.geo?.location ?? '')),
        ('反向 DNS', cell(hop.ip == _target ? '' : hop.hostname)),
        (
          'RTT',
          cell(hop.rtt == null ? '' : '${hop.rtt!.toStringAsFixed(2)} ms'),
        ),
      ];
    }

    return AckwrapDialog(
      panelKey: const ValueKey('node-trace-dialog'),
      width: 1540,
      focusClose: true,
      reserveScrollbarSpace: true,
      title: AckwrapFlagText(
        '路由追踪 · ${widget.name}',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      content: Column(
        spacing: 12,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _InspectionTiles([
            ('目标', '已隐藏'),
            ('协议', 'ICMP'),
            (
              '状态',
              _trace != null
                  ? '追踪中'
                  : _done
                  ? '完成'
                  : '—',
            ),
            ('耗时', _duration > 0 ? '$_duration ms' : '--'),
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
                    const Text('Geo API'),
                    SizedBox(
                      width: 151,
                      child: AckwrapSelect<String>(
                        fieldKey: const ValueKey('node-trace-provider'),
                        label: 'Geo API',
                        showLabel: false,
                        value: _provider,
                        items: [
                          const DropdownMenuItem(
                            value: NodeInspectionsApi.geoDisabled,
                            child: Text('关闭 Geo 查询'),
                          ),
                          for (final p in _providers)
                            DropdownMenuItem(
                              value: p.key,
                              child: Text(
                                p.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: _trace != null || _providers.isEmpty
                            ? null
                            : (key) {
                                if (key != null) {
                                  setState(() => _provider = key);
                                }
                              },
                      ),
                    ),
                    if (_trace != null)
                      _InspectionButton(
                        '停止追踪',
                        onPressed: _starting || _canceling ? null : _stop,
                      )
                    else
                      _InspectionButton(
                        _done || _failure != null ? '重新追踪' : '开始追踪',
                        icon: Icons.refresh,
                        onPressed: _connected && _supported ? _start : null,
                      ),
                  ],
                ),
              ],
            ),
          ),
          if (_failure case final failure?)
            AckwrapNotice(message: failure, isError: true),
          ClipRRect(
            borderRadius: BorderRadius.circular(t.radiusLarge),
            child: ColoredBox(
              color: t.card,
              child: AckwrapTable(
                columns: const [
                  ('跳', 64),
                  ('IP', 240),
                  ('ASN / 线路', 360),
                  ('地区', 240),
                  ('反向 DNS', 330),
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
                  title: '第 ${hops[index].ttl} 跳',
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
                empty: const Padding(
                  padding: EdgeInsets.symmetric(vertical: 40),
                  child: Center(child: Text('没有追踪结果')),
                ),
              ),
            ),
          ),
          Text(
            '由后端发送 ICMP。选用第三方 Geo API 时，后端会将逐跳 IP（可能包含节点服务器地址）发送给所选服务。',
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: t.tertiary),
          ),
        ],
      ),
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
