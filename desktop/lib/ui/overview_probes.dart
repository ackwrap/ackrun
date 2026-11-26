part of 'overview_page.dart';

class _ProbeCard extends StatefulWidget {
  const _ProbeCard({required this.addresses, required this.probe});

  final bool addresses;
  final DashboardProbe probe;

  @override
  State<_ProbeCard> createState() => _ProbeCardState();
}

typedef _ProbeResult = ({
  String text,
  bool error,
  String? address,
  DashboardIPDetails? details,
});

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
            (address: final value?, milliseconds: null, :final details)
                when target.isAddress =>
              (text: value, error: false, address: value, details: details),
            (address: null, milliseconds: final latency?, details: null)
                when !target.isAddress =>
              (text: '$latency ms', error: false, address: null, details: null),
            _ => _failed(target),
          };
        } on TimeoutException {
          result = (text: '请求超时', error: true, address: null, details: null);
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

  _ProbeResult _failed(DashboardProbeTarget target) => (
    text: target.isAddress ? '获取失败' : '不可达',
    error: true,
    address: null,
    details: null,
  );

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
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 259),
        child: CustomPaint(
          painter: _ProbeTexture(
            addresses: addresses,
            ink: t.secondary.withValues(alpha: t.dark ? .085 : .10),
          ),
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
                  '从桌面客户端探测，每分钟刷新。',
                  style: small?.copyWith(color: t.tertiary),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _row(BuildContext context, DashboardProbeTarget target) {
    final t = AckwrapTokens.of(context);
    final small = Theme.of(context).textTheme.bodySmall;
    final result = _results[target];
    final address = result?.address;
    final ipSb = _results[DashboardProbeTarget.ipSb];
    final details = address != null && ipSb?.address == address
        ? ipSb?.details
        : null;
    final summary = details?.summary ?? '';
    final country = details?.countryCode ?? '';
    final reading = Text(
      result?.text ?? (_loading ? '检测中…' : '未检测'),
      textAlign: TextAlign.end,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: small?.copyWith(
        color: result == null
            ? t.tertiary
            : result.error
            ? t.warning
            : target.isAddress
            ? t.text
            : t.success,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
    final label = Text(
      target.label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: small?.copyWith(color: t.secondary),
    );
    final radius = BorderRadius.circular(t.dark ? t.radiusSmall : 999);
    final content = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 32),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: t.dark ? 10 : 12,
          vertical: 3,
        ),
        child: LayoutBuilder(
          builder: (_, size) => Row(
            spacing: 8,
            children: [
              if (target.asset case final asset?)
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(6),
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
              if (summary.isEmpty)
                Expanded(child: label)
              else ...[
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: size.maxWidth * .40),
                  child: label,
                ),
                Expanded(
                  child: Text(
                    summary,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: small?.copyWith(color: t.tertiary),
                  ),
                ),
              ],
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: size.maxWidth * .55),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 6,
                  children: [
                    if (AckwrapCountryFlag.supports(country))
                      AckwrapCountryFlag(country),
                    Flexible(child: reading),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return Material(
      color: t.inset,
      borderRadius: radius,
      child: address == null
          ? content
          : Tooltip(
              message: [
                address,
                if (summary.isNotEmpty) summary,
                '点击复制 IP',
              ].join('\n'),
              excludeFromSemantics: true,
              child: InkWell(
                borderRadius: radius,
                hoverColor: t.rowHover,
                onTap: () => _copy(address),
                child: content,
              ),
            ),
    );
  }
}
