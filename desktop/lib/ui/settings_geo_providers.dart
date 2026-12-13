part of 'settings_page.dart';

class _GeoProvidersPane extends _SettingsPane<GeoProviderCatalog> {
  const _GeoProvidersPane({
    super.key,
    required super.api,
    required super.revision,
  });

  @override
  State<_GeoProvidersPane> createState() => _GeoProvidersPaneState();
}

class _GeoProvidersPaneState extends State<_GeoProvidersPane>
    with _SettingsState<GeoProviderCatalog, _GeoProvidersPane> {
  @override
  Future<GeoProviderCatalog> read(DesktopSettingsApi api) =>
      api.getGeoProviders();

  Future<void> _open([GeoProvider? row]) {
    final catalog = _saved;
    final api = widget.api;
    if (catalog == null || api == null || !_canEdit) return Future.value();
    return _dialogs.show<void>(
      context,
      (_) => _GeoProviderDialog(
        row: row,
        templates: catalog.templates,
        onSave: (draft) async {
          if (!_owns(api)) {
            throw _SettingsProblem(
              () => strings.connectionChangedTryAgainAfterClosing,
            );
          }
          await _commit(
            (api) => api.putGeoProvider(draft, id: row?.id),
            success: () => strings.geoipProcesserSaved,
            verified: (catalog) => catalog.providers.any((item) {
              final value = item.settings;
              return (row == null || row.id == item.id) &&
                  value.name == draft.name &&
                  value.template == draft.template &&
                  value.enabled == draft.enabled &&
                  value.isDefault == draft.isDefault;
            }),
          );
        },
      ),
      dismissible: true,
    );
  }

  Future<void> _delete(GeoProvider row) async {
    if (row.builtin || row.settings.isDefault) return;
    if (!await _confirm(
      strings.removeGeoipprovider,
      strings.youSureYouWantToDelete((_providerName(row)).toString()),
      strings.confirmDelete,
      danger: true,
    )) {
      return;
    }
    await _commitInline(
      (api) => api.deleteGeoProvider(row.id),
      success: () => strings.geoipProcesserDeleted,
      verified: (catalog) =>
          catalog.providers.every((item) => item.id != row.id),
    );
  }

  Future<void> _setFlags(
    GeoProvider item, {
    required bool enabled,
    required bool isDefault,
  }) {
    final current = item.settings;
    final changed = (
      name: current.name,
      template: current.template,
      url: current.url,
      ipParameter: current.ipParameter,
      mapping: current.mapping,
      enabled: enabled,
      isDefault: isDefault,
    );
    return _commitInline(
      (api) => api.putGeoProvider(changed, id: item.id),
      success: () => isDefault
          ? strings.defaultGeoipVideoderHasBeenChanged
          : (enabled
                ? strings.geoipProcesserEnabled
                : strings.geoipProcesserDisabled),
      verified: (catalog) => catalog.providers.any(
        (row) =>
            row.id == item.id &&
            row.settings.enabled == enabled &&
            row.settings.isDefault == isDefault,
      ),
    );
  }

  Widget _status(GeoProvider row, bool narrow) {
    final value = row.settings;
    return AckwrapActionButton(
      label: value.enabled ? strings.disable : strings.enable,
      size: narrow ? AckwrapButtonSize.table : AckwrapButtonSize.row,
      onPressed: !_canEdit || value.isDefault
          ? null
          : () => _setFlags(row, enabled: !value.enabled, isDefault: false),
    );
  }

  Widget _default(GeoProvider row, bool narrow) => AckwrapActionButton(
    label: row.settings.isDefault
        ? strings.currentDefault
        : strings.setAsDefault,
    size: narrow ? AckwrapButtonSize.table : AckwrapButtonSize.row,
    onPressed: !_canEdit || row.settings.isDefault
        ? null
        : () => _setFlags(row, enabled: true, isDefault: true),
  );

  List<Widget> _actions(GeoProvider row, bool narrow) => [
    AckwrapIconAction(
      label: strings.edit2((_providerName(row)).toString()),
      icon: Icons.edit_outlined,
      size: narrow ? AckwrapButtonSize.table : AckwrapButtonSize.row,
      onPressed: _canEdit && !row.builtin ? () => _open(row) : null,
    ),
    AckwrapIconAction(
      label: strings.delete2((_providerName(row)).toString()),
      icon: Icons.delete_outline_rounded,
      variant: AckwrapButtonVariant.dangerAction,
      size: narrow ? AckwrapButtonSize.table : AckwrapButtonSize.row,
      onPressed: _canEdit && !row.builtin && !row.settings.isDefault
          ? () => _delete(row)
          : null,
    ),
  ];

  Widget _table(
    BuildContext context,
    List<GeoProvider> rows,
    bool narrow, {
    double rowHeight = 44,
  }) {
    final t = AckwrapTokens.of(context);
    final mobile = t.mobile || SystemVpnScope.maybeOf(context) != null;
    if (mobile || narrow) {
      return AckwrapMobileTable(
        key: const ValueKey('settings-providers-table'),
        rowCount: rows.length,
        empty: Padding(
          padding: const EdgeInsets.symmetric(vertical: 20),
          child: Center(child: Text(strings.geoipProvider)),
        ),
        columns: [
          AckwrapMobileColumn(strings.name, horizontalPadding: 8),
          AckwrapMobileColumn(
            strings.status,
            width: 56,
            align: TextAlign.center,
            cellAlignment: Alignment.center,
          ),
          AckwrapMobileColumn(
            strings.defaultLabel,
            width: 66,
            align: TextAlign.center,
            cellAlignment: Alignment.center,
          ),
          AckwrapMobileColumn(
            strings.operation,
            width: 54,
            horizontalPadding: 2,
            align: TextAlign.center,
            cellAlignment: Alignment.center,
          ),
        ],
        cells: (context, i, _) {
          final row = rows[i];
          final name = _providerName(row);
          return [
            AckwrapMobileTitleCell(
              title: name,
              dimmed: !row.settings.enabled,
              badge: row.settings.isDefault
                  ? AckwrapMobilePill(strings.defaultLabel, highlight: true)
                  : null,
              subtitle: _providerType(row),
            ),
            AckwrapMobileStatusChip(
              label: row.settings.enabled ? strings.enable : strings.disable,
              active: row.settings.enabled,
              tooltip: row.settings.enabled ? strings.disable : strings.enable,
              onPressed: !_canEdit || row.settings.isDefault
                  ? null
                  : () => _setFlags(
                      row,
                      enabled: !row.settings.enabled,
                      isDefault: false,
                    ),
            ),
            row.settings.isDefault
                ? AckwrapMobilePill(strings.currentDefault, color: t.accent)
                : AckwrapMobileStatusChip(
                    label: strings.setAsDefault,
                    active: false,
                    onPressed: !_canEdit
                        ? null
                        : () => _setFlags(row, enabled: true, isDefault: true),
                  ),
            row.builtin
                ? Text('—', style: TextStyle(color: t.tertiary))
                : FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        AckwrapMobileIconBtn(
                          icon: Icons.edit_outlined,
                          width: 25,
                          label: strings.edit2(name.toString()),
                          onPressed: _canEdit ? () => _open(row) : null,
                        ),
                        AckwrapMobileIconBtn(
                          icon: Icons.delete_outline_rounded,
                          width: 25,
                          destructive: true,
                          label: strings.delete2(name.toString()),
                          onPressed: _canEdit && !row.settings.isDefault
                              ? () => _delete(row)
                              : null,
                        ),
                      ],
                    ),
                  ),
          ];
        },
      );
    }
    return AckwrapTable(
      key: const ValueKey('settings-providers-table'),
      columns: [
        (strings.name, 150),
        (strings.typeLabel, 112),
        (strings.status, 118),
        (strings.defaultLabel, 160),
        (strings.operation, 160),
      ],
      minimumWidth: 700,
      minimumRowHeight: rowHeight,
      cardViewportWidth: 640,
      cellInset: 12,
      shrinkWrap: narrow,
      rowCount: rows.length,
      empty: Center(child: Text(strings.geoipProvider)),
      cells: (context, i) {
        final row = rows[i];
        return [
          AckwrapTableText(_providerName(row)),
          AckwrapTableText(_providerType(row)),
          Align(alignment: Alignment.centerLeft, child: _status(row, false)),
          Align(alignment: Alignment.centerLeft, child: _default(row, false)),
          Wrap(spacing: 4, children: _actions(row, false)),
        ];
      },
      compactRow: (context, i) {
        final row = rows[i];
        return AckwrapTableCard(
          title: _providerName(row),
          fields: [
            Row(
              spacing: 16,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: AckwrapTableField(
                    strings.typeLabel,
                    Text(_providerType(row)),
                  ),
                ),
                Expanded(
                  child: AckwrapTableField(strings.status, _status(row, true)),
                ),
              ],
            ),
            AckwrapTableField(strings.defaultLabel, _default(row, true)),
          ],
          actions: _actions(row, true),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final catalog = _saved;
    final mobile =
        AckwrapTokens.of(context).mobile ||
        SystemVpnScope.maybeOf(context) != null;
    final narrow = MediaQuery.sizeOf(context).width < 640;
    return _SettingsCard(
      key: const ValueKey('settings-geo-providers-card'),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _SettingsHeading(
            title: strings.geoIpProvider,
            icon: Icons.location_on_outlined,
            action: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 123),
              child: AckwrapActionButton(
                key: const ValueKey('settings-add-provider'),
                label: strings.addProvider,
                icon: Icons.add_rounded,
                size: AckwrapButtonSize.toolbar,
                onPressed: _canEdit && catalog?.templates.isNotEmpty == true
                    ? _open
                    : null,
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            strings.exportIpAndRouteTrackerPages,
            style: _settingCaption(context),
          ),
          if (_notice case final notice?) ...[
            const SizedBox(height: 12),
            notice,
          ],
          if (catalog != null) ...[
            const SizedBox(height: 12),
            if (mobile || narrow)
              _table(context, catalog.providers, true)
            else
              Flexible(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final scroll =
                        constraints.maxWidth <
                        MediaQuery.textScalerOf(context).scale(700);
                    final gutter = scroll ? 15 : 0;
                    final rowCount = catalog.providers.length;
                    final natural = math.max(170.0, 35.0 + rowCount * 45);
                    final height = constraints.hasBoundedHeight
                        ? constraints.maxHeight
                        : natural + gutter;
                    final rowHeight = rowCount == 0
                        ? 44.0
                        : math.max(44.0, (height - gutter - 35) / rowCount - 1);
                    return SizedBox(
                      height: height,
                      child: _table(
                        context,
                        catalog.providers,
                        false,
                        rowHeight: rowHeight,
                      ),
                    );
                  },
                ),
              ),
          ],
        ],
      ),
    );
  }
}

