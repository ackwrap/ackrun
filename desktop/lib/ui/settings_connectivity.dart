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
            throw _SettingsProblem(
              () => strings.connectionChangedTryAgainAfterClosing,
            );
          }
          await _commit(
            (api) => api.putConnectivityTarget(
              id: target?.id,
              name: name,
              url: url,
              enabled: enabled,
            ),
            success: () => strings.connectivityAddressSaved,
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
      strings.removeConnectivityAddress,
      strings.youSureYouWantToDelete((_targetName(target)).toString()),
      strings.confirmDelete,
      danger: true,
    )) {
      return;
    }
    await _commitInline(
      (api) => api.deleteConnectivityTarget(target.id),
      success: () => strings.connectivityAddressDeleted,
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
      strings.saveSpeedSetup,
      strings.thisSettingUsedForNodeGroups,
      strings.saveSpeedSetup,
    )) {
      return;
    }
    await _commitInline(
      (api) => api.setConnectivitySettings(target.url, interval),
      success: () => strings.speedSetSavedAndConfiguredFor,
      verified: (value) =>
          value.url == target.url && value.interval == interval,
    );
  }

  VoidCallback? _toggleAction(ConnectivityTarget item) {
    final blocked = item.enabled && _active(item);
    if (!_canEdit || blocked) return null;
    return () => _commitInline(
      (api) => api.putConnectivityTarget(
        id: item.id,
        name: item.name,
        url: item.url,
        enabled: !item.enabled,
      ),
      success: () => item.enabled
          ? strings.connectivityAddressDisabled
          : strings.connectivityAddressEnabled,
      verified: (value) => value.targets.any(
        (row) => row.id == item.id && row.enabled != item.enabled,
      ),
    );
  }

  Widget _statusButton(
    ConnectivityTarget item, {
    AckwrapButtonSize size = AckwrapButtonSize.row,
  }) {
    final blocked = item.enabled && _active(item);
    final button = AckwrapActionButton(
      label: item.enabled ? strings.disable : strings.enable,
      size: size,
      onPressed: _toggleAction(item),
    );
    return blocked
        ? Tooltip(
            message: strings.addressCurrentlyUsedCannotBeDisabled,
            child: button,
          )
        : button;
  }

  Widget _toggle(ConnectivityTarget item, bool narrow) => Align(
    alignment: Alignment.centerLeft,
    widthFactor: 1,
    child: _statusButton(
      item,
      size: narrow ? AckwrapButtonSize.table : AckwrapButtonSize.row,
    ),
  );

  List<Widget> _rowActions(ConnectivityTarget item, bool narrow) => [
    AckwrapIconAction(
      key: ValueKey('settings-target-edit-${item.id}'),
      label: strings.edit2((_targetName(item)).toString()),
      icon: Icons.edit_outlined,
      size: narrow ? AckwrapButtonSize.table : AckwrapButtonSize.row,
      onPressed: _canEdit ? () => _edit(item) : null,
    ),
    AckwrapIconAction(
      label: strings.delete2((_targetName(item)).toString()),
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
    final mobile =
        AckwrapTokens.of(context).mobile ||
        SystemVpnScope.maybeOf(context) != null;
    final narrow = MediaQuery.sizeOf(context).width < 640;
    final t = AckwrapTokens.of(context);
    final targets = value?.targets ?? const [];
    final currentAddressField = AckwrapField(
      label: strings.currentAddress,
      labelStyle: _settingLabel(context, large: !mobile),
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
        onChanged: _canEdit ? (id) => setState(() => _selected = id) : null,
      ),
    );
    final intervalField = _SettingsField(
      key: const ValueKey('settings-test-interval'),
      label: strings.connectionIntervalSeconds,
      largeLabel: !mobile,
      controller: _interval,
      numeric: true,
      maxLength: 4,
      enabled: _canEdit,
      validator: (raw) {
        final value = int.tryParse(raw ?? '') ?? 0;
        return value >= 60 && value <= 3600
            ? null
            : strings.enterNumberOfSecondsBetween60;
      },
    );
    return _SettingsCard(
      key: const ValueKey('settings-connectivity-card'),
      child: Form(
        key: _form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: mobile ? 10 : 16,
          children: [
            _SettingsHeading(
              title: strings.connectivitySpeed,
              icon: Icons.speed_rounded,
              action: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 98),
                child: AckwrapActionButton(
                  key: const ValueKey('settings-add-target'),
                  label: strings.addAddress,
                  icon: Icons.add_rounded,
                  size: AckwrapButtonSize.toolbar,
                  onPressed: _canEdit ? _edit : null,
                ),
              ),
            ),
            ?_notice,
            if (value != null) ...[
              if (mobile)
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 8,
                  children: [
                    Expanded(flex: 3, child: currentAddressField),
                    Expanded(flex: 2, child: intervalField),
                  ],
                )
              else ...[
                currentAddressField,
                intervalField,
              ],
              _SettingsInfo(strings.harmonizesUseOfNodeGroupsProxy),
              if (mobile || narrow)
                AckwrapMobileTable(
                  key: const ValueKey('settings-targets-table'),
                  rowCount: targets.length,
                  empty: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 20),
                    child: Center(
                      child: Text(strings.noConnectivityAddressAvailable),
                    ),
                  ),
                  columns: [
                    AckwrapMobileColumn(strings.name, horizontalPadding: 8),
                    AckwrapMobileColumn(
                      strings.status,
                      width: 58,
                      align: TextAlign.center,
                      cellAlignment: Alignment.center,
                    ),
                    AckwrapMobileColumn(
                      strings.operation,
                      width: 56,
                      horizontalPadding: 2,
                      align: TextAlign.center,
                      cellAlignment: Alignment.center,
                    ),
                  ],
                  cells: (context, i, _) {
                    final item = targets[i];
                    final name = _targetName(item);
                    final blocked = item.enabled && _active(item);
                    return [
                      AckwrapMobileTitleCell(
                        title: name,
                        dimmed: !item.enabled,
                        badge: item.builtin
                            ? AckwrapMobilePill(strings.internal.trim())
                            : null,
                        subtitle: settingsUrlLabel(item.url),
                        monospaceSubtitle: true,
                      ),
                      AckwrapMobileStatusChip(
                        label: item.enabled ? strings.enable : strings.disable,
                        active: item.enabled,
                        tooltip: blocked
                            ? strings.addressCurrentlyUsedCannotBeDisabled
                            : (item.enabled ? strings.disable : strings.enable),
                        onPressed: _toggleAction(item),
                      ),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            AckwrapMobileIconBtn(
                              key: ValueKey('settings-target-edit-${item.id}'),
                              icon: Icons.edit_outlined,
                              width: 26,
                              label: strings.edit2(name.toString()),
                              onPressed: _canEdit ? () => _edit(item) : null,
                            ),
                            AckwrapMobileIconBtn(
                              icon: Icons.delete_outline_rounded,
                              width: 26,
                              destructive: true,
                              label: strings.delete2(name.toString()),
                              onPressed:
                                  _canEdit && !item.builtin && !_active(item)
                                  ? () => _delete(item)
                                  : null,
                            ),
                          ],
                        ),
                      ),
                    ];
                  },
                )
              else
                SizedBox(
                  height: narrow ? null : 170,
                  child: AckwrapTable(
                    key: const ValueKey('settings-targets-table'),
                    columns: [
                      (strings.name, 159),
                      ('URL', 260),
                      (strings.status, 85),
                      (strings.operation, 116),
                    ],
                    cardViewportWidth: 640,
                    minimumWidth: 620,
                    shrinkWrap: narrow,
                    cellInset: 12,
                    rowCount: targets.length,
                    empty: Center(
                      child: Text(strings.noConnectivityAddressAvailable),
                    ),
                    cells: (context, i) {
                      final item = targets[i];
                      return [
                        Text.rich(
                          TextSpan(
                            text: _targetName(item),
                            children: [
                              if (item.builtin)
                                TextSpan(
                                  text: strings.internal,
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
                      final title =
                          '${_targetName(item)}${item.builtin ? strings.internal : ''}';
                      return AckwrapTableCard(
                        title: title,
                        fields: [
                          AckwrapTableField(
                            'URL',
                            Text(
                              settingsUrlLabel(item.url),
                              style: const TextStyle(fontFamily: 'Consolas'),
                            ),
                          ),
                          AckwrapTableField(
                            strings.status,
                            _toggle(item, true),
                          ),
                        ],
                        actions: _rowActions(item, true),
                      );
                    },
                  ),
                ),
              Align(
                alignment: Alignment.centerLeft,
                child: AckwrapActionButton(
                  label: strings.saveSpeedSetup,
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

String _targetName(ConnectivityTarget item) => libraryDisplayLabel(
  item.name,
  strings.connectivityAddress(item.id.toString()),
);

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
    title: widget.target == null
        ? strings.addConnectivityAddress
        : strings.editConnectivityAddress,
    body: (context, enabled) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: [
        _SettingsField(
          label: strings.name,
          largeLabel: true,
          controller: _name,
          maxLength: 128,
          enabled: enabled,
          validator: (name) =>
              name?.trim().isNotEmpty == true ? null : strings.enterName,
        ),
        _SettingsField(
          label: strings.httpHttpsUrl,
          largeLabel: true,
          controller: _url,
          maxLength: 2048,
          enabled: enabled && !widget.lockUrl,
          hint: widget.target == null
              ? 'https://example.com/generate_204'
              : (widget.lockUrl
                    ? strings.currentAddressCannotBeModified
                    : strings.keepEmptyOriginalAddress),
          validator: (_) =>
              (widget.target != null && _url.text.trim().isEmpty) ||
                  validSettingsUrl(_value)
              ? null
              : strings.enterHttpHttpsUrlThatDoes,
        ),
        AckwrapCheckbox(
          label: strings.enable,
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
