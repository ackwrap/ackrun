part of 'acktier_page.dart';

class _AckTierConfig extends StatefulWidget {
  const _AckTierConfig({
    required this.api,
    required this.files,
    required this.status,
    required this.busy,
    required this.onSaved,
    required this.onDeleted,
  });

  final AckTierApi api;
  final AckTierFiles files;
  final tier.Json? status;
  final bool busy;
  final ValueChanged<String> onSaved;
  final VoidCallback onDeleted;

  @override
  State<_AckTierConfig> createState() => _AckTierConfigState();
}

class _AckTierConfigState extends State<_AckTierConfig> {
  final _dialogs = SourceDialogScope();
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
  void dispose() {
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

  Future<void> _delete() async {
    final deleted = await _dialogs.show<bool>(
      context,
      (_) => AdvancedEditDialog<bool>(
        title: strings.ackTierDeleteEnrollment,
        label: strings.delete,
        active: () => mounted,
        variant: AckwrapButtonVariant.danger,
        content: (_) => Text(strings.ackTierDeleteEnrollmentHint),
        submit: () async {
          await widget.api.deleteEnrollment();
          return true;
        },
      ),
    );
    if (mounted && deleted == true) {
      _ackTierSuccess(context, strings.ackTierEnrollmentDeleted);
      widget.onDeleted();
    }
  }

  @override
  Widget build(BuildContext context) {
    final disabled = _saving || widget.busy;
    if (_preferences == null) {
      return AdvancedToolScroll(
        children: [
          if (_error == null)
            const LinearProgressIndicator()
          else ...[
            _ackTierError(_error),
            AckwrapActionButton(label: strings.refresh, onPressed: _load),
          ],
        ],
      );
    }
    return AdvancedToolScroll(
      children: [
        tier.CockpitSectionCard(
          title: strings.ackTierConfigTab,
          icon: Icons.settings_outlined,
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
            tier.CockpitField(
              controller: _ca,
              label: strings.ackTierTlsCaFile,
              enabled: !disabled,
            ),
            tier.CockpitSelectField<String>(
              value: _relay,
              label: strings.ackTierRelayMode,
              items: [
                cockpit.DropdownMenuItem(
                  value: 'off',
                  child: Text(strings.ackTierRelayOff),
                ),
                cockpit.DropdownMenuItem(
                  value: 'auto',
                  child: Text(strings.ackTierRelayAuto),
                ),
                cockpit.DropdownMenuItem(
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
            tier.CockpitSwitchTile(
              title: strings.ackTierEnableUpnp,
              value: _upnp,
              onChanged: disabled ? null : (v) => setState(() => _upnp = v),
            ),
            tier.CockpitSwitchTile(
              title: strings.ackTierEnableLanDiscovery,
              value: _lan,
              onChanged: disabled ? null : (v) => setState(() => _lan = v),
            ),
            tier.CockpitSwitchTile(
              title: strings.ackTierAllowInsecureHttp,
              value: _http,
              onChanged: disabled ? null : (v) => setState(() => _http = v),
            ),
            if (_error != null) _ackTierError(_error),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                AckwrapActionButton(
                  label: strings.ackTierSaveConfig,
                  icon: Icons.save_rounded,
                  variant: AckwrapButtonVariant.primary,
                  onPressed: disabled ? null : _save,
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
        AbsorbPointer(
          absorbing: disabled,
          child: tier.TransportListenersPanel(
            configuration: _listeners,
            status: widget.status,
          ),
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: AckwrapActionButton(
            label: strings.ackTierDeleteEnrollment,
            icon: Icons.delete_outline_rounded,
            onPressed: disabled ? null : _delete,
          ),
        ),
      ],
    );
  }
}
