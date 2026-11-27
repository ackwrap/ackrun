part of 'settings_page.dart';

class _NtpPane extends _SettingsPane<NtpSettings> {
  const _NtpPane({super.key, required super.api, required super.revision});

  @override
  State<_NtpPane> createState() => _NtpPaneState();
}

class _NtpPaneState extends State<_NtpPane>
    with _SettingsState<NtpSettings, _NtpPane> {
  final _form = GlobalKey<FormState>();
  final _host = TextEditingController();
  final _port = TextEditingController();
  final _interval = TextEditingController();
  bool _enabled = false;
  String _detour = 'direct';

  @override
  Future<NtpSettings> read(DesktopSettingsApi api) => api.getNtp();

  @override
  void populate(NtpSettings saved) {
    _enabled = saved.enabled;
    _host.text = saved.server;
    _port.text = '${saved.port}';
    _interval.text = saved.interval;
    _detour = saved.detour;
  }

  @override
  void dispose() {
    _host.dispose();
    _port.dispose();
    _interval.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final saved = _saved;
    if (saved == null || !_validateSettings(_form)) return;
    final current = (
      enabled: _enabled,
      server: _enabled ? _host.text.trim() : saved.server,
      port: _enabled ? int.parse(_port.text) : saved.port,
      interval: _enabled ? _interval.text.trim() : saved.interval,
      detour: _enabled ? _detour : saved.detour,
    );
    await _commitInline(
      (api) => api.setNtp(current),
      success: () => strings.ntpSettingsSavedAndUsedNext,
      verified: (value) => value == current,
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    return _SettingsCard(
      key: const ValueKey('settings-ntp-card'),
      child: Form(
        key: _form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 16,
          children: [
            _SettingsHeading(
              title: strings.ntpTimeSync,
              tag: Text(
                'sing-box',
                style: _settingCaption(
                  context,
                  color: t.accent,
                ).copyWith(fontWeight: FontWeight.w600),
              ),
              icon: Icons.schedule_rounded,
              action: AckwrapCheckbox(
                key: const ValueKey('settings-ntp-enabled'),
                label: strings.enable,
                value: _enabled,
                inline: true,
                labelFirst: true,
                onChanged: _canEdit
                    ? (value) => setState(() => _enabled = value)
                    : null,
              ),
            ),
            ?_notice,
            if (_saved != null) ...[
              Text(
                strings.keepsSingBoxInternalTimeAccurate,
                style: _settingCaption(context),
              ),
              if (_enabled) ...[
                AckwrapFormColumns(
                  columns: 2,
                  children: [
                    _SettingsField(
                      key: const ValueKey('settings-ntp-server'),
                      label: strings.ntpServer,
                      controller: _host,
                      enabled: _canEdit,
                      maxLength: 253,
                      validator: (raw) =>
                          DesktopSettingsApi.validNtpHost(raw?.trim() ?? '')
                          ? null
                          : strings.enterHostnameOrIpWithoutPort,
                    ),
                    _SettingsField(
                      label: strings.port,
                      controller: _port,
                      enabled: _canEdit,
                      numeric: true,
                      maxLength: 5,
                      validator: (raw) {
                        final value = int.tryParse(raw ?? '') ?? 0;
                        return value >= 1 && value <= 65535
                            ? null
                            : strings.enterPortBetween165535;
                      },
                    ),
                    _SettingsField(
                      label: strings.synchronizationInterval,
                      controller: _interval,
                      enabled: _canEdit,
                      maxLength: 24,
                      validator: (raw) =>
                          DesktopSettingsApi.validNtpInterval(raw?.trim() ?? '')
                          ? null
                          : strings.enterValidIntervalEG30m,
                    ),
                    AckwrapField(
                      label: strings.outstationPolicy,
                      labelStyle: _settingLabel(context),
                      child: AckwrapSelect<String>(
                        fieldKey: const ValueKey('settings-ntp-detour'),
                        value: _detour,
                        items: [
                          DropdownMenuItem(
                            value: 'direct',
                            child: Text(strings.directDirect),
                          ),
                          DropdownMenuItem(
                            value: 'proxy',
                            child: Text(strings.proxyAgent),
                          ),
                        ],
                        onChanged: !_canEdit
                            ? null
                            : (value) => setState(() => _detour = value!),
                      ),
                    ),
                  ],
                ),
                _SettingsInfo(
                  strings.defaultsToSyncEvery30Minutes,
                  accent: true,
                ),
              ],
              Flexible(
                child: Align(
                  alignment: Alignment.bottomLeft,
                  child: AckwrapActionButton(
                    key: const ValueKey('settings-ntp-save'),
                    label: _saving ? strings.saving : strings.saveNtpSettings,
                    size: AckwrapButtonSize.toolbar,
                    onPressed: _canEdit ? _save : null,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
