part of 'settings_page.dart';

class _NetworkSettings extends StatefulWidget {
  const _NetworkSettings({
    super.key,
    required this.api,
    required this.coreOperationPending,
    required this.events,
    required this.onOpenOverview,
    required this.onOpenCoreLogs,
    required this.onOpenBypass,
  });

  final DesktopSettingsApi? api;
  final bool coreOperationPending;
  final Stream<RealtimeEvent>? events;
  final VoidCallback? onOpenOverview, onOpenCoreLogs;
  final VoidCallback onOpenBypass;

  @override
  State<_NetworkSettings> createState() => _NetworkSettingsState();
}

class _NetworkSettingsState extends State<_NetworkSettings> {
  final _dialogs = SourceDialogScope();
  final _mayConfirm = ValueNotifier(false);
  StreamSubscription<RealtimeEvent>? _events;
  NetworkSnapshot? _snapshot;
  NetworkCoreStatus? _eventCore;
  var _reading = false;
  var _writing = false;
  var _readQueued = false;
  var _revision = 0;
  String? _notice;

  NetworkCoreStatus? get _core => _eventCore ?? _snapshot?.coreStatus;
  bool get _coreObservationCurrent =>
      _core?.transitioning != true &&
      (_eventCore == null || _eventCore == _snapshot?.coreStatus);
  bool get _busy => _reading || _writing;
  bool _canChange(NetworkOption option, bool enabled) =>
      !_busy &&
      !widget.coreOperationPending &&
      _coreObservationCurrent &&
      _snapshot?.allowsChange(option, enabled) == true;

  @override
  void initState() {
    super.initState();
    _events = widget.events?.listen(_onNetworkEvent);
    _refresh();
  }

