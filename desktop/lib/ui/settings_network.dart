part of 'settings_page.dart';

class _NetworkSettings extends StatefulWidget {
  const _NetworkSettings({
    super.key,
    required this.api,
    required this.coreOperationPending,
    required this.events,
    required this.onOpenOverview,
    required this.onOpenRules,
    required this.onOpenBypass,
  });

  final DesktopSettingsApi? api;
  final bool coreOperationPending;
  final Stream<RealtimeEvent>? events;
  final VoidCallback? onOpenOverview, onOpenRules;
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
        _notice = snapshot == null ? '无法读取 OpenWrt 网络状态，请刷新重试。' : null;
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
    final configured = snapshot.preferences.protectionEnabled;
    final title = enabled
        ? (configured ? '重新应用常驻防泄漏' : '开启常驻防泄漏')
        : (configured ? '关闭常驻防泄漏' : '解除残留保护');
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
          _notice = '网络状态已变化或无法核验，未提交。请刷新后重新操作。';
        });
        return;
      }

      var accepted = false;
      try {
        await api.setNetworkOption(option, enabled);
        accepted = true;
      } catch (_) {
        // A failed response can still leave state changed. Read back, do not
        // retry a mutation or show untrusted backend error strings.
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
            ? '$label未能确认保存，请核验当前状态后再试。'
            : !verified
            ? '$label已提交，但未能核验结果。'
            : null;
      });
      if (accepted && verified) {
        final success = option == NetworkOption.protection
            ? '$label：${actual!.preferences.protectionStatus.label}'
            : '$label设置已保存';
        AckwrapToastHost.show(context, success, kind: AckwrapToastKind.success);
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
    final enableProtection = prefs?.protectionEnabled != true;
    final core = _core;
    final coreBusy =
        widget.coreOperationPending ||
        core == NetworkCoreStatus.running ||
        core?.transitioning == true ||
        prefs?.protectionStatus == DeviceProtectionStatus.protected;
    final tun = _TunAndDnsCard(
      snapshot: snapshot,
      core: core,
      coreBusy: coreBusy,
      showObservation: _coreObservationCurrent && !_reading,
      onOpenOverview: widget.onOpenOverview,
      onDns:
          _canChange(NetworkOption.dnsmasq, !(prefs?.dnsmasqEnabled ?? false))
          ? (enabled) => _save(NetworkOption.dnsmasq, enabled, '接管 dnsmasq')
          : null,
      onPing: _canChange(NetworkOption.ping, !(prefs?.pingEnabled ?? false))
          ? (enabled) => _save(NetworkOption.ping, enabled, '真实 IP Ping 直连')
          : null,
    );
    final protection = _DeviceProtectionCard(
      snapshot: snapshot,
      waitingForCore:
          widget.coreOperationPending || core?.transitioning == true,
      busy: _busy,
      writing: _writing,
      onToggle: _canChange(NetworkOption.protection, enableProtection)
          ? () => _askProtection(enableProtection)
          : null,
      onRetry: _canChange(NetworkOption.protection, !enableProtection)
          ? () => _askProtection(!enableProtection)
          : null,
      onOpenRules: widget.onOpenRules,
      onOpenBypass: widget.onOpenBypass,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: [
        _NetworkHeading(
          refreshing: _reading,
          onRefresh: widget.api == null || _busy ? null : _refresh,
        ),
        if (widget.api == null) const AckwrapNotice(message: '连接本机服务后可读取网络状态。'),
        if (_notice case final message?)
          AckwrapNotice(message: message, isError: true),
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
        ),
        _SettingsCard(
          key: const ValueKey('network-repair-card'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 8,
            children: [
              const _SettingsHeading(title: '网络恢复', icon: Icons.build_outlined),
              Text(
                'DNS 或策略路由残留时，从局域网管理入口打开「LuCI → 服务 → Ackwrap → 网络修复」。'
                ' 强制修复保留常驻防泄漏；强制重置还会解除常驻阻断，设备可能恢复直连。'
                ' 两者都保留节点、订阅和设备规则，修复后服务保持停止。',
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