String _providerName(GeoProvider row) =>
    libraryDisplayLabel(row.settings.name, 'Provider ${row.id}');

String _providerType(GeoProvider row) => row.builtin
    ? strings.internal2
    : (row.settings.template == 'ip.sb'
          ? 'ip.sb'
          : libraryDisplayLabel(row.settings.template, strings.custom));

String _templateLabel(GeoProviderTemplate template) =>
    template.key == 'ip.sb' && template.name.toLowerCase() == 'ip.sb'
    ? 'IP.SB'
    : libraryDisplayLabel(template.name, strings.custom);

class _GeoProviderDialog extends StatefulWidget {
  const _GeoProviderDialog({
    required this.row,
    required this.templates,
    required this.onSave,
  });

  final GeoProvider? row;
  final List<GeoProviderTemplate> templates;
  final Future<void> Function(GeoProviderSettings draft) onSave;

  @override
  State<_GeoProviderDialog> createState() => _GeoProviderDialogState();
}

class _GeoProviderDialogState extends State<_GeoProviderDialog> {
  GeoProviderSettings? get _current => widget.row?.settings;
  late var _template = _current?.template ?? widget.templates.first.key;
  late final _name = TextEditingController(
    text: _current == null
        ? _templateName(_template)
        : libraryDisplayLabel(_current!.name, ''),
  );
  final _url = TextEditingController();
  late final _parameter = TextEditingController(
    text: _current?.ipParameter ?? '',
  );
  late final _mapping = TextEditingController(
    text: const JsonEncoder.withIndent('  ').convert(_current?.mapping ?? {}),
  );
  late var _enabled = _current?.enabled ?? true;
  late var _isDefault = _current?.isDefault ?? false;

