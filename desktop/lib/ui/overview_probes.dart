part of 'overview_page.dart';

class _ProbeCard extends StatefulWidget {
  const _ProbeCard({super.key, required this.addresses, required this.probe});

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
  int? milliseconds,
});

class _ProbeCardState extends State<_ProbeCard> {
  static const _initialDelay = Duration(milliseconds: 1200);
  static const _refreshInterval = Duration(minutes: 1);
  static const _ipSources = {
    DashboardProbeTarget.ipv4: 'IPIFY',
    DashboardProbeTarget.ipSb: 'IP.SB',
    DashboardProbeTarget.ident: 'IDENT.ME',
    DashboardProbeTarget.ipv6: 'IPv6',
  };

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
              (
                text: value,
                error: false,
                address: value,
                details: details,
                milliseconds: null,
              ),
            (address: null, milliseconds: final latency?, details: null)
                when !target.isAddress =>
              (
                text: '$latency ms',
                error: false,
                address: null,
                details: null,
                milliseconds: latency,
              ),
            _ => _failed(target),
          };
        } on TimeoutException {
          result = (
            text: '请求超时',
            error: true,
            address: null,
            details: null,
            milliseconds: null,
          );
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
    milliseconds: null,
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
    final addresses = widget.addresses;
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: t.dark ? 259 : 250),
        child: CustomPaint(
          painter: t.dark
              ? _ProbeTexture(
                  addresses: addresses,
                  ink: t.secondary.withValues(alpha: .085),
                )
              : null,
          child: Padding(
            padding: t.dark
                ? const EdgeInsets.all(21)
                : const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                LayoutBuilder(
                  builder: (context, size) => Row(
                    spacing: 5,
                    children: [
                      Expanded(
                        child: Row(
                          spacing: 5,
                          children: [
                            Flexible(
                              child: _PanelLabel(
                                addresses
                                    ? Icons.public_rounded
                                    : Icons.wifi_rounded,
                                addresses ? 'IP 地址' : '访问检查',
                              ),
                            ),
                            if (!t.dark &&
                                size.maxWidth >=
                                    MediaQuery.textScalerOf(context).scale(175))
                              AckwrapCreamSticker(
                                addresses
                                    ? CreamSticker.paw
                                    : CreamSticker.squirrel,
                                width: addresses ? 19 : 36,
                              ),
                          ],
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
                ),
                SizedBox(height: t.dark ? 12 : 7),
                if (addresses)
                  ..._addressOverview(context)
                else
                  Column(
                    spacing: t.dark ? 6 : 0,
                    children: [
                      for (final target in _targets)
                        _accessRow(context, target),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _addressOverview(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context);
    final available = _ipSources.keys
        .map((target) => _results[target])
        .whereType<_ProbeResult>()
        .where((result) => result.address != null);
    final main =
        available
            .where((result) => !result.address!.contains(':'))
            .firstOrNull ??
        available.firstOrNull;
    final address = main?.address;
    final ipv6 = address?.contains(':') == true;
    final waiting = _loading || _results.length < _ipSources.length;
    final ipSb = _results[DashboardProbeTarget.ipSb];
    final details = address != null && ipSb?.address == address
        ? ipSb?.details
        : null;
    final country = details?.countryCode ?? '';
    final summary = address == null
        ? ''
        : details?.summary.isNotEmpty == true
        ? details!.summary
        : '归属地暂不可用';
    final hero = ConstrainedBox(
      constraints: BoxConstraints(minHeight: t.dark ? 100 : 132),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: 4,
          children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 7,
                children: [
                  if (t.dark && AckwrapCountryFlag.supports(country))
                    AckwrapCountryFlag(country, size: 22),
                  Text(
                    address ?? (waiting ? '检查中…' : '未获取到出口 IP'),
                    key: const ValueKey('dashboard-primary-ip'),
                    style: theme.textTheme.titleLarge?.copyWith(
                      color: address == null ? t.secondary : t.text,
                      fontSize: address == null ? 14 : (ipv6 ? 20 : 28),
                      fontWeight: FontWeight.w700,
                      fontFeatures: const [FontFeature.tabularFigures()],
                      height: 1.18,
                    ),
                  ),
                ],
              ),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 6,
              children: [
                if (!t.dark && AckwrapCountryFlag.supports(country))
                  AckwrapCountryFlag(country, size: 20),
                Flexible(
                  child: Text(
                    summary,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: t.dark ? t.tertiary : t.secondary,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    final radius = BorderRadius.circular(t.radiusMedium);
    final highlightedHero = t.dark
        ? hero
        : Ink(
            decoration: BoxDecoration(
              borderRadius: radius,
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [t.inset, const Color(0xfffbf6e7), t.rowHover],
              ),
            ),
            child: hero,
          );
    final board = Material(
      color: t.dark ? t.inset : Colors.transparent,
      borderRadius: radius,
      child: address == null
          ? highlightedHero
          : Tooltip(
              message: '$address\n$summary\n点击复制 IP',
              excludeFromSemantics: true,
              child: InkWell(
                borderRadius: radius,
                hoverColor: t.dark ? null : t.rowHover,
                onTap: () => _copy(address),
                child: highlightedHero,
              ),
            ),
    );
    return [
      if (t.dark)
        board
      else
        LayoutBuilder(
          builder: (context, size) => Stack(
            fit: StackFit.passthrough,
            clipBehavior: Clip.none,
            children: [
              board,
              if (size.maxWidth >= MediaQuery.textScalerOf(context).scale(222))
                const PositionedDirectional(
                  end: -3,
                  bottom: -8,
                  child: AckwrapCreamSticker(CreamSticker.puppy, width: 65),
                ),
            ],
          ),
        ),
      const SizedBox(height: 8),
      Wrap(
        spacing: t.dark ? 6 : 4,
        runSpacing: 4,
        children: [
          for (final entry in _ipSources.entries)
            _sourceChip(context, entry.value, _results[entry.key]),
        ],
      ),
    ];
  }

  Widget _sourceChip(BuildContext context, String label, _ProbeResult? result) {
    final t = AckwrapTokens.of(context);
    final address = result?.address;
    final ready = address != null;
    final error = result?.error == true;
    final icon = ready
        ? Icons.check_circle_rounded
        : error
        ? Icons.error_outline_rounded
        : Icons.more_horiz_rounded;
    final description = ready
        ? '$label：$address，点击复制 IP'
        : '$label：${result?.text ?? (_loading ? '检测中…' : '未检测')}';
    final radius = BorderRadius.circular(999);
    return Tooltip(
      message: description,
      child: Material(
        color: t.inset,
        borderRadius: radius,
        child: InkWell(
          borderRadius: radius,
          onTap: ready ? () => _copy(address) : null,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 24),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: t.dark ? 7 : 5,
                vertical: 2,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 4,
                children: [
                  if (t.dark)
                    Icon(
                      icon,
                      color: ready
                          ? t.success
                          : error
                          ? t.warning
                          : t.tertiary,
                      size: 12,
                    )
                  else
                    Opacity(
                      opacity: ready ? 1 : .55,
                      child: const AckwrapCreamSticker(
                        CreamSticker.paw,
                        width: 11,
                      ),
                    ),
                  Text(
                    label,
                    style: Theme.of(
                      context,
                    ).textTheme.labelSmall?.copyWith(color: t.secondary),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _accessRow(BuildContext context, DashboardProbeTarget target) {
    final t = AckwrapTokens.of(context);
    final small = Theme.of(context).textTheme.bodySmall;
    final result = _results[target];
    final (ink, fill) = switch (result?.milliseconds) {
      final int value when !t.dark && value < 100 => (t.success, t.successWash),
      final int value when !t.dark && value <= 300 => (t.warning, t.amberSoft),
      final int _ when !t.dark => (t.error, t.errorWash),
      _ => (
        result == null
            ? t.tertiary
            : result.error
            ? t.warning
            : t.success,
        null,
      ),
    };
    final reading = Text(
      result?.text ?? (_loading ? '检测中…' : '未检测'),
      textAlign: TextAlign.end,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: small?.copyWith(
        color: ink,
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
      constraints: BoxConstraints(minHeight: t.dark ? 32 : 39),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: t.dark ? 10 : 2, vertical: 3),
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
              Expanded(
                child:
                    !t.dark &&
                        size.maxWidth >=
                            MediaQuery.textScalerOf(context).scale(208)
                    ? Row(
                        spacing: 3,
                        children: [
                          Flexible(child: label),
                          const AckwrapCreamSticker(
                            CreamSticker.reachingPaw,
                            width: 23,
                          ),
                        ],
                      )
                    : label,
              ),
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: size.maxWidth * .55),
                child: fill == null
                    ? reading
                    : DecoratedBox(
                        decoration: BoxDecoration(
                          color: fill,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          child: reading,
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
    if (t.dark) {
      return Material(color: t.inset, borderRadius: radius, child: content);
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(
          bottom: target == _targets.last
              ? BorderSide.none
              : BorderSide(color: t.line),
        ),
      ),
      child: content,
    );
  }
}
