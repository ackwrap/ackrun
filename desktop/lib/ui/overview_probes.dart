part of 'overview_page.dart';

class _ProbeCard extends StatefulWidget {
  const _ProbeCard({required this.addresses, required this.probe});

  final bool addresses;
  final DashboardProbe probe;

  @override
  State<_ProbeCard> createState() => _ProbeCardState();
}

typedef _ProbeResult = ({String text, bool error, String? address});

class _ProbeCardState extends State<_ProbeCard> {
  static const _initialDelay = Duration(milliseconds: 1200);
  static const _refreshInterval = Duration(minutes: 1);

  final _results = <DashboardProbeTarget, _ProbeResult>{};
  late final AppLifecycleListener _lifecycle;
  Timer? _refreshTimer;
  var _loading = false;
  late final _targets = DashboardProbeTarget.values
      .where((target) => target.isAddress == widget.addresses)
      .toList(growable: false);

  bool get _visible => switch (WidgetsBinding.instance.lifecycleState) {
    null || AppLifecycleState.resumed || AppLifecycleState.inactive => true,
    _ => false,
  };

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onStateChange: (_) => _scheduleRefresh());
    _scheduleRefresh();
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  void _scheduleRefresh([Duration delay = _initialDelay]) {
    if (!_visible) {
      _refreshTimer?.cancel();
    } else if (!_loading && _refreshTimer?.isActive != true) {
      _refreshTimer = Timer(delay, _refresh);
    }
  }

  Future<void> _refresh() async {
    if (_loading || !_visible) return;
    _refreshTimer?.cancel();
    final probe = widget.probe;
    setState(() => _loading = true);
    await Future.wait(
      _targets.map((target) async {
        late final _ProbeResult result;
        try {
          final reading = await probe(target);
          result = switch (reading) {
            (address: final value?, milliseconds: null) when target.isAddress =>
              (text: value, error: false, address: value),
            (address: null, milliseconds: final latency?)
                when !target.isAddress =>
              (text: '$latency ms', error: false, address: null),
            _ => _failed(target),
          };
        } on TimeoutException {
          result = (text: '请求超时', error: true, address: null);
        } catch (_) {
          result = _failed(target);
        }
        if (mounted) setState(() => _results[target] = result);
      }),
    );
    if (!mounted) return;
    setState(() => _loading = false);
    _scheduleRefresh(_refreshInterval);
  }

  _ProbeResult _failed(DashboardProbeTarget target) =>
      (text: target.isAddress ? '获取失败' : '不可达', error: true, address: null);

  Future<void> _copy(String address) async {
    try {
      await Clipboard.setData(ClipboardData(text: address));
      if (mounted) AckwrapToastHost.show(context, '已复制 IP 地址。');
    } catch (_) {
      if (mounted) {
        AckwrapToastHost.show(
          context,
          '无法复制 IP 地址。',
          kind: AckwrapToastKind.error,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final small = Theme.of(context).textTheme.bodySmall;
    final addresses = widget.addresses;
    return Card(
      margin: EdgeInsets.zero,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 259),
        child: Padding(
          padding: const EdgeInsets.all(21),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: _PanelLabel(
                      addresses ? Icons.public_rounded : Icons.wifi_rounded,
                      addresses ? 'IP 地址' : '访问检查',
                    ),
                  ),
                  AckwrapIconAction(
                    label: addresses ? '刷新 IP 地址' : '执行访问检查',
                    icon: Icons.refresh_rounded,
                    size: AckwrapButtonSize.small,
                    variant: AckwrapButtonVariant.ghost,
                    onPressed: _loading ? null : _refresh,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Column(
                spacing: 6,
                children: [
                  for (final target in _targets) _row(context, target),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                addresses ? '自动刷新本机出口 IP。' : '自动测量本机 HTTP 响应耗时。',
                maxLines: MediaQuery.textScalerOf(context).scale(12) > 12
                    ? null
                    : 1,
                overflow: TextOverflow.ellipsis,
                style: small?.copyWith(color: t.tertiary),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _row(BuildContext context, DashboardProbeTarget target) {
    final t = AckwrapTokens.of(context);
    final small = Theme.of(context).textTheme.bodySmall;
    final result = _results[target];
    final reading = Text(
      result?.text ?? (_loading ? '检测中…' : '未检测'),
      textAlign: TextAlign.end,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: small?.copyWith(
        color: result == null
            ? t.tertiary
            : result.error
            ? t.error
            : t.success,
      ),
    );
    final radius = BorderRadius.circular(t.dark ? t.radiusSmall : 999);
    return DecoratedBox(
      decoration: BoxDecoration(color: t.inset, borderRadius: radius),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 32),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
          child: Row(
            spacing: 6,
            children: [
              if (target.asset case final asset?)
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(5),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(2),
                    child: Image.asset(
                      'assets/access/$asset.png',
                      width: 14,
                      height: 14,
                      excludeFromSemantics: true,
                    ),
                  ),
                ),
              Expanded(
                child: Tooltip(
                  message: target.label,
                  excludeFromSemantics: true,
                  child: Text(
                    target.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: small?.copyWith(color: t.secondary),
                  ),
                ),
              ),
              if (result?.address case final address?)
                Flexible(
                  child: Tooltip(
                    message: '复制 ${target.label} 地址',
                    child: InkWell(
                      onTap: () => _copy(address),
                      borderRadius: radius,
                      child: reading,
                    ),
                  ),
                )
              else
                reading,
            ],
          ),
        ),
      ),
    );
  }
}
