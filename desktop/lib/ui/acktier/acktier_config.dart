part of 'acktier_page.dart';

class _AckTierConfig extends StatefulWidget {
  const _AckTierConfig({
    required this.api,
    required this.backend,
    required this.trustedStatus,
    required this.onTrustedPaired,
    required this.onOpenPolicy,
    required this.onRefresh,
    required this.onResumeP2P,
    required this.files,
    required this.status,
    required this.runtime,
    required this.busy,
    required this.onJoin,
    required this.onRestart,
    required this.onSaved,
    required this.onDeleted,
    required this.onP2PDeleted,
  });

  final AckTierApi api;
  final AckwrapNodeBackend backend;
  final AckTierTrustedNodeStatus? trustedStatus;
  final Future<void> Function(String serverUrl) onTrustedPaired;
  final VoidCallback? onOpenPolicy;
  final VoidCallback onRefresh;
  final VoidCallback onResumeP2P;
  final AckTierFiles files;
  final tier.Json? status;
  final AckTierStatus? runtime;
  final bool busy;
  final ValueChanged<String>? onJoin;
  final VoidCallback? onRestart;
  final ValueChanged<String> onSaved;
  final VoidCallback onDeleted;
  final VoidCallback onP2PDeleted;

  @override
  State<_AckTierConfig> createState() => _AckTierConfigState();
}

