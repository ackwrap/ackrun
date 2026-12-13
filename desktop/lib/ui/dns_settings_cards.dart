part of 'dns_page.dart';

typedef _DnsPageWrite = Future<void> Function(
  Future<void> Function(DnsApi) write,
  String success,
);

class _DnsSettingsCards extends StatefulWidget {
  const _DnsSettingsCards({
    required this.settings,
    required this.servers,
    required this.rules,
    required this.busy,
    required this.onSave,
    required this.onRefresh,
    this.onExceptions,
  });

  final DnsGlobalSettings settings;
  final List<DnsServer> servers;
  final List<DnsRule>? rules;
  final bool busy;
  final _DnsPageWrite onSave;
  final VoidCallback? onExceptions, onRefresh;

  @override
  State<_DnsSettingsCards> createState() => _DnsSettingsCardsState();
}

class _DnsSettingsCardsState extends State<_DnsSettingsCards> {
  final _globalForm = GlobalKey<FormState>();
  final _capacity = TextEditingController();
  final _subnet = TextEditingController();
  late bool _enabled,
      _disableCache,
      _disableExpire,
      _independent,
      _reverse,
      _fakeIp;
  late String _final, _proxy, _strategy;
  String? _globalError, _modeError;
  bool _globalExpanded = false;
  bool _modeExpanded = false;

  DnsGlobalSettings get _current => widget.settings;

  @override
  void initState() {
    super.initState();
    _resetGlobal();
    _fakeIp = _current.fakeIpEnabled;
  }

  @override
  void didUpdateWidget(_DnsSettingsCards oldWidget) {
    super.didUpdateWidget(oldWidget);
    final old = oldWidget.settings;
    if (identical(old, _current)) return;
    if (old.fakeIpEnabled != _current.fakeIpEnabled) {
      _fakeIp = _current.fakeIpEnabled;
    }
    if (old.reverseMapping != _current.reverseMapping ||
        old.fakeIpEnabled != _current.fakeIpEnabled) {
      _reverse = _current.reverseMapping;
    }
    if (_globalSnapshot(old) != _globalSnapshot(_current)) _resetGlobal();
  }

  @override
  void dispose() {
    _capacity.dispose();
    _subnet.dispose();
    super.dispose();
  }

  static Object _globalSnapshot(DnsGlobalSettings settings) => (
    settings.enabled,
    settings.finalServer,
    settings.proxyFinalServer,
    settings.strategy,
    settings.cacheCapacity,
    settings.clientSubnet,
    settings.disableCache,
    settings.disableExpire,
    settings.independentCache,
  );

  void _resetGlobal() {
    _enabled = _current.enabled;
    _final = _current.finalServer;
    _proxy = _current.proxyFinalServer;
    _strategy = _current.strategy;
    _capacity.text = '${_current.cacheCapacity}';
    _subnet.text = _current.clientSubnet ?? '';
    _disableCache = _current.disableCache;
    _disableExpire = _current.disableExpire;
    _independent = _current.independentCache;
    _reverse = _current.reverseMapping;
  }

