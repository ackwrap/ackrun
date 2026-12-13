part of 'overview_page.dart';

class _ProbeCard extends StatefulWidget {
  const _ProbeCard({
    super.key,
    required this.addresses,
    required this.probe,
    required this.routeEpoch,
    this.onCheckup,
  });

  final bool addresses;
  final DashboardProbe probe;
  final ({bool? running, bool? vpnConnected, String? proxyMode}) routeEpoch;
  final VoidCallback? onCheckup;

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
  static const _transitionDelay = Duration(milliseconds: 650);
  static const _refreshInterval = Duration(minutes: 1);
  static const _ipSources = {
    DashboardProbeTarget.ipv4: 'IPIFY',
    DashboardProbeTarget.ipSb: 'IP.SB',
    DashboardProbeTarget.ident: 'IDENT.ME',
    DashboardProbeTarget.ipv6: 'IPv6',
  };

  final _results = <DashboardProbeTarget, _ProbeResult>{};
  final _resultRounds = <DashboardProbeTarget, int>{};
  late final AppLifecycleListener _lifecycle;
  Timer? _refreshTimer;
  var _loading = false;
  var _round = 0;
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
  void didUpdateWidget(covariant _ProbeCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_round == 0) return;
    final before = oldWidget.routeEpoch;
    final after = widget.routeEpoch;
    // The first settings read and a transient unavailable status aren't route changes.
    bool changed(Object? a, Object? b) => a != null && b != null && a != b;
    if (!changed(before.running, after.running) &&
        !changed(before.vpnConnected, after.vpnConnected) &&
        !changed(before.proxyMode, after.proxyMode)) {
      return;
    }
    _refreshTimer?.cancel();
    _round++;
    _loading = false;
    _scheduleRefresh(_transitionDelay);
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
    final round = ++_round;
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
            text: strings.requestTimeout,
            error: true,
            address: null,
            details: null,
            milliseconds: null,
          );
        } catch (_) {
          result = _failed(target);
        }
        if (mounted && round == _round) {
          setState(() {
            _results[target] = result;
            _resultRounds[target] = round;
          });
        }
      }),
    );
    if (!mounted || round != _round) return;
    setState(() => _loading = false);
    _scheduleRefresh(_refreshInterval);
  }

  _ProbeResult _failed(DashboardProbeTarget target) => (
    text: target.isAddress ? strings.fetchingFailed : strings.unreachable,
    error: true,
    address: null,
    details: null,
    milliseconds: null,
  );

  Future<void> _copy(String address) async {
    try {
      await Clipboard.setData(ClipboardData(text: address));
      if (mounted) AckwrapToastHost.show(context, strings.ipAddressCopied);
    } catch (_) {
      if (mounted) {
        AckwrapToastHost.show(
          context,
          strings.cannotCopyIpAddress,
          kind: AckwrapToastKind.error,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.addresses) return _buildCard(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final scale = math
            .min(
              constraints.maxWidth / 360,
              MediaQuery.sizeOf(context).width / 720,
            )
            .clamp(.72, 1.0);
        return _buildCard(context, scale: scale);
      },
    );
  }

  Widget _buildCard(BuildContext context, {double scale = 1}) {
    final addresses = widget.addresses;
    final mobile = SystemVpnScope.maybeOf(context) != null;
    return AckwrapCard(
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minHeight: mobile
              ? (addresses ? 148.0 : 144.0 * scale)
              : _dashboardPanelMinHeight * scale,
        ),
        child: Padding(
          padding: mobile
              ? const EdgeInsets.symmetric(horizontal: 12, vertical: 8)
              : EdgeInsets.symmetric(
                  horizontal: 16 * scale,
                  vertical: 12 * scale,
                ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisAlignment: addresses
                ? MainAxisAlignment.spaceBetween
                : MainAxisAlignment.start,
            spacing: mobile ? (addresses ? 6 : 5 * scale) : 7 * scale,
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
                              addresses
                                  ? strings.ipAddress
                                  : strings.connectivityChecks,
                            ),
                          ),
                          if (!AckwrapTokens.of(context).glass &&
                              size.maxWidth >=
                                  MediaQuery.textScalerOf(context).scale(175))
                            if (addresses)
                              const AckwrapCreamSticker(
                                CreamSticker.paw,
                                width: 19,
                              )
                            else
                              Transform.scale(
                                scale: _accessArtScale,
                                child: Image.asset(
                                  'assets/dashboard/access-race-jerry.webp',
                                  package: 'ackwrap_ui',
                                  width: 34 * scale,
                                  height: 34 * scale,
                                  fit: BoxFit.contain,
                                  filterQuality: FilterQuality.medium,
                                  excludeFromSemantics: true,
                                ),
                              ),
                        ],
                      ),
                    ),
                    if (addresses && widget.onCheckup != null)
                      OutlinedButton.icon(
                        key: const ValueKey('overview-ip-checkup-button'),
                        onPressed: widget.onCheckup,
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          minimumSize: const Size(0, 28),
                          visualDensity: VisualDensity.compact,
                        ),
                        icon: const Icon(
                          Icons.verified_user_outlined,
                          size: 14,
                        ),
                        label: Text(
                          strings.networkCheckupButton,
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                    DesktopRefreshAction(
                      label: addresses
                          ? strings.refreshIpAddress
                          : strings.conductOfVisitInspections,
                      busy: _loading,
                      onPressed: _refresh,
                    ),
                  ],
                ),
              ),
              if (addresses)
                ..._addressOverview(context)
              else
                Column(
                  children: [
                    for (final target in _targets)
                      _accessRow(context, target, scale),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _addressOverview(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context);
    final mobile = SystemVpnScope.maybeOf(context) != null;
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
    final secondaryIPv6 = address == null || ipv6
        ? null
        : _results[DashboardProbeTarget.ipv6]?.address ??
              available
                  .where((result) => result.address!.contains(':'))
                  .firstOrNull
                  ?.address;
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
        : strings.placeOfBelongingNotCurrentlyAvailable;
    final hero = ConstrainedBox(
      constraints: BoxConstraints(
        minHeight: mobile
            ? (secondaryIPv6 == null ? 74 : 56)
            : (secondaryIPv6 == null ? 112 : 80),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: mobile ? 8 : 10,
          vertical: mobile ? 8 : 12,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: mobile ? 2 : 4,
          children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                address ??
                    (waiting ? strings.checking : strings.noExportIpObtained),
                key: const ValueKey('dashboard-primary-ip'),
                style: theme.textTheme.titleLarge?.copyWith(
                  color: address == null ? t.secondary : t.text,
                  fontSize: address == null
                      ? (mobile ? 13 : 14)
                      : (ipv6 ? (mobile ? 17 : 20) : (mobile ? 22 : 28)),
                  fontWeight: FontWeight.w700,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  height: 1.18,
                ),
              ),
            ),
            if (!mobile ||
                summary.isNotEmpty ||
                AckwrapCountryFlag.supports(country))
              Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 6,
                children: [
                  if (AckwrapCountryFlag.supports(country))
                    AckwrapCountryFlag(country, size: mobile ? 18 : 20),
                  Flexible(
                    child: Text(
                      summary,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: t.secondary,
                      ),
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
    final radius = BorderRadius.circular(10);
    final highlightedHero = Ink(
      decoration: BoxDecoration(
        borderRadius: radius,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            t.panelInset(context),
            t.dark || t.glass
                ? Color.alphaBlend(
                    t.accent.withValues(alpha: .06),
                    t.panelInset(context),
                  )
                : const Color(0xfffbf6e7),
            t.glass ? t.panelInset(context, strong: true) : t.rowHover,
          ],
        ),
      ),
      child: hero,
    );
    final board = Material(
      color: Colors.transparent,
      borderRadius: radius,
      child: address == null
          ? highlightedHero
          : Tooltip(
              message: strings.clickCopyIp(
                address.toString(),
                summary.toString(),
              ),
              excludeFromSemantics: true,
              child: InkWell(
                borderRadius: radius,
                hoverColor: t.rowHover,
                onTap: () => _copy(address),
                child: highlightedHero,
              ),
            ),
    );
    return [
      LayoutBuilder(
        builder: (context, size) => Stack(
          fit: StackFit.passthrough,
          clipBehavior: Clip.none,
          children: [
            board,
            if (size.maxWidth >= MediaQuery.textScalerOf(context).scale(222))
              PositionedDirectional(
                end: -3,
                bottom: mobile ? -6 : -8,
                child: AckwrapCreamSticker(
                  CreamSticker.puppy,
                  width: mobile ? 48 : 65,
                ),
              ),
          ],
        ),
      ),
      if (secondaryIPv6 != null)
        Tooltip(
          message: strings.clickCopyIp(secondaryIPv6, 'IPv6'),
          excludeFromSemantics: true,
          child: Material(
            color: t.inset,
            borderRadius: radius,
            child: InkWell(
              borderRadius: radius,
              hoverColor: t.rowHover,
              onTap: () => _copy(secondaryIPv6),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 7,
                ),
                child: Text(
                  'IPv6  $secondaryIPv6',
                  key: const ValueKey('dashboard-secondary-ipv6'),
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: t.text,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ),
          ),
        ),
      Wrap(
        spacing: 4,
        runSpacing: 4,
        children: [
          for (final (index, entry) in _ipSources.entries.indexed)
            _sourceChip(context, entry.key, entry.value, index),
        ],
      ),
    ];
  }

  Widget _resultBadge(DashboardProbeTarget target, int index, Widget child) =>
      DesktopMotionCue(
        key: ValueKey(('dashboard-probe-result', target)),
        trigger: _resultRounds[target],
        duration: DesktopMotion.quick,
        delay: Duration(milliseconds: index * 50),
        builder: (_, phase, child) => Transform.translate(
          offset: Offset(0, 2 * (1 - phase)),
          transformHitTests: false,
          child: Opacity(
            opacity: Curves.easeOut.transform(phase),
            alwaysIncludeSemantics: true,
            child: child,
          ),
        ),
        child: child,
      );

  Widget _sourceChip(
    BuildContext context,
    DashboardProbeTarget target,
    String label,
    int index,
  ) {
    final t = AckwrapTokens.of(context);
    final mobile = SystemVpnScope.maybeOf(context) != null;
    final result = _results[target];
    final address = result?.address;
    final ready = address != null;
    final description = ready
        ? strings.clickCopyIp2(label.toString(), address.toString())
        : strings.fieldValue(
            label,
            result?.text ?? (_loading ? strings.testing : strings.notDetected),
          );
    final radius = BorderRadius.circular(999);
    final chip = Tooltip(
      message: description,
      child: Material(
        color: t.inset,
        borderRadius: radius,
        child: InkWell(
          borderRadius: radius,
          onTap: ready ? () => _copy(address) : null,
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: mobile ? 22 : 24),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 4,
                children: [
                  Opacity(
                    opacity: ready ? 1 : .55,
                    child: const AckwrapCreamSticker(
                      CreamSticker.paw,
                      width: 11,
                    ),
                  ),
                  Text(
                    label,
                    style: Theme.of(context).textTheme.labelSmall
                        ?.copyWith(color: t.secondary),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    return _resultBadge(target, index, chip);
  }

  Widget _accessRow(
    BuildContext context,
    DashboardProbeTarget target,
    double scale,
  ) {
    final t = AckwrapTokens.of(context);
    final mobile = SystemVpnScope.maybeOf(context) != null;
    final small = Theme.of(context).textTheme.bodySmall;
    final result = _results[target];
    final tone = switch (result?.milliseconds) {
      final int value when value < 100 => _AccessRaceTone.good,
      final int value when value <= 300 => _AccessRaceTone.mid,
      final int _ => _AccessRaceTone.bad,
      null when result?.error == true => _AccessRaceTone.offline,
      null => null,
    };
    final (ink, fill) = switch (tone) {
      _AccessRaceTone.good => (t.success, t.successWash),
      _AccessRaceTone.mid => (t.warning, t.amberSoft),
      _AccessRaceTone.bad => (t.error, t.errorWash),
      _AccessRaceTone.offline => (t.warning, null),
      null => (t.tertiary, null),
    };
    final reading = Text(
      result?.text ?? (_loading ? strings.testing : strings.notDetected),
      textAlign: TextAlign.end,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: small?.copyWith(
        color: ink,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
    final badge = fill == null
        ? reading
        : DecoratedBox(
            decoration: BoxDecoration(
              color: fill,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 8 * scale, vertical: 2),
              child: reading,
            ),
          );
    final label = Text(
      target.label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: small?.copyWith(color: t.secondary),
    );
    final content = ConstrainedBox(
      constraints: BoxConstraints(minHeight: (mobile ? 31 : 36) * scale),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
        child: LayoutBuilder(
          builder: (_, size) => Row(
            spacing: 8 * scale,
            children: [
              if (target.asset case final asset?)
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Padding(
                    padding: EdgeInsets.all(2 * scale),
                    child: Image.asset(
                      'assets/access/$asset.png',
                      package: SystemVpnScope.maybeOf(context) == null
                          ? null
                          : 'ackwrap_desktop',
                      width: 14 * scale,
                      height: 14 * scale,
                      excludeFromSemantics: true,
                    ),
                  ),
                ),
              SizedBox(
                width: math.min(
                  MediaQuery.textScalerOf(context).scale(76),
                  size.maxWidth * .34,
                ),
                child: label,
              ),
              if (t.glass)
                const Spacer()
              else
                Expanded(
                  child: _AccessRaceTrack(
                    key: ValueKey(('dashboard-access-race', target)),
                    tone: tone,
                    latencyMs: result?.milliseconds,
                    round: _resultRounds[target],
                    scale: scale,
                  ),
                ),
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: size.maxWidth * .55),
                child: _resultBadge(target, _targets.indexOf(target), badge),
              ),
            ],
          ),
        ),
      ),
    );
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
