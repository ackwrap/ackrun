part of 'settings_page.dart';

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
  GeoDataSource? _pendingSource;
  var _preparingGeo = false;
  var _sourceControlRevision = 0;

  @override
  void didUpdateWidget(_CoreAndGeoPane oldWidget) {
    if (!identical(oldWidget.api, widget.api)) {
      _pendingSource = null;
      _preparingGeo = false;
      _sourceControlRevision++;
    }
    super.didUpdateWidget(oldWidget);
  }

  @override
  Future<CoreAndGeoSettings> read(DesktopSettingsApi api) =>
      api.getCoreAndGeoSettings();

  Future<void> _autoStart(bool enabled) => _commitInline(
    (api) => api.setAutoStartCore(enabled),
    success: enabled ? '已开启核心自动启动。' : '已关闭核心自动启动。',
    verified: (value) => value.autoStart == enabled,
  );

  Future<CoreAndGeoSettings?> _readForSwitch(DesktopSettingsApi api) async {
    try {
      return await read(api);
    } catch (_) {
      // The transport may include deployment details. Keep messages local.
      return null;
    }
  }

  Future<void> _switchSource(GeoDataSource? next) async {
    final api = widget.api;
    final previous = _saved?.source;
    if (!_canEdit || api == null || next == null || next == previous) return;
    final revision = _readRevision;
    bool owns() => _owns(api) && _readRevision == revision;
    setState(() {
      _saving = true;
      _pendingSource = next;
      _error = null;
    });
    void showReadback(CoreAndGeoSettings? value, [String? error]) =>
        setState(() {
          _saved = value;
          _error = error;
          // A fast rejection can leave the FormField's local selection changed
          // without ever rendering a different initialValue during the write.
          if (value?.source != next) _sourceControlRevision++;
        });

    try {
      final latest = await _readForSwitch(api);
      if (!owns()) return;
      if (latest == null || latest.source != previous) {
        showReadback(
          latest,
          latest == null ? '无法核对 Geo 数据来源，未发送切换请求。' : '后端 Geo 数据来源已变化，未发送切换请求。',
        );
        return;
      }

      setState(() => _preparingGeo = true);
      var accepted = false;
      var rejected = false;
      try {
        await api.setGeoDataSource(next);
        accepted = true;
      } on ApiException catch (error) {
        rejected = error.statusCode == 400 || error.statusCode == 500;
      } catch (_) {
        // Without a definitive response the server may still be preparing.
      }
      if (!owns()) return;
      setState(() => _preparingGeo = false);
      final confirmed = await _readForSwitch(api);
      if (!mounted || !owns()) return;
      if (confirmed == null || (!accepted && !rejected)) {
        showReadback(null, '无法确认 Geo 数据来源切换结果，请稍后重新读取。');
      } else if (accepted && confirmed.source == next) {
        showReadback(confirmed);
        AckwrapToastHost.show(
          context,
          'Geo 数据来源已切换；请按原流程生成并应用配置。',
          kind: AckwrapToastKind.success,
        );
      } else if (rejected && confirmed.source == previous) {
        showReadback(confirmed);
        AckwrapToastHost.show(
          context,
          'Geo 数据来源切换失败，已保留原来源。',
          kind: AckwrapToastKind.error,
        );
      } else {
        showReadback(confirmed, '未能确认本次切换，已显示后端当前来源。');
      }
    } finally {
      if (owns()) {
        setState(() {
          _saving = false;
          _pendingSource = null;
          _preparingGeo = false;
        });
      }
    }
  }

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
    final autoStart = _CoreGeoBox(
      key: const ValueKey('settings-auto-start-box'),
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
    final busy = _loading || _saving;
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
          Opacity(opacity: busy ? .7 : 1, child: autoStart),
          const SizedBox(height: 12),
          Opacity(
            opacity: busy ? .7 : 1,
            child: _CoreGeoBox(
              key: const ValueKey('settings-geo-source-box'),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 8,
                children: [
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final title = Text(
                        'Geo 数据来源',
                        key: const ValueKey('settings-geo-source-label'),
                        style: label,
                      );
                      final select = Padding(
                        // The WebUI's label gives the select a 6 px top inset.
                        padding: const EdgeInsets.only(top: 6),
                        child: AckwrapSelect<GeoDataSource>(
                          key: ValueKey(_sourceControlRevision),
                          fieldKey: const ValueKey('settings-geo-source'),
                          label: 'Geo 数据来源',
                          showLabel: false,
                          value: _pendingSource ?? value?.source,
                          items: [
                            for (final source in GeoDataSource.values)
                              DropdownMenuItem(
                                value: source,
                                child: Text(source.label),
                              ),
                          ],
                          onChanged: _canEdit ? _switchSource : null,
                        ),
                      );
                      final scale = MediaQuery.textScalerOf(context);
                      final inline =
                          MediaQuery.sizeOf(context).width >= 640 &&
                          constraints.maxWidth >= scale.scale(252);
                      return Flex(
                        direction: inline ? Axis.horizontal : Axis.vertical,
                        mainAxisAlignment: inline
                            ? MainAxisAlignment.spaceBetween
                            : MainAxisAlignment.start,
                        crossAxisAlignment: inline
                            ? CrossAxisAlignment.center
                            : CrossAxisAlignment.stretch,
                        spacing: inline ? 16 : 12,
                        children: [
                          Flexible(flex: inline ? 1 : 0, child: title),
                          SizedBox(
                            width: inline
                                ? math.min(
                                    208,
                                    constraints.maxWidth - 16 - scale.scale(86),
                                  )
                                : null,
                            child: select,
                          ),
                        ],
                      );
                    },
                  ),
                  Text(
                    '缺失分类自动回退 SagerNet，切换失败保留原来源。',
                    key: const ValueKey('settings-geo-source-help'),
                    style: caption,
                  ),
                  if (_pendingSource != null)
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        _preparingGeo
                            ? '正在下载并校验 Geo 数据，请稍候…'
                            : '正在核对 Geo 数据来源…',
                        key: const ValueKey('settings-geo-source-progress'),
                        style: caption.copyWith(color: t.accent),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CoreGeoBox extends StatelessWidget {
  const _CoreGeoBox({super.key, required this.child});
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
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: child,
    );
  }
}