  Future<void> _save({required bool mode}) async {
    if (widget.busy || (!mode && !_globalForm.currentState!.validate())) return;
    final current = _current;
    final subnet = _subnet.text.trim();
    setState(() {
      if (mode) {
        _modeError = null;
      } else {
        _globalError = null;
      }
    });
    try {
      await widget.onSave(
        (api) => api.saveGlobal(
          current,
          enabled: mode ? current.enabled : _enabled,
          finalServer: mode ? current.finalServer : _final,
          proxyFinalServer: mode ? current.proxyFinalServer : _proxy,
          strategy: mode ? current.strategy : _strategy,
          fakeIpEnabled: mode ? _fakeIp : current.fakeIpEnabled,
          disableCache: mode ? null : _disableCache,
          disableExpire: mode ? null : _disableExpire,
          independentCache: mode ? null : _independent,
          reverseMapping: mode ? null : _reverse,
          cacheCapacity: mode ? null : int.parse(_capacity.text.trim()),
          clientSubnet: mode || (subnet.isEmpty && current.clientSubnet == null)
              ? null
              : subnet,
        ),
        mode ? strings.dnsModeSaved : strings.dnsGlobalSettingsSaved,
      );
    } catch (error) {
      if (!mounted) return;
      setState(() {
        if (mode) {
          _modeError = _dnsWriteError(error);
        } else {
          _globalError = _dnsWriteError(error);
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final mobile = t.mobile || SystemVpnScope.maybeOf(context) != null;
    final theme = Theme.of(context);
    final count = _realIpRules(
      widget.rules ?? const [],
      widget.servers,
    ).fold(0, (count, rule) => count + rule.domainMatch!.values.length);
    final poolLabel = theme.textTheme.bodySmall?.copyWith(
      color: t.secondary,
      height: 4 / 3,
      letterSpacing: 0,
    );
    final enabledServers = widget.servers.where(
      (server) => server.enabled && !server.isFakeIp,
    );
    final finalChoices = {
      '': strings.choose,
      for (final server in enabledServers) server.tag: _label(server.tag),
    };
    final proxyChoices = {
      '': strings.autoselectCompatibleWithOldConfiguration,
      for (final server in enabledServers)
        if (dnsRemoteTypes.contains(server.type))
          server.tag:
              '${_label(server.tag)} · ${server.type} · ${server.addressLabel}',
    };
    final defaultUnavailable = !finalChoices.containsKey(_final);
    final proxyUnavailable = !proxyChoices.containsKey(_proxy);
    final global = _DnsCard(
      key: const ValueKey('dns-global-section'),
      child: Form(
        key: _globalForm,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            OverflowBar(
              alignment: MainAxisAlignment.spaceBetween,
              spacing: 8,
              overflowSpacing: 6,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 4,
                  children: [
                    Icon(Icons.dns_outlined, size: 22, color: t.text),
                    Text(
                      strings.globalSettings,
                      style: theme.textTheme.titleLarge,
                    ),
                  ],
                ),
                Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _flag(
                      strings.enableDnsAdministration,
                      _enabled,
                      (value) => _enabled = value,
                    ),
                    AckwrapIconAction(
                      label: strings.refreshDns,
                      icon: Icons.refresh_rounded,
                      size: AckwrapButtonSize.small,
                      variant: AckwrapButtonVariant.ghost,
                      onPressed: widget.onRefresh,
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 16),
            LayoutBuilder(
              builder: (context, constraints) {
                final viewport = MediaQuery.sizeOf(context).width;
                final scale = MediaQuery.textScalerOf(context);
                final columns =
                    viewport >= 1280 && constraints.maxWidth >= scale.scale(465)
                    ? 3
                    : viewport >= 768 &&
                          constraints.maxWidth >= scale.scale(260)
                    ? 2
                    : 1;
                return AckwrapFormColumns(
                  columns: columns,
                  minViewportWidth: 0,
                  minColumnWidth: 0,
                  children: [
                    _dropdown<String>(
                      key: const ValueKey('dns-global-final'),
                      label: strings.defaultServer,
                      value: _final,
                      choices: {
                        ...finalChoices,
                        if (defaultUnavailable)
                          _final: strings.notAvailable(
                            (_label(_final)).toString(),
                          ),
                      },
                      onChanged: widget.busy
                          ? null
                          : (value) => setState(() => _final = value),
                    ),
                    _dropdown<String>(
                      key: const ValueKey('dns-global-proxy-final'),
                      label: strings.agentDnsFinancial,
                      value: _proxy,
                      choices: {
                        ...proxyChoices,
                        if (proxyUnavailable)
                          _proxy: strings.notAvailable(
                            (_label(_proxy)).toString(),
                          ),
                      },
                      validator: (_) => proxyUnavailable
                          ? strings.selectAvailableRemoteServer
                          : null,
                      onChanged: widget.busy
                          ? null
                          : (value) => setState(() => _proxy = value),
                    ),
                    _dropdown<String>(
                      key: const ValueKey('dns-global-strategy'),
                      label: strings.ipReturnPolicy,
                      value: _strategy,
                      choices: {
                        for (final strategy in dnsStrategies)
                          strategy: strategy,
                        if (!dnsStrategies.contains(_strategy))
                          _strategy: _label(_strategy),
                      },
                      onChanged: widget.busy
                          ? null
                          : (value) => setState(() => _strategy = value),
                    ),
                    AckwrapField(
                      label: strings.cacheCapacity,
                      child: TextFormField(
                        key: const ValueKey('dns-global-cache'),
                        controller: _capacity,
                        enabled: !widget.busy,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(errorMaxLines: 2),
                        validator: (text) =>
                            (int.tryParse(text?.trim() ?? '', radix: 10) ??
                                    -1) <
                                0
                            ? strings.enterNonNegativeInteger
                            : null,
                      ),
                    ),
                    AckwrapField(
                      label: strings.clientSubnet,
                      child: TextFormField(
                        key: const ValueKey('dns-global-subnet'),
                        controller: _subnet,
                        enabled: !widget.busy,
                        autocorrect: false,
                        enableSuggestions: false,
                        enableIMEPersonalizedLearning: false,
                        decoration: const InputDecoration(errorMaxLines: 2),
                        validator: (value) => dnsClientSubnetError(value ?? ''),
                      ),
                    ),
                    Padding(
                      padding: EdgeInsets.only(top: columns == 1 ? 0 : 27),
                      child: Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minWidth: 131),
                          child: AckwrapActionButton(
                            label: strings.saveGlobalSettings,
                            icon: Icons.save_outlined,
                            variant: AckwrapButtonVariant.successAction,
                            onPressed: widget.busy
                                ? null
                                : () => _save(mode: false),
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
            const SizedBox(height: 8),
            _DnsHint(strings.proxyDnsFinancialUsedForReal),
            const SizedBox(height: 12),
            Wrap(
              spacing: 14,
              runSpacing: 16,
              children: [
                _flag(
                  'disable_cache',
                  _disableCache,
                  (value) => _disableCache = value,
                ),
                _flag(
                  'disable_expire',
                  _disableExpire,
                  (value) => _disableExpire = value,
                ),
                if (_current.independentCacheSupported)
                  _flag(
                    'independent_cache',
                    _independent,
                    (value) => _independent = value,
                  ),
                _flag(
                  'reverse_mapping',
                  _current.fakeIpEnabled ? _reverse : true,
                  _current.fakeIpEnabled ? (value) => _reverse = value : null,
                ),
              ],
            ),
            if (!_current.fakeIpEnabled) ...[
              const SizedBox(height: 8),
              _DnsHint(strings.redirHostModeAutomaticallyOpensRevers),
            ],
            if (!_current.independentCacheSupported) ...[
              const SizedBox(height: 8),
              _DnsHint(strings.currentCoreSequesteredByDnsTransport),
            ],
            if (_globalError case final error?) ...[
              const SizedBox(height: 8),
              AckwrapNotice(message: error, isError: true),
            ],
          ],
        ),
      ),
    );
    final mode = _DnsCard(
      key: const ValueKey('dns-mode-section'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: 6),
          OverflowBar(
            alignment: MainAxisAlignment.spaceBetween,
            spacing: 12,
            overflowSpacing: 8,
            children: [
              Text(strings.dnsMode, style: theme.textTheme.titleLarge),
              SizedBox(
                width: 238,
                child: Row(
                  spacing: 8,
                  children: [
                    Text(
                      strings.returnMode,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: t.secondary,
                      ),
                    ),
                    Expanded(
                      child: _dropdown<bool>(
                        key: const ValueKey('dns-global-mode'),
                        label: strings.returnMode,
                        showLabel: false,
                        value: _fakeIp,
                        choices: {
                          true: 'FakeIP',
                          false: strings.realIpRedirHost,
                        },
                        onChanged: widget.busy
                            ? null
                            : (value) => setState(() => _fakeIp = value),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          _DnsHint(strings.dnsModeIndependentOfInbound),
          const SizedBox(height: 8),
          _DnsHint(
            _fakeIp
                ? strings.fakeipAaaaaQueryForOpenDefault
                : strings.redirHostQueryReturnsRealAddress,
            muted: false,
          ),
          if (_fakeIp) ...[
            const SizedBox(height: 12),
            AckwrapFormColumns(
              columns: 2,
              minViewportWidth: 768,
              minColumnWidth: 90,
              children: [
                _dnsReadOnly(
                  strings.ipv4AddressPool,
                  _current.fakeIpV4Label,
                  labelStyle: poolLabel,
                ),
                _dnsReadOnly(
                  strings.ipv6AddressPool,
                  _current.fakeIpV6Label,
                  labelStyle: poolLabel,
                ),
              ],
            ),
          ] else ...[
            const SizedBox(height: 8),
            _DnsHint(strings.keepsOldFakeipMapForCache, muted: false),
          ],
          const SizedBox(height: 16),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: AckwrapActionButton(
              label: strings.saveDnsMode,
              size: AckwrapButtonSize.regular,
              variant: AckwrapButtonVariant.primary,
              onPressed: widget.busy ? null : () => _save(mode: true),
            ),
          ),
          if (_modeError case final error?) ...[
            const SizedBox(height: 8),
            AckwrapNotice(message: error, isError: true),
          ],
          const SizedBox(height: 19),
          Divider(height: 1, color: t.line),
          const SizedBox(height: 16),
          Text(strings.otherFunctions, style: theme.textTheme.titleSmall),
          const SizedBox(height: 4),
          _DnsHint(strings.specifiesWhichDnsServerDomainName),
          const SizedBox(height: 16),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: AckwrapActionButton(
              label: strings.realIpException,
              icon: Icons.verified_user_outlined,
              size: AckwrapButtonSize.regular,
              trailing: count == 0
                  ? null
                  : DecoratedBox(
                      decoration: ShapeDecoration(
                        color: t.buttonFill,
                        shape: const StadiumBorder(),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        child: Text(
                          '$count',
                          semanticsLabel: strings.items(count.toString()),
                          style: TextStyle(
                            color: t.text,
                            fontSize: 10,
                            height: 1.5,
                            letterSpacing: 0,
                          ),
                        ),
                      ),
                    ),
              variant: AckwrapButtonVariant.primary,
              onPressed: widget.busy ? null : widget.onExceptions,
            ),
          ),
        ],
      ),
    );
    if (mobile) {
      return _buildMobileCards(
        context,
        t: t,
        theme: theme,
        count: count,
        poolLabel: poolLabel,
        finalChoices: finalChoices,
        proxyChoices: proxyChoices,
        defaultUnavailable: defaultUnavailable,
        proxyUnavailable: proxyUnavailable,
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        if (MediaQuery.sizeOf(context).width < 1024 ||
            constraints.maxWidth <
                MediaQuery.textScalerOf(context).scale(704)) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 16,
            children: [global, mode],
          );
        }
        return Table(
          columnWidths: const {1: FixedColumnWidth(16)},
          defaultVerticalAlignment: TableCellVerticalAlignment.intrinsicHeight,
          children: [
            TableRow(children: [global, const SizedBox.shrink(), mode]),
          ],
        );
      },
    );
  }

  Widget _buildMobileCards(
    BuildContext context, {
    required AckwrapTokens t,
    required ThemeData theme,
    required int count,
    required TextStyle? poolLabel,
    required Map<String, String> finalChoices,
    required Map<String, String> proxyChoices,
    required bool defaultUnavailable,
    required bool proxyUnavailable,
  }) {
    final globalOpen = _globalExpanded || _globalError != null;
    final modeOpen = _modeExpanded || _modeError != null;
    final disclosureStyle =
        ackwrapButtonStyle(
          context,
          variant: AckwrapButtonVariant.ghost,
        ).copyWith(
          minimumSize: WidgetStatePropertyAll(Size(0, t.controlHeight(24))),
          padding: const WidgetStatePropertyAll(EdgeInsets.zero),
        );

    final mobileGlobal = _DnsCard(
      key: const ValueKey('dns-global-section'),
      child: Form(
        key: _globalForm,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              spacing: 4,
              children: [
                Expanded(
                  child: Semantics(
                    expanded: globalOpen,
                    child: TextButton(
                      key: const ValueKey('dns-global-disclosure'),
                      style: disclosureStyle,
                      onPressed: () =>
                          setState(() => _globalExpanded = !_globalExpanded),
                      child: Row(
                        spacing: 6,
                        children: [
                          Icon(Icons.dns_outlined, size: 17, color: t.text),
                          Expanded(
                            child: Text(
                              strings.globalSettings,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleSmall,
                            ),
                          ),
                          AckwrapMobilePill(
                            _enabled ? strings.enable : strings.disable,
                            color: _enabled ? t.success : t.tertiary,
                          ),
                          if (_final.isNotEmpty)
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 76),
                              child: Text(
                                _label(_final),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  fontSize: 11,
                                  color: defaultUnavailable
                                      ? t.warning
                                      : t.secondary,
                                ),
                              ),
                            ),
                          Icon(
                            globalOpen
                                ? Icons.keyboard_arrow_up_rounded
                                : Icons.keyboard_arrow_down_rounded,
                            size: 18,
                            color: t.secondary,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                AckwrapMobileIconBtn(
                  icon: Icons.refresh_rounded,
                  label: strings.refreshDns,
                  width: 28,
                  height: 28,
                  onPressed: widget.onRefresh,
                ),
              ],
            ),
            Visibility(
              visible: globalOpen,
              maintainState: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SizedBox(height: 10),
                  Divider(height: 1, color: t.line),
                  const SizedBox(height: 10),
                  _flag(
                    strings.enableDnsAdministration,
                    _enabled,
                    (value) => _enabled = value,
                  ),
                  const SizedBox(height: 10),
                  _dropdown<String>(
                    key: const ValueKey('dns-global-final'),
                    label: strings.defaultServer,
                    value: _final,
                    choices: {
                      ...finalChoices,
                      if (defaultUnavailable)
                        _final: strings.notAvailable(
                          (_label(_final)).toString(),
                        ),
                    },
                    onChanged: widget.busy
                        ? null
                        : (value) => setState(() => _final = value),
                  ),
                  const SizedBox(height: 8),
                  _dropdown<String>(
                    key: const ValueKey('dns-global-proxy-final'),
                    label: strings.agentDnsFinancial,
                    value: _proxy,
                    choices: {
                      ...proxyChoices,
                      if (proxyUnavailable)
                        _proxy: strings.notAvailable(
                          (_label(_proxy)).toString(),
                        ),
                    },
                    validator: (_) => proxyUnavailable
                        ? strings.selectAvailableRemoteServer
                        : null,
                    onChanged: widget.busy
                        ? null
                        : (value) => setState(() => _proxy = value),
                  ),
                  const SizedBox(height: 8),
                  _dropdown<String>(
                    key: const ValueKey('dns-global-strategy'),
                    label: strings.ipReturnPolicy,
                    value: _strategy,
                    choices: {
                      for (final strategy in dnsStrategies) strategy: strategy,
                      if (!dnsStrategies.contains(_strategy))
                        _strategy: _label(_strategy),
                    },
                    onChanged: widget.busy
                        ? null
                        : (value) => setState(() => _strategy = value),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 8,
                    children: [
                      Expanded(
                        child: AckwrapField(
                          label: strings.cacheCapacity,
                          child: TextFormField(
                            key: const ValueKey('dns-global-cache'),
                            controller: _capacity,
                            enabled: !widget.busy,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(errorMaxLines: 2),
                            validator: (text) =>
                                (int.tryParse(text?.trim() ?? '', radix: 10) ??
                                        -1) <
                                    0
                                ? strings.enterNonNegativeInteger
                                : null,
                          ),
                        ),
                      ),
                      Expanded(
                        child: AckwrapField(
                          label: strings.clientSubnet,
                          child: TextFormField(
                            key: const ValueKey('dns-global-subnet'),
                            controller: _subnet,
                            enabled: !widget.busy,
                            autocorrect: false,
                            enableSuggestions: false,
                            enableIMEPersonalizedLearning: false,
                            decoration: const InputDecoration(errorMaxLines: 2),
                            validator: (value) =>
                                dnsClientSubnetError(value ?? ''),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 12,
                    runSpacing: 10,
                    children: [
                      _flag(
                        'disable_cache',
                        _disableCache,
                        (value) => _disableCache = value,
                      ),
                      _flag(
                        'disable_expire',
                        _disableExpire,
                        (value) => _disableExpire = value,
                      ),
                      if (_current.independentCacheSupported)
                        _flag(
                          'independent_cache',
                          _independent,
                          (value) => _independent = value,
                        ),
                      _flag(
                        'reverse_mapping',
                        _current.fakeIpEnabled ? _reverse : true,
                        _current.fakeIpEnabled
                            ? (value) => _reverse = value
                            : null,
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  _DnsHint(strings.proxyDnsFinancialUsedForReal),
                  if (!_current.fakeIpEnabled) ...[
                    const SizedBox(height: 6),
                    _DnsHint(strings.redirHostModeAutomaticallyOpensRevers),
                  ],
                  if (!_current.independentCacheSupported) ...[
                    const SizedBox(height: 6),
                    _DnsHint(strings.currentCoreSequesteredByDnsTransport),
                  ],
                  if (_globalError case final error?) ...[
                    const SizedBox(height: 8),
                    AckwrapNotice(message: error, isError: true),
                  ],
                  const SizedBox(height: 10),
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: AckwrapActionButton(
                      label: strings.saveGlobalSettings,
                      icon: Icons.save_outlined,
                      size: AckwrapButtonSize.table,
                      variant: AckwrapButtonVariant.successAction,
                      onPressed: widget.busy ? null : () => _save(mode: false),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );

    final mobileMode = _DnsCard(
      key: const ValueKey('dns-mode-section'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            expanded: modeOpen,
            child: TextButton(
              key: const ValueKey('dns-mode-disclosure'),
              style: disclosureStyle,
              onPressed: () => setState(() => _modeExpanded = !_modeExpanded),
              child: Row(
                spacing: 6,
                children: [
                  Icon(Icons.alt_route_rounded, size: 17, color: t.text),
                  Expanded(
                    child: Text(
                      strings.dnsMode,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall,
                    ),
                  ),
                  AckwrapMobilePill(
                    '${_fakeIp ? 'FakeIP' : 'redir-host'}${count > 0 ? ' · $count' : ''}',
                    highlight: _fakeIp,
                  ),
                  Icon(
                    modeOpen
                        ? Icons.keyboard_arrow_up_rounded
                        : Icons.keyboard_arrow_down_rounded,
                    size: 18,
                    color: t.secondary,
                  ),
                ],
              ),
            ),
          ),
          Visibility(
            visible: modeOpen,
            maintainState: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(height: 10),
                Divider(height: 1, color: t.line),
                const SizedBox(height: 10),
                Row(
                  spacing: 8,
                  children: [
                    Text(
                      strings.returnMode,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: t.secondary,
                      ),
                    ),
                    Expanded(
                      child: _dropdown<bool>(
                        key: const ValueKey('dns-global-mode'),
                        label: strings.returnMode,
                        showLabel: false,
                        value: _fakeIp,
                        choices: {
                          true: 'FakeIP',
                          false: strings.realIpRedirHost,
                        },
                        onChanged: widget.busy
                            ? null
                            : (value) => setState(() => _fakeIp = value),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                _DnsHint(strings.dnsModeIndependentOfInbound),
                const SizedBox(height: 6),
                _DnsHint(
                  _fakeIp
                      ? strings.fakeipAaaaaQueryForOpenDefault
                      : strings.redirHostQueryReturnsRealAddress,
                  muted: false,
                ),
                if (_fakeIp) ...[
                  const SizedBox(height: 10),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 8,
                    children: [
                      Expanded(
                        child: _dnsReadOnly(
                          strings.ipv4AddressPool,
                          _current.fakeIpV4Label,
                          labelStyle: poolLabel,
                        ),
                      ),
                      Expanded(
                        child: _dnsReadOnly(
                          strings.ipv6AddressPool,
                          _current.fakeIpV6Label,
                          labelStyle: poolLabel,
                        ),
                      ),
                    ],
                  ),
                ] else ...[
                  const SizedBox(height: 6),
                  _DnsHint(strings.keepsOldFakeipMapForCache, muted: false),
                ],
                if (_modeError case final error?) ...[
                  const SizedBox(height: 8),
                  AckwrapNotice(message: error, isError: true),
                ],
                const SizedBox(height: 10),
                Divider(height: 1, color: t.line),
                const SizedBox(height: 10),
                _DnsHint(strings.specifiesWhichDnsServerDomainName),
                const SizedBox(height: 10),
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    AckwrapActionButton(
                      label: strings.realIpException,
                      icon: Icons.verified_user_outlined,
                      size: AckwrapButtonSize.table,
                      trailing: count == 0 ? null : AckwrapMobilePill('$count'),
                      variant: AckwrapButtonVariant.secondary,
                      onPressed: widget.busy ? null : widget.onExceptions,
                    ),
                    AckwrapActionButton(
                      label: strings.saveDnsMode,
                      size: AckwrapButtonSize.table,
                      variant: AckwrapButtonVariant.primary,
                      onPressed: widget.busy ? null : () => _save(mode: true),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [mobileGlobal, mobileMode],
    );
  }

  Widget _flag(String label, bool value, ValueChanged<bool>? setValue) =>
      AckwrapCheckbox(
        label: label,
        inline: true,
        value: value,
        onChanged: widget.busy || setValue == null
            ? null
            : (next) => setState(() => setValue(next)),
      );
}

class _DnsHint extends StatelessWidget {
  const _DnsHint(this.message, {this.muted = true});
  final String message;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    return Text(
      message,
      style: Theme.of(context).textTheme.bodySmall?.copyWith(
        height: 4 / 3,
        letterSpacing: 0,
        color: muted ? t.tertiary : t.secondary,
      ),
    );
  }
}

Iterable<DnsRule> _realIpRules(List<DnsRule> rules, List<DnsServer> servers) {
  final tags = {
    for (final server in servers)
      if (!server.isFakeIp) server.tag,
  };
  return rules.where(
    (rule) => rule.domainMatch != null && tags.contains(rule.server),
  );
}

class _DnsExceptions extends StatelessWidget {
  const _DnsExceptions({required this.rules, required this.servers});

  final List<DnsRule> rules;
  final List<DnsServer> servers;

  @override
  Widget build(BuildContext context) {
    final items = _realIpRules(rules, servers).toList(growable: false);
    final choices = {
      for (final server in servers)
        if (server.enabled && !server.isFakeIp) server.tag,
    };
    final columns = [
      (strings.typeLabel, 128),
      (strings.domainName, 320),
      ('DNS Server', 134),
      (strings.status, 78),
    ];
    List<Widget> cells(DnsRule rule) {
      final match = rule.domainMatch!;
      return [
        Text(dnsDomainConditions[match.condition]!),
        AckwrapTableText(match.values.join('、')),
        AckwrapTableText(
          '${_label(rule.server)}${choices.contains(rule.server) ? '' : strings.notAvailable2}',
        ),
        Text(rule.enabled ? strings.enable : strings.disable),
      ];
    }

    final t = AckwrapTokens.of(context);
    final mobile = t.mobile || SystemVpnScope.maybeOf(context) != null;
    final compactTable = mobile || MediaQuery.sizeOf(context).width < 640;
    return AckwrapDialog(
      title: Text(strings.realIpException),
      size: AckwrapDialogSize.wide,
      focusClose: true,
      panelKey: const ValueKey('dns-exceptions-panel'),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: mobile ? 10 : 16,
        children: [
          Text(strings.theseDomainNamesReturnedToReal),
          if (compactTable)
            AckwrapMobileTable(
              key: const ValueKey('dns-exceptions-table'),
              rowCount: items.length,
              rowKey: (index) => ValueKey(items[index].id),
              empty: Padding(
                padding: const EdgeInsets.symmetric(vertical: 20),
                child: Text(
                  strings.noRealIpException,
                  textAlign: TextAlign.center,
                ),
              ),
              columns: [
                AckwrapMobileColumn(strings.domainName, horizontalPadding: 8),
                const AckwrapMobileColumn(
                  'DNS',
                  width: 82,
                  align: TextAlign.center,
                  cellAlignment: Alignment.center,
                ),
                AckwrapMobileColumn(
                  strings.status,
                  width: 54,
                  align: TextAlign.center,
                  cellAlignment: Alignment.center,
                ),
              ],
              cells: (_, index, _) {
                final rule = items[index];
                final match = rule.domainMatch!;
                return [
                  AckwrapMobileTitleCell(
                    title: match.values.join('、'),
                    dimmed: !rule.enabled,
                    subtitle: dnsDomainConditions[match.condition],
                  ),
                  Text(
                    '${_label(rule.server)}${choices.contains(rule.server) ? '' : strings.notAvailable2}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11),
                  ),
                  AckwrapMobilePill(
                    rule.enabled ? strings.enable : strings.disable,
                    color: rule.enabled ? t.success : t.tertiary,
                  ),
                ];
              },
            )
          else
            _dnsTable(
              key: const ValueKey('dns-exceptions-table'),
              columns: columns,
              count: items.length,
              rowKey: (index) => ValueKey(items[index].id),
              empty: strings.noRealIpException,
              cells: (_, index) => cells(items[index]),
              cards: (_, index) {
                final fields = cells(items[index]);
                return AckwrapTableCard(
                  key: ValueKey(items[index].id),
                  fields: [
                    for (final (i, (name, _)) in columns.indexed)
                      AckwrapTableField(name, fields[i]),
                  ],
                  actions: const [],
                );
              },
            ),
        ],
      ),
      actions: [
        AckwrapActionButton(
          label: strings.close,
          onPressed: () => Navigator.of(context).pop(false),
        ),
        AckwrapActionButton(
          label: strings.goToDnsRules,
          onPressed: () => Navigator.of(context).pop(true),
        ),
      ],
    );
  }
}