  String _templateName(String key) {
    if (key == 'custom') return '';
    final choice = widget.templates
        .where((item) => item.key == key)
        .firstOrNull;
    return choice == null ? '' : _templateLabel(choice);
  }

  bool get _custom => _current != null || _template == 'custom';
  String get _effectiveUrl =>
      _url.text.trim().isEmpty ? _current?.url ?? '' : _url.text.trim();

  Map<String, String>? _parseMapping() {
    try {
      final decoded = jsonDecode(_mapping.text);
      if (decoded is! Map<String, Object?>) return null;
      final path = RegExp(r'^[a-zA-Z0-9_-]+(?:\.[a-zA-Z0-9_-]+)*$');
      final values = <String, String>{};
      for (final entry in decoded.entries) {
        final value = entry.value;
        if (value is! String || (value.isNotEmpty && !path.hasMatch(value))) {
          return null;
        }
        values[entry.key] = value;
      }
      return values['country']?.isNotEmpty == true ||
              values['country_code']?.isNotEmpty == true
          ? values
          : null;
    } on FormatException {
      return null;
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    _parameter.dispose();
    _mapping.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final keys = {
      for (final item in widget.templates) item.key: _templateLabel(item),
      if (!widget.templates.any((item) => item.key == _template))
        _template: strings.currentTemplate,
    };
    return _SettingsEditorDialog(
      title: _current == null
          ? strings.addGeoipprovider
          : strings.editGeoipprovider,
      size: AckwrapDialogSize.large,
      body: (context, enabled) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 16,
        children: [
          AckwrapField(
            label: strings.presetTemplates,
            labelStyle: _settingLabel(context, large: true),
            child: AckwrapSelect<String>(
              value: _template,
              items: [
                for (final item in keys.entries)
                  DropdownMenuItem(value: item.key, child: Text(item.value)),
              ],
              onChanged: !enabled || _current != null
                  ? null
                  : (choice) {
                      if (choice == null || _template == choice) return;
                      setState(() {
                        _template = choice;
                        _name.text = _templateName(choice);
                        _url.clear();
                        _parameter.clear();
                        _mapping.text = '{}';
                      });
                    },
            ),
          ),
          _SettingsField(
            label: strings.name,
            largeLabel: true,
            controller: _name,
            maxLength: 128,
            enabled: enabled,
            validator: (raw) =>
                raw?.trim().isNotEmpty == true ? null : strings.enterName,
          ),
          if (_custom) ...[
            _SettingsField(
              label: strings.httpsUrl,
              largeLabel: true,
              controller: _url,
              maxLength: 2048,
              enabled: enabled,
              hint: _current == null
                  ? 'https://api.example.com/geo/{ip}'
                  : strings.keepEmptyOriginalAddress,
              validator: (_) => validSettingsUrl(_effectiveUrl, httpsOnly: true)
                  ? null
                  : strings.enterHttpsUrlThatDoesNot,
            ),
            _SettingsField(
              label: strings.ipQueryParametersName,
              largeLabel: true,
              controller: _parameter,
              maxLength: 128,
              enabled: enabled,
              hint: strings.leaveEmptyOnUrlIncludingIp,
              validator: (raw) =>
                  _effectiveUrl.contains('{ip}') ||
                      RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(raw?.trim() ?? '')
                  ? null
                  : strings.urlMustContainIpOrFill,
            ),
            _SettingsField(
              label: strings.jsonFieldMap,
              largeLabel: true,
              controller: _mapping,
              maxLength: 16384,
              enabled: enabled,
              lines: 10,
              validator: (_) => _parseMapping() != null
                  ? null
                  : strings.enterJsonFieldMapWithCountry,
            ),
          ],
          Wrap(
            spacing: 20,
            runSpacing: 8,
            children: [
              AckwrapCheckbox(
                label: strings.enable,
                inline: true,
                value: _enabled,
                onChanged: enabled && !_isDefault
                    ? (value) => setState(() => _enabled = value)
                    : null,
              ),
              AckwrapCheckbox(
                label: strings.setAsDefault,
                inline: true,
                value: _isDefault,
                onChanged: enabled && _current?.isDefault != true
                    ? (value) => setState(() {
                        _isDefault = value;
                        if (value) _enabled = true;
                      })
                    : null,
              ),
            ],
          ),
          Text(
            strings.fieldPathEGDataCountry,
            style: _settingCaption(
              context,
              color: AckwrapTokens.of(context).tertiary,
            ),
          ),
        ],
      ),
      onSave: () => widget.onSave((
        name: _name.text.trim(),
        template: _template,
        url: _custom ? _effectiveUrl : '',
        ipParameter: _custom ? _parameter.text.trim() : '',
        mapping: _custom ? _parseMapping()! : const {},
        enabled: _enabled,
        isDefault: _isDefault,
      )),
    );
  }
}
