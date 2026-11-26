part of 'settings_page.dart';

class _ConnectivityPane extends _SettingsPane<ConnectivitySettings> {
  const _ConnectivityPane({
    super.key,
    required super.api,
    required super.revision,
  });

  @override
  State<_ConnectivityPane> createState() => _ConnectivityPaneState();
}

class _ConnectivityPaneState extends State<_ConnectivityPane>
    with _SettingsState<ConnectivitySettings, _ConnectivityPane> {
  final _form = GlobalKey<FormState>();
  final _interval = TextEditingController();
  int? _selected;

  @override
  Future<ConnectivitySettings> read(DesktopSettingsApi api) =>
      api.getConnectivitySettings();

  @override
  void populate(ConnectivitySettings value) {
    _interval.text = '${value.interval}';
    _selected = value.targets
        .where((item) => item.enabled && item.url == value.url)
        .firstOrNull
        ?.id;
  }

  @override
  void dispose() {
    _interval.dispose();
    super.dispose();
  }

  bool _active(ConnectivityTarget target) => _saved?.url == target.url;

  Future<void> _edit([ConnectivityTarget? target]) {
    final api = widget.api;
    return _dialogs.show<void>(
      context,
      (_) => _ConnectivityDialog(
        target: target,
        lockUrl: target != null && (target.builtin || _active(target)),
        active: target != null && _active(target),
        onSave: (name, url, enabled) async {
          if (api == null || !_owns(api)) {
            throw const _SettingsProblem('连接已变化，请关闭窗口后重试。');
          }
          await _commit(
            (api) => api.putConnectivityTarget(
              id: target?.id,
              name: name,
              url: url,
              enabled: enabled,
            ),
            success: '连通性地址已保存。',
            verified: (value) => value.targets.any(
              (row) =>
                  (target == null || row.id == target.id) &&
                  row.name == name &&
                  row.url == url &&
                  row.enabled == enabled,
            ),
          );
        },
      ),
      dismissible: true,
    );
  }

  Future<void> _delete(ConnectivityTarget target) async {
    if (target.builtin || _active(target)) return;
    if (!await _confirm(
      '删除连通性地址',
      '确定删除“${_targetName(target)}”吗？',
      '确认删除',
      danger: true,
    )) {
      return;
    }
    await _commitInline(
      (api) => api.deleteConnectivityTarget(target.id),
      success: '连通性地址已删除。',
      verified: (value) => value.targets.every((item) => item.id != target.id),
    );
  }

  Future<void> _save() async {
    final target = _saved?.targets
        .where((item) => item.enabled && item.id == _selected)
        .firstOrNull;
    if (target == null || !_validateSettings(_form)) return;
    final interval = int.parse(_interval.text);
    if (!await _confirm(
      '保存测速设置',
      '此设置用于节点组、策略组自动 URLTest 与后台健康检查。本机服务保存后会自动生成并应用配置。',
      '保存测速设置',
    )) {
      return;
    }
    await _commitInline(
      (api) => api.setConnectivitySettings(target.url, interval),
      success: '测速设置已保存，配置由本机服务应用。',
      verified: (value) =>
          value.url == target.url && value.interval == interval,
    );
  }

  Widget _toggle(ConnectivityTarget item, bool narrow) {
    final blocked = item.enabled && _active(item);
    final button = AckwrapActionButton(
      label: item.enabled ? '停用' : '启用',
      size: narrow ? AckwrapButtonSize.table : AckwrapButtonSize.row,
      onPressed: !_canEdit || blocked
          ? null
          : () => _commitInline(
              (api) => api.putConnectivityTarget(
                id: item.id,
                name: item.name,
                url: item.url,
                enabled: !item.enabled,
              ),
              success: item.enabled ? '连通性地址已停用。' : '连通性地址已启用。',
              verified: (value) => value.targets.any(
                (row) => row.id == item.id && row.enabled != item.enabled,
              ),
            ),
    );
    return Align(
      alignment: Alignment.centerLeft,
      widthFactor: 1,
      child: blocked ? Tooltip(message: '当前使用的地址不能停用', child: button) : button,
    );
  }

  List<Widget> _rowActions(ConnectivityTarget item, bool narrow) => [
    AckwrapIconAction(
      key: ValueKey('settings-target-edit-${item.id}'),
      label: '编辑 ${_targetName(item)}',
      icon: Icons.edit_outlined,
      size: narrow ? AckwrapButtonSize.table : AckwrapButtonSize.row,
      onPressed: _canEdit ? () => _edit(item) : null,
    ),
    AckwrapIconAction(
      label: '删除 ${_targetName(item)}',
      icon: Icons.delete_outline_rounded,
      variant: AckwrapButtonVariant.dangerAction,
      size: narrow ? AckwrapButtonSize.table : AckwrapButtonSize.row,
      onPressed: _canEdit && !item.builtin && !_active(item)
          ? () => _delete(item)
          : null,
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final value = _saved;
    final narrow = MediaQuery.sizeOf(context).width < 640;
    final t = AckwrapTokens.of(context);
    final targets = value?.targets ?? const [];
    return _SettingsCard(
      key: const ValueKey('settings-connectivity-card'),
      child: Form(
        key: _form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 16,
          children: [
            _SettingsHeading(
              title: '连通性测速',
              icon: Icons.speed_rounded,
              action: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 98),
                child: AckwrapActionButton(
                  key: const ValueKey('settings-add-target'),
                  label: '添加地址',
                  icon: Icons.add_rounded,
                  size: AckwrapButtonSize.toolbar,
                  onPressed: _canEdit ? _edit : null,
                ),
              ),
            ),
            ?_notice,
            if (value != null) ...[
              AckwrapField(
                label: '当前地址',
                labelStyle: _settingLabel(context, large: true),
                child: AckwrapSelect<int>(
                  fieldKey: const ValueKey('settings-test-url'),
                  value: _selected,
                  items: [
                    for (final item in targets)
                      if (item.enabled)
                        DropdownMenuItem(
                          value: item.id,
                          child: Text(
                            '${_targetName(item)} · ${settingsUrlLabel(item.url)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                  ],
                  onChanged: _canEdit
                      ? (id) => setState(() => _selected = id)
                      : null,
                ),
              ),
              _SettingsField(
                key: const ValueKey('settings-test-interval'),
                label: '连通间隔（秒）',
                largeLabel: true,
                controller: _interval,
                numeric: true,
                maxLength: 4,
                enabled: _canEdit,
                validator: (raw) {
                  final value = int.tryParse(raw ?? '') ?? 0;
                  return value >= 60 && value <= 3600
                      ? null
                      : '请输入 60–3600 之间的秒数。';
                },
              ),
              const _SettingsInfo(
                '统一用于节点组、策略组自动 URLTest 与后台健康检查；测速页面只使用此处已启用的地址。',
              ),
              SizedBox(
                height: narrow ? null : 170,
                child: AckwrapTable(
                  key: const ValueKey('settings-targets-table'),
                  columns: const [
                    ('名称', 159),
                    ('URL', 260),
                    ('状态', 85),
                    ('操作', 116),
                  ],
                  cardViewportWidth: 640,
                  minimumWidth: 620,
                  shrinkWrap: narrow,
                  cellInset: 12,
                  rowCount: targets.length,
                  empty: const Center(child: Text('暂无连通性地址')),
                  cells: (context, i) {
                    final item = targets[i];
                    return [
                      Text.rich(
                        TextSpan(
                          text: _targetName(item),
                          children: [
                            if (item.builtin)
                              TextSpan(
                                text: ' 内置',
                                style: TextStyle(color: t.tertiary),
                              ),
                          ],
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        settingsUrlLabel(item.url),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontFamily: 'Consolas'),
                      ),
                      _toggle(item, false),
                      Wrap(spacing: 4, children: _rowActions(item, false)),
                    ];
                  },
                  compactRow: (context, i) {
                    final item = targets[i];
                    return AckwrapTableCard(
                      title: '${_targetName(item)}${item.builtin ? ' 内置' : ''}',
                      fields: [
                        AckwrapTableField(
                          'URL',
                          Text(
                            settingsUrlLabel(item.url),
                            style: const TextStyle(fontFamily: 'Consolas'),
                          ),
                        ),
                        AckwrapTableField('状态', _toggle(item, true)),
                      ],
                      actions: _rowActions(item, true),
                    );
                  },
                ),
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: AckwrapActionButton(
                  label: '保存测速设置',
                  size: AckwrapButtonSize.toolbar,
                  onPressed: _canEdit && _selected != null ? _save : null,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

String _targetName(ConnectivityTarget item) =>
    libraryDisplayLabel(item.name, '连通性地址 ${item.id}');

class _ConnectivityDialog extends StatefulWidget {
  const _ConnectivityDialog({
    required this.target,
    required this.lockUrl,
    required this.active,
    required this.onSave,
  });

  final ConnectivityTarget? target;
  final bool lockUrl, active;
  final Future<void> Function(String name, String url, bool enabled) onSave;

  @override
  State<_ConnectivityDialog> createState() => _ConnectivityDialogState();
}

class _ConnectivityDialogState extends State<_ConnectivityDialog> {
  late final _name = TextEditingController(
    text: libraryDisplayLabel(widget.target?.name ?? '', ''),
  );
  final _url = TextEditingController();
  late var _enabled = widget.target?.enabled ?? true;

  String get _value =>
      _url.text.trim().isEmpty ? widget.target?.url ?? '' : _url.text.trim();

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _SettingsEditorDialog(
    title: widget.target == null ? '添加连通性地址' : '编辑连通性地址',
    body: (context, enabled) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: [
        _SettingsField(
          label: '名称',
          largeLabel: true,
          controller: _name,
          maxLength: 128,
          enabled: enabled,
          validator: (name) =>
              name?.trim().isNotEmpty == true ? null : '请输入名称。',
        ),
        _SettingsField(
          label: 'HTTP/HTTPS URL',
          largeLabel: true,
          controller: _url,
          maxLength: 2048,
          enabled: enabled && !widget.lockUrl,
          hint: widget.target == null
              ? 'https://example.com/generate_204'
              : (widget.lockUrl ? '当前地址不可修改' : '留空保留原地址'),
          validator: (_) =>
              (widget.target != null && _url.text.trim().isEmpty) ||
                  validSettingsUrl(_value)
              ? null
              : '请输入不含凭据或片段的 HTTP/HTTPS URL。',
        ),
        AckwrapCheckbox(
          label: '启用',
          value: _enabled,
          inline: true,
          onChanged: enabled && !widget.active
              ? (value) => setState(() => _enabled = value)
              : null,
        ),
      ],
    ),
    onSave: () => widget.onSave(_name.text.trim(), _value, _enabled),
  );
}