  @override
  void didUpdateWidget(_NetworkSettings oldWidget) {
    super.didUpdateWidget(oldWidget);
    final replacedEvents = !identical(oldWidget.events, widget.events);
    if (replacedEvents) {
      unawaited(_events?.cancel());
      _events = widget.events?.listen(_onNetworkEvent);
      _eventCore = null;
    }
    if (replacedEvents ||
        oldWidget.coreOperationPending != widget.coreOperationPending) {
      // Invalidate synchronously, but do not rebuild the overlay from a build.
      _revision++;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _refresh();
      });
    }
  }

  @override
  void dispose() {
    unawaited(_events?.cancel());
    _dialogs.dispose();
    _mayConfirm.dispose();
    super.dispose();
  }

  void _invalidate() {
    _revision++;
    _mayConfirm.value = false;
  }

  void _onNetworkEvent(RealtimeEvent event) {
    if (event.type == 'local.realtime.connected' ||
        event.type == 'local.realtime.disconnected') {
      setState(() => _eventCore = null);
      _refresh();
      return;
    }
    final status = NetworkCoreStatus.parse(event.runtimeStatus);
    if (status == null || status == _core) return;
    _invalidate();
    setState(() => _eventCore = status);
    if (!status.transitioning) _refresh();
  }

  void _refresh() {
    _invalidate();
    _readQueued = widget.api != null;
    _flushRefresh();
  }

  void _flushRefresh() {
    final api = widget.api;
    if (api == null || !_readQueued || _busy) return;
    _readQueued = false;
    final revision = _revision;
    setState(() => _reading = true);
    unawaited(_read(api, revision));
  }

  Future<NetworkSnapshot?> _fetch(DesktopSettingsApi api) async {
    try {
      return await api.getNetworkSnapshot();
    } catch (_) {
      return null;
    }
  }

  Future<void> _read(DesktopSettingsApi api, int revision) async {
    final snapshot = await _fetch(api);
    if (!mounted) return;
    setState(() {
      _reading = false;
      if (_revision == revision) {
        _snapshot = snapshot;
        if (_eventCore?.transitioning != true &&
            _eventCore == snapshot?.coreStatus) {
          _eventCore = null;
        }
        _notice = snapshot == null
            ? strings.canNotReadNetworkStatusRefresh
            : null;
      }
    });
    _flushRefresh();
  }

  Future<void> _askProtection(bool enabled) async {
    const option = NetworkOption.protection;
    final snapshot = _snapshot;
    if (!_canChange(option, enabled) || snapshot == null || _dialogs.isOpen) {
      return;
    }
    final title = enabled
        ? strings.turnOnTrafficToProtectAgainst
        : strings.closeTrafficToAvoidLeaks;
    final revision = _revision;
    _mayConfirm.value = true;
    final confirmed = await _dialogs.show<bool>(
      context,
      (_) => _ProtectionConfirmation(
        title: title,
        enabled: enabled,
        canConfirm: _mayConfirm,
      ),
    );
    if (!mounted || confirmed != true || revision != _revision) return;
    await _save(option, enabled, title, expected: snapshot);
  }

  Future<void> _save(
    NetworkOption option,
    bool enabled,
    String label, {
    NetworkSnapshot? expected,
  }) async {
    final api = widget.api;
    final before = expected ?? _snapshot;
    if (api == null ||
        before == null ||
        !_canChange(option, enabled) ||
        _dialogs.isOpen) {
      return;
    }
    final revision = _revision;
    setState(() {
      _writing = true;
      _notice = null;
    });
    try {
      // A closed dialog (or a lost socket) is not permission to write using an
      // old snapshot. The backend also rechecks the core under its own lock.
      final latest = await _fetch(api);
      if (!mounted) return;
      if (latest == null ||
          revision != _revision ||
          widget.coreOperationPending ||
          (_eventCore != null && _eventCore != latest.coreStatus) ||
          !latest.sameSettingsAs(before) ||
          !latest.allowsChange(option, enabled)) {
        setState(() {
          if (revision == _revision) _snapshot = latest;
          _notice = strings.networkStateHasChangedOrCannot;
        });
        return;
      }

      var accepted = false;
      String? failure;
      try {
        await api.setNetworkOption(option, enabled);
        accepted = true;
      } catch (error) {
        // A failed response can still leave state changed. Read back, do not
        // retry a mutation. Local protection only returns a bounded reason.
        if (option == NetworkOption.protection && error is ApiException) {
          failure = _localTrafficError(error);
        }
      }
      if (!mounted) return;
      final readRevision = _revision;
      final actual = await _fetch(api);
      if (!mounted) return;
      final current =
          readRevision == _revision &&
          (_eventCore == null || _eventCore == actual?.coreStatus) &&
          _core?.transitioning != true;
      final verified = current && actual?.confirms(option, enabled) == true;
      setState(() {
        if (current) _snapshot = actual;
        _notice = !accepted
            ? failure ??
                  strings.unableToConfirmStorageVerifyCurrent(label.toString())
            : !verified
            ? strings.hasBeenSubmittedButResultsHave(label.toString())
            : null;
      });
      if (accepted && verified) {
        AckwrapToastHost.show(
          context,
          strings.settingsSaved(label.toString()),
          kind: AckwrapToastKind.success,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _writing = false);
        _flushRefresh();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final snapshot = _snapshot;
    final prefs = snapshot?.preferences;
    final local = snapshot?.protection;
    final isOpenWrt = snapshot?.isOpenWrt == true;
    final platform = snapshot?.platform;
    final core = _core;
    final coreBusy =
        widget.coreOperationPending ||
        core == NetworkCoreStatus.running ||
        core?.transitioning == true ||
        prefs?.openWrtRulesActive == true;
    final tun = _TunAndDnsCard(
      snapshot: snapshot,
      core: core,
      coreBusy: coreBusy,
      showObservation: _coreObservationCurrent && !_reading,
      onOpenOverview: widget.onOpenOverview,
      onOpenCoreLogs: widget.onOpenCoreLogs,
      onDns:
          _canChange(NetworkOption.dnsmasq, !(prefs?.dnsmasqEnabled ?? false))
          ? (enabled) =>
                _save(NetworkOption.dnsmasq, enabled, strings.takeOverDnsmasq)
          : null,
      onPing: _canChange(NetworkOption.ping, !(prefs?.pingEnabled ?? false))
          ? (enabled) =>
                _save(NetworkOption.ping, enabled, strings.bypassPingToRealIps)
          : null,
    );
    final protection = _LocalTrafficProtectionCard(
      protection: local,
      platform: platform,
      waiting: _busy || !_coreObservationCurrent || widget.coreOperationPending,
      onToggle: _canChange(NetworkOption.protection, local?.enabled != true)
          ? _askProtection
          : null,
      onOpenBypass: widget.onOpenBypass,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: [
        _NetworkHeading(
          platform: platform,
          isOpenWrt: isOpenWrt,
          refreshing: _reading,
          onRefresh: widget.api == null || _busy ? null : _refresh,
        ),
        if (widget.api == null)
          AckwrapNotice(message: strings.readsNetworkStatusAfterConnectingTo),
        if (_notice case final message?)
          AckwrapNotice(message: message, isError: true),
        if (platform == 'windows' ||
            platform == 'darwin' ||
            local?.supported == true)
          LayoutBuilder(
            builder: (context, constraints) {
              final sideBySide =
                  MediaQuery.sizeOf(context).width >= 1024 &&
                  constraints.maxWidth >=
                      MediaQuery.textScalerOf(context).scale(696);
              return sideBySide
                  ? Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 16,
                      children: [
                        Expanded(child: tun),
                        Expanded(child: protection),
                      ],
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: 16,
                      children: [tun, protection],
                    );
            },
          )
        else
          tun,
        if (isOpenWrt)
          _SettingsCard(
            key: const ValueKey('network-repair-card'),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 8,
              children: [
                _SettingsHeading(
                  title: strings.networkRestoration,
                  icon: Icons.build_outlined,
                ),
                Text(
                  strings.whenDnsOrTacticalRouteLeft,
                  style: _settingCaption(
                    context,
                    color: t.secondary,
                  ).copyWith(height: 20 / 12),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

String? _localTrafficError(ApiException error) {
  final message = error.message;
  final reasons = [
    strings.modifyTrafficToPreventLeakageVia,
    strings.startTunCoreWithAutomaticRoute,
    strings.requireAdministratorPrivileges,
    strings.requiresUseOfExplicitProxyUpstream,
    strings.otherConnectionStatusExists,
  ];
  final reason = reasons.where(message.contains).firstOrNull;
  return reason == null
      ? null
      : strings.flowPreventionFailed(reason.toString());
}
