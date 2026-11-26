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
      success: 'NTP 设置已保存，下次生成配置时使用。',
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
              title: 'NTP 时间同步',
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
                label: '启用',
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
                '保持 sing-box 内部时间准确，Reality、VLESS-XTLS 和 TLS 校验场景建议开启。',
                style: _settingCaption(context),
              ),
              if (_enabled) ...[
                AckwrapFormColumns(
                  columns: 2,
                  children: [
                    _SettingsField(
                      key: const ValueKey('settings-ntp-server'),
                      label: 'NTP 服务器',
                      controller: _host,
                      enabled: _canEdit,
                      maxLength: 253,
                      validator: (raw) =>
                          DesktopSettingsApi.validNtpHost(raw?.trim() ?? '')
                          ? null
                          : '请输入主机名或 IP，不含端口或 URL。',
                    ),
                    _SettingsField(
                      label: '端口',
                      controller: _port,
                      enabled: _canEdit,
                      numeric: true,
                      maxLength: 5,
                      validator: (raw) {
                        final value = int.tryParse(raw ?? '') ?? 0;
                        return value >= 1 && value <= 65535
                            ? null
                            : '请输入 1–65535 之间的端口。';
                      },
                    ),
                    _SettingsField(
                      label: '同步间隔',
                      controller: _interval,
                      enabled: _canEdit,
                      maxLength: 24,
                      validator: (raw) =>
                          DesktopSettingsApi.validNtpInterval(raw?.trim() ?? '')
                          ? null
                          : '请输入有效间隔，如 30m、1h。',
                    ),
                    AckwrapField(
                      label: '出站策略',
                      labelStyle: _settingLabel(context),
                      child: AckwrapSelect<String>(
                        fieldKey: const ValueKey('settings-ntp-detour'),
                        value: _detour,
                        items: const [
                          DropdownMenuItem(
                            value: 'direct',
                            child: Text('direct - 直连'),
                          ),
                          DropdownMenuItem(
                            value: 'proxy',
                            child: Text('proxy - 代理'),
                          ),
                        ],
                        onChanged: !_canEdit
                            ? null
                            : (value) => setState(() => _detour = value!),
                      ),
                    ),
                  ],
                ),
                const _SettingsInfo('默认每 30 分钟同步一次；支持 30m、1h。', accent: true),
              ],
              Flexible(
                child: Align(
                  alignment: Alignment.bottomLeft,
                  child: AckwrapActionButton(
                    key: const ValueKey('settings-ntp-save'),
                    label: _saving ? '正在保存…' : '保存 NTP 设置',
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

class _CoreAndGeoPane extends _SettingsPane<CoreAndGeoSettings> {
  const _CoreAndGeoPane({
    super.key,
    required super.api,
    required super.revision,
  });

  @override
  State<_CoreAndGeoPane> createState() => _CoreAndGeoPaneState();
}

class _CoreAndGeoPaneState extends State<_CoreAndGeoPane>
    with _SettingsState<CoreAndGeoSettings, _CoreAndGeoPane> {
  @override
  Future<CoreAndGeoSettings> read(DesktopSettingsApi api) =>
      api.getCoreAndGeoSettings();

  Future<void> _autoStart(bool enabled) => _commitInline(
    (api) => api.setAutoStartCore(enabled),
    success: enabled ? '已开启核心自动启动。' : '已关闭核心自动启动。',
    verified: (value) => value.autoStart == enabled,
  );

  @override
  Widget build(BuildContext context) {
    final value = _saved;
    final t = AckwrapTokens.of(context);
    final caption = _settingCaption(context).copyWith(height: 20 / 12);
    final label = _settingLabel(
      context,
      large: true,
    ).copyWith(fontWeight: FontWeight.w500);
    final checkbox = Checkbox(
      key: const ValueKey('settings-auto-start'),
      value: value?.autoStart == true,
      onChanged: _canEdit ? (value) => _autoStart(value!) : null,
      semanticLabel: '启动时运行内嵌核心',
      visualDensity: t.compact ? VisualDensity.compact : VisualDensity.standard,
      materialTapTargetSize: t.tapTargets,
    );
    final autoStart = _SettingsBox(
      child: Row(
        spacing: 16,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 4,
              children: [
                Text('启动时运行内嵌核心', style: label),
                Text(
                  '设备开机或无恢复记录时生效，需要有效配置。同一次开机内，Ackwrap 重启会恢复之前的核心启停状态。',
                  style: caption,
                ),
              ],
            ),
          ),
          SizedBox.square(
            dimension: t.controlHeight(18),
            child: t.compact
                ? Transform.scale(
                    scale: 16 / 18,
                    transformHitTests: false,
                    child: checkbox,
                  )
                : checkbox,
          ),
        ],
      ),
    );
    return _SettingsCard(
      key: const ValueKey('settings-core-geo-card'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          const _SettingsHeading(title: '核心与 Geo 设置', icon: Icons.tune_rounded),
          const SizedBox(height: 16),
          if (_notice case final notice?) ...[
            notice,
            const SizedBox(height: 12),
          ],
          autoStart,
          const SizedBox(height: 12),
          _SettingsBox(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 8,
              children: [
                LayoutBuilder(
                  builder: (context, constraints) {
                    final title = Text('Geo 数据来源', style: label);
                    final select = AckwrapSelect<GeoDataSource>(
                      label: 'Geo 数据来源（只读）',
                      showLabel: false,
                      value: value?.source,
                      disabledForeground: t.secondary,
                      items: [
                        for (final source in GeoDataSource.values)
                          DropdownMenuItem(
                            value: source,
                            child: Text(source.label),
                          ),
                      ],
                      onChanged: null,
                    );
                    final inline =
                        MediaQuery.sizeOf(context).width >= 640 &&
                        constraints.maxWidth >=
                            MediaQuery.textScalerOf(context).scale(252);
                    return inline
                        ? Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            spacing: 16,
                            children: [
                              Flexible(child: title),
                              SizedBox(
                                width: math.min(
                                  208,
                                  constraints.maxWidth -
                                      16 -
                                      MediaQuery.textScalerOf(
                                        context,
                                      ).scale(92),
                                ),
                                child: select,
                              ),
                            ],
                          )
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            spacing: 12,
                            children: [title, select],
                          );
                  },
                ),
                Text(
                  '缺失分类自动回退 SagerNet；切换会下载 Geo 数据，请在 WebUI 操作。',
                  style: caption,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SettingsBox extends StatelessWidget {
  const _SettingsBox({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    return Container(
      decoration: BoxDecoration(
        color: t.base,
        border: Border.all(color: t.border),
        borderRadius: BorderRadius.circular(t.radiusLarge),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 12),
      child: child,
    );
  }
}