class _AckTierConfigState extends State<_AckTierConfig> {
  final _dialogs = SourceDialogScope();
  final _p2pDialogs = SourceDialogScope();
  final _url = TextEditingController();
  final _hostname = TextEditingController();
  final _ca = TextEditingController();
  final _limit = TextEditingController();
  final _trust = TextEditingController();
  late final _listeners = tier.TransportListenerConfiguration(
    load: () async => _preferences!.listeners,
    save: _saveListeners,
  );
  AckTierPreferences? _preferences;
  Object? _error;
  bool _saving = false;
  bool _upnp = false;
  bool _lan = false;
  bool _http = false;
  bool _trusted = false;
  String _relay = 'off';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(_AckTierConfig oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.runtime?.p2p?['networkId'] !=
            widget.runtime?.p2p?['networkId'] ||
        oldWidget.runtime?.mode != widget.runtime?.mode) {
      _p2pDialogs.dispose();
    }
  }

  @override
  void dispose() {
    _p2pDialogs.dispose();
    _dialogs.dispose();
    for (final controller in [_url, _hostname, _ca, _limit, _trust]) {
      controller.dispose();
    }
    super.dispose();
  }

  void _apply(AckTierPreferences prefs) {
    _preferences = prefs;
    _url.text = prefs.serverUrl;
    _hostname.text = prefs.hostname;
    _ca.text = prefs.tlsCaFile;
    _limit.text = prefs.relayMaxMbps.toString().replaceFirst(
      RegExp(r'\.0$'),
      '',
    );
    _relay = prefs.relayMode;
    _upnp = prefs.enableUpnp;
    _lan = prefs.enableLanDiscovery;
    _http = prefs.allowInsecureHttp;
    _trusted = prefs.ownerTrustConfigured;
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final prefs = await widget.api.preferences();
      if (mounted) setState(() => _apply(prefs));
    } catch (error) {
      if (mounted) setState(() => _error = error);
    }
  }

  Future<void> _saveListeners(tier.TransportListeners listeners) async {
    try {
      await widget.api.saveTransportListeners(listeners);
      if (!mounted) return;
      final saved = (await widget.api.preferences()).listeners;
      if (tier.TransportListenerProtocol.values.any(
        (p) => saved.address(p) != listeners.address(p),
      )) {
        throw ApiException(strings.ackTierConfigFailed);
      }
    } on ApiException catch (error) {
      throw tier.AppFailure('ackwrap', error.message);
    }
  }

  Future<void> _save() async {
    final limit = double.tryParse(_limit.text.trim());
    if (limit == null || !limit.isFinite || limit < 0) {
      setState(() => _error = ApiException(strings.ackTierInvalidRelayLimit));
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final saved = await widget.api.savePreferences(
        serverUrl: _url.text.trim(),
        hostname: _hostname.text.trim(),
        tlsCaFile: _ca.text.trim(),
        allowInsecureHttp: _http,
        enableUpnp: _upnp,
        enableLanDiscovery: _lan,
        relayMode: _relay,
        relayMaxMbps: limit,
      );
      if (!mounted) return;
      _apply(saved);
      widget.onSaved(saved.serverUrl);
      _ackTierSuccess(context, strings.ackTierConfigSaved);
    } catch (error) {
      if (mounted) _error = error;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _importTrust() async {
    _trust.clear();
    final saved = await _dialogs.show<bool>(
      context,
      (_) => AdvancedEditDialog<bool>(
        title: strings.ackTierImportTrust,
        active: () => mounted,
        content: (saving) => _TrustInput(
          files: widget.files,
          controller: _trust,
          saving: saving,
        ),
        submit: () async {
          await widget.api.saveOwnerTrust(_trust.text);
          return true;
        },
      ),
    );
    if (!mounted) return;
    _trust.clear();
    if (saved == true) {
      setState(() => _trusted = true);
      _ackTierSuccess(context, strings.ackTierTrustSaved);
    }
  }

  Future<void> _openPairTrustedDialog() async {
    final pairedUrl = await _dialogs.show<String>(
      context,
      (_) => _AckTierTrustedPairDialog(
        api: widget.api,
        initialUrl: _url.text.trim(),
        active: () => mounted,
      ),
    );
    if (!mounted || pairedUrl == null) return;
    _url.text = pairedUrl;
    await widget.onTrustedPaired(pairedUrl);
  }

  Future<void> _delete({bool p2p = false, bool unbindTrusted = false}) async {
    final initial = widget.runtime;
    final paired = widget.trustedStatus?.paired;
    final title = p2p
        ? strings.ackTierP2PDelete
        : (unbindTrusted
              ? strings.ackTierTrustedUnbind
              : strings.ackTierDeleteEnrollment);
    final hint = p2p
        ? strings.ackTierP2PDeleteHint
        : (unbindTrusted
              ? strings.ackTierTrustedUnbindHint
              : strings.ackTierDeleteEnrollmentHint);
    final deleted = await _dialogs.show<bool>(
      context,
      (_) => AdvancedEditDialog<bool>(
        title: title,
        label: unbindTrusted ? strings.ackTierTrustedUnbind : strings.delete,
        active: () => mounted,
        variant: AckwrapButtonVariant.danger,
        content: (_) => Text(hint),
        submit: () async {
          final current = widget.runtime;
          if (widget.busy ||
              initial == null ||
              current == null ||
              current.state != initial.state ||
              current.p2pSaved != initial.p2pSaved ||
              current.p2p?['networkId'] != initial.p2p?['networkId'] ||
              widget.trustedStatus?.paired != paired) {
            throw ApiException(
              strings.connectionOrConfigurationStatusHasChanged,
            );
          }
          if (p2p) {
            await widget.api.deleteP2P();
          } else {
            await widget.api.deleteEnrollment();
          }
          return true;
        },
      ),
    );
    if (mounted && deleted == true) {
      _ackTierSuccess(
        context,
        p2p ? strings.ackTierP2PDeleted : strings.ackTierEnrollmentDeleted,
      );
      if (p2p) {
        widget.onP2PDeleted();
      } else {
        widget.onDeleted();
      }
    }
  }

  Widget _trustedSignerCard(
    BuildContext context,
    AckTierTrustedNodeStatus trusted, {
    required bool disabled,
  }) {
    final paired = trusted.paired;
    final versionLabel =
        trusted.versionText.isNotEmpty && trusted.versionText != '0'
        ? 'v${trusted.versionText}'
        : strings.ackTierNotPublished;
    return tier.CockpitSectionCard(
      key: const ValueKey('acktier-trusted-card'),
      title: strings.ackTierTrustedCardTitle,
      icon: Icons.verified_user_outlined,
      padding: const EdgeInsets.all(16),
      trailing: tier.CockpitStatusPill(
        label: paired
            ? strings.ackTierTrustedPairedBadge
            : strings.ackTierTrustedUnpairedBadge,
        tone: paired ? tier.PillTone.ok : tier.PillTone.neutral,
        dot: paired,
        compact: true,
      ),
      children: [
        Text(
          strings.ackTierTrustedCardDesc,
          style: Theme.of(context).textTheme.bodySmall,
        ),
        if (paired) ...[
          tier.CockpitInsetBox(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 6,
              children: [
                if (trusted.serverUrl.isNotEmpty)
                  tier.CockpitMetaRow(
                    label: strings.ackTierServerUrl,
                    value: trusted.serverUrl,
                    monospace: true,
                  ),
                tier.CockpitMetaRow(
                  label: strings.ackTierCurrentAuthorization,
                  value: versionLabel,
                  divider: trusted.serverUrl.isNotEmpty,
                ),
                if (trusted.expiresAt != null)
                  tier.CockpitMetaRow(
                    label: strings.ackTierExpires,
                    value: _ackTierTime(context, trusted.expiresAt),
                    divider: true,
                  ),
              ],
            ),
          ),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              AckwrapActionButton(
                key: const ValueKey('acktier-trusted-open-policy'),
                label: strings.ackTierTrustedManagePolicy,
                icon: Icons.verified_user_outlined,
                variant: AckwrapButtonVariant.primary,
                onPressed: disabled ? null : widget.onOpenPolicy,
              ),
              AckwrapActionButton(
                key: const ValueKey('acktier-trusted-unbind'),
                label: strings.ackTierTrustedUnbind,
                icon: Icons.link_off_rounded,
                onPressed: disabled ? null : () => _delete(unbindTrusted: true),
              ),
            ],
          ),
        ] else
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: AckwrapActionButton(
              key: const ValueKey('acktier-trusted-pair-open'),
              label: strings.ackTierTrustedPair,
              icon: Icons.verified_user_outlined,
              variant: AckwrapButtonVariant.primary,
              onPressed: disabled ? null : _openPairTrustedDialog,
            ),
          ),
      ],
    );
  }

  Widget _configurationCard({required bool disabled}) {
    final publicKey = _ackTierText(widget.status?['selfNodePublicKey']);
    final interfaceName = _ackTierName(
      widget.runtime?.interfaceName ?? '',
      _ackTierText(widget.status?['tunName']),
    );
    final mode = switch (widget.runtime?.mode) {
      'standalone' => strings.ackTierStandalone,
      'shared' => strings.ackTierSharedTun,
      _ => '',
    };
    return tier.CockpitSectionCard(
      title: strings.ackTierConfigTitle,
      icon: Icons.tune_rounded,
      padding: const EdgeInsets.all(16),
      trailing: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (widget.onRestart != null)
            AckwrapActionButton(
              label: strings.ackTierRestart,
              icon: Icons.restart_alt_rounded,
              onPressed: disabled ? null : widget.onRestart,
            ),
          AckwrapActionButton(
            label: strings.ackTierSaveConfig,
            icon: Icons.save_rounded,
            variant: AckwrapButtonVariant.primary,
            onPressed: disabled ? null : _save,
          ),
        ],
      ),
      children: [
        const Divider(height: 1),
        if (_error != null) _ackTierError(_error),
        tier.CockpitResponsiveGrid(
          minItemWidth: 420,
          maxColumns: 2,
          spacing: 24,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 12,
              children: [
                const tier.CockpitPanelHeader(
                  title: 'Control plane & identity',
                  icon: Icons.fingerprint_rounded,
                ),
                tier.CockpitResponsiveGrid(
                  minItemWidth: 204,
                  maxColumns: 2,
                  children: [
                    tier.CockpitField(
                      controller: _url,
                      label: strings.ackTierServerUrl,
                      enabled: !disabled,
                      hint: 'https://mesh.example.com',
                    ),
                    tier.CockpitField(
                      controller: _hostname,
                      label: strings.ackTierHostname,
                      enabled: !disabled,
                      hint: strings.ackTierHostnameHint,
                    ),
                  ],
                ),
                tier.CockpitField(
                  controller: _ca,
                  label: strings.ackTierTlsCaFile,
                  enabled: !disabled,
                ),
                tier.CockpitSwitchTile(
                  title: strings.ackTierAllowInsecureHttp,
                  value: _http,
                  onChanged: disabled ? null : (v) => setState(() => _http = v),
                ),
                if (publicKey.isNotEmpty)
                  tier.DevicePublicKeyBanner(nodeKey: publicKey),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (widget.onJoin case final join?)
                      AckwrapActionButton(
                        label: strings.ackTierJoin,
                        icon: Icons.add_link_rounded,
                        onPressed: disabled
                            ? null
                            : () => join(_url.text.trim()),
                      ),
                    AckwrapActionButton(
                      label: strings.ackTierImportTrust,
                      icon: Icons.verified_user_outlined,
                      onPressed: disabled ? null : _importTrust,
                    ),
                    if (_trusted)
                      const tier.CockpitStatusPill(
                        label: 'owner-trust.json',
                        tone: tier.PillTone.ok,
                      ),
                  ],
                ),
              ],
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 12,
              children: [
                const tier.CockpitPanelHeader(
                  title: 'TUN & routing',
                  icon: Icons.router_outlined,
                ),
                if (mode.isNotEmpty || interfaceName.isNotEmpty)
                  tier.CockpitMetaRow(
                    label: 'TUN',
                    value: [
                      if (mode.isNotEmpty) mode,
                      if (interfaceName.isNotEmpty) interfaceName,
                    ].join(' · '),
                  ),
                for (final key in ['ipv4', 'ipv6'])
                  if (widget.status?[key] case final String address
                      when address.isNotEmpty)
                    tier.CockpitMetaRow(
                      label: key == 'ipv4' ? 'IPv4' : 'IPv6',
                      value: address,
                    ),
                Text(
                  strings.ackTierManagedTun,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                tier.CockpitResponsiveGrid(
                  minItemWidth: 204,
                  maxColumns: 2,
                  children: [
                    tier.CockpitSelectField<String>(
                      value: _relay,
                      label: strings.ackTierRelayMode,
                      items: [
                        DropdownMenuItem(
                          value: 'off',
                          child: Text(strings.ackTierRelayOff),
                        ),
                        DropdownMenuItem(
                          value: 'auto',
                          child: Text(strings.ackTierRelayAuto),
                        ),
                        DropdownMenuItem(
                          value: 'on',
                          child: Text(strings.ackTierRelayOn),
                        ),
                      ],
                      onChanged: disabled
                          ? null
                          : (v) {
                              if (v != null) setState(() => _relay = v);
                            },
                    ),
                    tier.CockpitField(
                      controller: _limit,
                      label: strings.ackTierRelayMaxMbps,
                      enabled: !disabled,
                    ),
                  ],
                ),
                tier.CockpitResponsiveGrid(
                  minItemWidth: 210,
                  maxColumns: 2,
                  children: [
                    tier.CockpitSwitchTile(
                      title: strings.ackTierEnableUpnp,
                      value: _upnp,
                      onChanged: disabled
                          ? null
                          : (v) => setState(() => _upnp = v),
                    ),
                    tier.CockpitSwitchTile(
                      title: strings.ackTierEnableLanDiscovery,
                      value: _lan,
                      onChanged: disabled
                          ? null
                          : (v) => setState(() => _lan = v),
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final disabled = _saving || widget.busy;
    if (_preferences == null) {
      return AdvancedToolScroll(
        children: [
          if (_error == null)
            Text(strings.loading)
          else ...[
            _ackTierError(_error),
            AckwrapActionButton(label: strings.refresh, onPressed: _load),
          ],
        ],
      );
    }
    final p2p = widget.runtime?.p2p;
    final centerActive = p2p == null && widget.runtime?.mode.isNotEmpty == true;
    final savedP2P =
        widget.runtime?.p2pSaved == true && p2p == null && !centerActive;
    final trusted = widget.trustedStatus;
    return AdvancedToolScroll(
      children: [
        _configurationCard(disabled: disabled),
        if (trusted != null && trusted.supported && p2p == null)
          _trustedSignerCard(context, trusted, disabled: disabled),
        AbsorbPointer(
          absorbing: disabled,
          child: tier.TransportListenersPanel(
            configuration: _listeners,
            status: widget.status,
          ),
        ),
        _AckTierNodeDialogs(
          scope: _p2pDialogs,
          child: tier.DecentralizedMeshCard(
            backend: widget.backend,
            status: {
              'decentralized': p2p ?? const {'enabled': false},
            },
            initialHostname: _hostname.text.trim(),
            busy: disabled || centerActive || widget.runtime == null,
            onStatusChanged: widget.onRefresh,
          ),
        ),
        if (centerActive) AckwrapNotice(message: strings.ackTierP2PConflict),
        if (savedP2P) AckwrapNotice(message: strings.ackTierP2PSaved),
        if (p2p == null)
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (savedP2P) ...[
                AckwrapActionButton(
                  label: strings.ackTierP2PResume,
                  icon: Icons.play_arrow_rounded,
                  onPressed: disabled ? null : widget.onResumeP2P,
                ),
                AckwrapActionButton(
                  label: strings.ackTierP2PDelete,
                  icon: Icons.delete_outline_rounded,
                  onPressed: disabled ? null : () => _delete(p2p: true),
                ),
              ],
              AckwrapActionButton(
                label: strings.ackTierDeleteEnrollment,
                icon: Icons.delete_outline_rounded,
                onPressed: disabled ? null : () => _delete(),
              ),
            ],
          ),
      ],
    );
  }
}

class _AckTierTrustedPairDialog extends StatefulWidget {
  const _AckTierTrustedPairDialog({
    required this.api,
    required this.initialUrl,
    required this.active,
  });

  final AckTierApi api;
  final String initialUrl;
  final bool Function() active;

  @override
  State<_AckTierTrustedPairDialog> createState() =>
      _AckTierTrustedPairDialogState();
}

class _AckTierTrustedPairDialogState extends State<_AckTierTrustedPairDialog> {
  late final _url = TextEditingController(text: widget.initialUrl);
  final _code = TextEditingController();
  final _urlField = GlobalKey();
  final _codeField = GlobalKey();
  GlobalKey? _invalidField;

  @override
  void dispose() {
    _url.dispose();
    _code.dispose();
    super.dispose();
  }

  String get _serverUrl => _url.text.trim().replaceAll(RegExp(r'/+$'), '');

  bool _validate() {
    final parsed = Uri.tryParse(_serverUrl);
    final code = _code.text.trim();
    GlobalKey? invalid;
    if (parsed == null ||
        !const {'http', 'https'}.contains(parsed.scheme) ||
        parsed.host.isEmpty ||
        parsed.userInfo.isNotEmpty ||
        parsed.path.isNotEmpty ||
        parsed.hasQuery ||
        parsed.hasFragment) {
      invalid = _urlField;
    } else if (code.length != 32 || RegExp(r'\s').hasMatch(code)) {
      invalid = _codeField;
    }
    setState(() => _invalidField = invalid);
    if (invalid == null) return true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _invalidField != invalid) return;
      final anchor = invalid?.currentContext;
      if (anchor != null) {
        // Keep the first field at the top or the last error above the footer.
        unawaited(
          Scrollable.ensureVisible(
            anchor,
            alignment: invalid == _codeField ? 1 : 0,
          ),
        );
      }
    });
    return false;
  }

  Future<String> _submit() async {
    final serverUrl = _serverUrl;
    await widget.api.pairTrustedNode(
      serverUrl: serverUrl,
      code: _code.text.trim(),
    );
    return serverUrl;
  }

  Widget _field(GlobalKey key, String error, Widget input) => Column(
    key: key,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 6,
    children: [
      input,
      if (_invalidField == key)
        Semantics(
          liveRegion: true,
          child: Text(
            error,
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(color: Theme.of(context).colorScheme.error),
          ),
        ),
    ],
  );

  @override
  Widget build(BuildContext context) => AdvancedEditDialog<String>(
    title: strings.ackTierTrustedPair,
    label: strings.ackTierTrustedPairSubmit,
    active: widget.active,
    validate: _validate,
    submit: _submit,
    content: (saving) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        _field(
          _urlField,
          strings.ackTierInvalidUrl,
          advancedTextField(
            strings.ackTierServerUrl,
            _url,
            key: const ValueKey('acktier-trusted-pair-url'),
            enabled: !saving,
            hint: 'https://mesh.example.com',
          ),
        ),
        _field(
          _codeField,
          strings.ackTierTrustedPairInvalidCode,
          advancedTextField(
            strings.ackTierTrustedPairCode,
            _code,
            key: const ValueKey('acktier-trusted-pair-code'),
            enabled: !saving,
            hint: strings.ackTierTrustedPairCodeHint,
          ),
        ),
      ],
    ),
  );
}
