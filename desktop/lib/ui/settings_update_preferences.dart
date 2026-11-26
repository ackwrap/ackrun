part of 'settings_page.dart';

class _UpdatePreferences extends _SettingsPane<UpdateDownloadSettings> {
  const _UpdatePreferences({super.key, required super.api})
    : super(revision: 0);

  @override
  State<_UpdatePreferences> createState() => _UpdatePreferencesState();
}

class _UpdatePreferencesState extends State<_UpdatePreferences>
    with _SettingsState<UpdateDownloadSettings, _UpdatePreferences> {
  final _form = GlobalKey<FormState>();
  final _mirror = TextEditingController();
  var _acceleration = UpdateAcceleration.direct;

  @override
  Future<UpdateDownloadSettings> read(DesktopSettingsApi api) =>
      api.getUpdateDownloadSettings();

  @override
  void populate(UpdateDownloadSettings value) {
    _acceleration = value.acceleration;
    _mirror.clear();
  }

  @override
  void dispose() {
    _mirror.dispose();
    super.dispose();
  }

  String? _validateMirror(String? value) {
    final text = value?.trim() ?? '';
    if (text.isEmpty) {
      return _saved?.mirror.trim().isNotEmpty == true ? null : '请输入自定义镜像 URL。';
    }
    return validSettingsUrl(text) ? null : '请输入有效的 HTTP(S) URL，不含账号密码或片段。';
  }

  Future<UpdateDownloadSettings?> _verify(DesktopSettingsApi api) async {
    try {
      return await read(api);
    } catch (_) {
      return null;
    }
  }

  Future<void> _save() async {
    final api = widget.api;
    final baseline = _saved;
    if (api == null || baseline == null || !_canEdit) return;
    if (!_validateSettings(_form)) return;
    final changedMirror = _mirror.text.trim();
    final intended = UpdateDownloadSettings(
      _acceleration,
      _acceleration == UpdateAcceleration.custom && changedMirror.isNotEmpty
          ? changedMirror
          : baseline.mirror.trim(),
    );
    if (intended.matches(baseline)) {
      AckwrapToastHost.show(context, '没有待保存的更新设置。');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final latest = await _verify(api);
      if (!_owns(api)) return;
      if (latest == null || !baseline.matches(latest)) {
        setState(() {
          _saved = null;
          _error = latest == null
              ? '无法核对后端更新设置，未发送保存请求。'
              : '后端更新设置已变化，未保存；请重新读取。';
        });
        return;
      }
      var accepted = false;
      try {
        await api.setUpdateDownloadSettings(intended);
        accepted = true;
      } catch (_) {
        // The settings store can write part of the request before a failure.
      }
      if (!_owns(api)) return;
      final confirmed = await _verify(api);
      if (!mounted || !_owns(api)) return;
      if (accepted && confirmed != null && intended.matches(confirmed)) {
        setState(() {
          _saved = confirmed;
          populate(confirmed);
        });
        AckwrapToastHost.show(
          context,
          '更新代理设置已保存',
          kind: AckwrapToastKind.success,
        );
      } else if (!accepted &&
          confirmed != null &&
          baseline.matches(confirmed)) {
        setState(() => _error = '未能保存更新设置，请检查加速方式和镜像地址后重试。');
      } else {
        setState(() {
          _saved = null;
          _error = '无法核验保存结果，请重新读取更新设置。';
        });
      }
    } finally {
      if (_owns(api)) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final notice = _notice;
    return _SettingsCard(
      key: const ValueKey('update-preferences-card'),
      child: LayoutBuilder(
        builder: (context, constraints) => Form(
          key: _form,
          child: Column(
            mainAxisSize: constraints.hasBoundedHeight
                ? MainAxisSize.max
                : MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const _SettingsHeading(
                title: '更新设置',
                icon: Icons.file_download_outlined,
              ),
              if (notice != null) ...[const SizedBox(height: 12), notice],
              const SizedBox(height: 16),
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 5,
                children: [
                  ExcludeSemantics(
                    child: Text(
                      '下载加速',
                      style: _settingLabel(context, large: true),
                    ),
                  ),
                  AckwrapSelect<UpdateAcceleration>(
                    label: '下载加速',
                    showLabel: false,
                    fieldKey: const ValueKey('update-acceleration'),
                    value: _acceleration,
                    items: [
                      for (final mode in UpdateAcceleration.values)
                        DropdownMenuItem(value: mode, child: Text(mode.label)),
                    ],
                    onChanged: _canEdit
                        ? (mode) {
                            if (mode != null) {
                              setState(() => _acceleration = mode);
                            }
                          }
                        : null,
                  ),
                ],
              ),
              if (_acceleration == UpdateAcceleration.custom) ...[
                const SizedBox(height: 16),
                _SettingsField(
                  key: const ValueKey('update-custom-mirror'),
                  label: '自定义镜像 URL',
                  largeLabel: true,
                  controller: _mirror,
                  enabled: _canEdit,
                  hint: _saved?.mirror.trim().isNotEmpty == true
                      ? '已保存地址，留空保留'
                      : null,
                  maxLength: 2048,
                  validator: _validateMirror,
                ),
              ],
              const SizedBox(height: 16),
              Container(
                key: const ValueKey('update-proxy-note'),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: t.successWash,
                  borderRadius: BorderRadius.circular(t.radiusMedium),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 8,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Icon(
                        Icons.check_circle_outline,
                        color: t.success,
                        size: 15,
                      ),
                    ),
                    Expanded(
                      child: Text(
                        '版本检查直接访问 GitHub API；下载 IPK 使用这里配置的代理。启用代理后不会回退直连。',
                        style: _settingCaption(context, color: t.success),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              if (constraints.hasBoundedHeight) const Spacer(),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minWidth: 104),
                  child: AckwrapActionButton(
                    key: const ValueKey('update-save'),
                    label: _saving ? '正在保存…' : '保存更新设置',
                    size: AckwrapButtonSize.toolbar,
                    onPressed: _canEdit ? _save : null,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
