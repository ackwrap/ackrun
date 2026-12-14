part of 'routing_page.dart';

class _RuleEditor extends StatefulWidget {
  const _RuleEditor({
    required this.api,
    required this.existing,
    required this.newGeo,
    required this.onSave,
    required this.configureProxy,
  });

  final RoutingApi api;
  final DesktopRouteRule? existing;
  final bool newGeo;
  final Future<String?> Function(RouteRuleDraft) onSave;
  final Future<bool> Function(RouteRuleDraft) configureProxy;

  @override
  State<_RuleEditor> createState() => _RuleEditorState();
}

class _RuleEditorState extends State<_RuleEditor> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _name;
  late final TextEditingController _values;
  final _mixed = <_MixedConditionDraft>[];
  String _emoji = '';
  late ManualRouteType _type;
  late ManualRouteAction _action;
  late bool _enabled, _invert;
  bool _saving = false;
  String? _error;

  bool get _boundProxy => widget.existing?.outbound == 'proxy';

  Iterable<String> get _mixedValues => _mixed.map(
    (row) => formatMixedRouteCondition(row.condition.type, row.condition.value),
  );

  RouteRuleDraft get _draft => RouteRuleDraft(
    name: _boundProxy
        ? widget.existing!.name
        : _emoji.isEmpty
        ? _name.text
        : '$_emoji ${_name.text.trim()}',
    type: _type,
    values: _type == ManualRouteType.mixed
        ? _mixedValues
        : _values.text.split('\n'),
    action: _action,
    enabled: _enabled,
    invert: _invert,
  );

  @override
  void initState() {
    super.initState();
    final rule = widget.existing;
    var name = rule?.name ?? (widget.newGeo ? strings.geositeRules : '');
    final first = name.characters.firstOrNull;
    if (first != null && name.startsWith('$first ') && _isRuleEmoji(first)) {
      _emoji = first;
      name = name.substring(first.length + 1).trimLeft();
    }
    _name = TextEditingController(text: name);
    _values = TextEditingController(text: rule?.values.join('\n'));
    _type =
        rule?.manualType ??
        (widget.newGeo
            ? ManualRouteType.geoSite
            : ManualRouteType.domainSuffix);
    _action =
        rule?.manualAction ??
        (widget.newGeo ? ManualRouteAction.proxy : ManualRouteAction.direct);
    _enabled = rule?.enabled ?? true;
    _invert = rule?.invert ?? false;
    if (_type == ManualRouteType.mixed) {
      _mixed.addAll(
        rule!.values.map(
          (value) => _MixedConditionDraft(parseMixedRouteCondition(value)!),
        ),
      );
      if (_mixed.isEmpty) _mixed.add(_MixedConditionDraft.empty());
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _values.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving || !_form.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    final draft = _draft;
    final isNewProxy =
        widget.existing == null && draft.action == ManualRouteAction.proxy;
    final saved = isNewProxy ? await widget.configureProxy(draft) : false;
    final error = isNewProxy ? null : await widget.onSave(draft);
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    if (saved || (!isNewProxy && error == null)) {
      Navigator.of(context).pop(true);
      return;
    }
    setState(() {
      _saving = false;
      _error = error;
    });
  }

  void _addGeoTag(String tag) {
    final values = _draft.values;
    if (values.any((value) => value.toLowerCase() == tag.toLowerCase())) return;
    final next = [...values, tag].join('\n');
    setState(() {
      _values.value = TextEditingValue(
        text: next,
        selection: TextSelection.collapsed(offset: next.length),
      );
    });
  }

  void _changeType(ManualRouteType? value) {
    if (value == null || value == _type) return;
    setState(() {
      if (value == ManualRouteType.mixed) {
        for (final raw in _values.text.split('\n')) {
          final text = raw.trim();
          if (text.isNotEmpty) {
            _mixed.add(_MixedConditionDraft((type: _type, value: text)));
          }
        }
        if (_mixed.isEmpty) _mixed.add(_MixedConditionDraft.empty());
      } else if (_type == ManualRouteType.mixed) {
        final mobile =
            context.getInheritedWidgetOfExactType<SystemVpnScope>() != null;
        _values.text = _mixed
            .where(
              (row) =>
                  !mobile || row.condition.type != ManualRouteType.processName,
            )
            .map((row) => row.condition.value.trim())
            .where((text) => text.isNotEmpty)
            .join('\n');
        _mixed.clear();
      }
      _type = value;
      if (!value.supportsAdvancedActions && !_action.isSimple) {
        _action = ManualRouteAction.direct;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context);
    final narrow = MediaQuery.sizeOf(context).width < 640;
    final labelStyle = theme.textTheme.bodySmall?.copyWith(
      height: 4 / 3,
      fontWeight: FontWeight.w500,
    );
    Widget field(String label, Widget child) =>
        AckwrapField(label: label, labelStyle: labelStyle, child: child);
    final fields = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: [
        field(
          strings.ruleName,
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 8,
            children: [
              _RuleEmojiPicker(
                value: _emoji,
                onChanged: _saving || _boundProxy
                    ? null
                    : (value) => setState(() => _emoji = value),
              ),
              Expanded(
                child: TextFormField(
                  key: const ValueKey('routing-rule-name'),
                  controller: _name,
                  enabled: !_saving && !_boundProxy,
                  textInputAction: TextInputAction.next,
                  validator: RouteRuleDraft.validateName,
                  autocorrect: false,
                  enableSuggestions: false,
                  enableIMEPersonalizedLearning: false,
                  decoration: InputDecoration(
                    hintText: strings.forExampleOpenaiProxy,
                    errorMaxLines: 2,
                  ),
                ),
              ),
            ],
          ),
        ),
        AckwrapFormColumns(
          columns: 2,
          rowGap: 12,
          children: [
            field(
              strings.matchType,
              AckwrapSelect<ManualRouteType>(
                fieldKey: const ValueKey('routing-rule-type'),
                value: _type,
                items: [
                  for (final item in ManualRouteType.values)
                    if (item.supportsStandaloneEditor &&
                        (!_boundProxy || item.supportsAdvancedActions))
                      DropdownMenuItem(
                        value: item,
                        child: Text(_manualTypeLabel(item)),
                      ),
                ],
                onChanged: _saving ? null : _changeType,
              ),
            ),
            field(
              strings.actionAfterHit,
              AckwrapSelect<ManualRouteAction>(
                fieldKey: const ValueKey('routing-rule-action'),
                value: _action,
                items: [
                  for (final item in ManualRouteAction.values)
                    if (item.isSimple ||
                        (_type.supportsAdvancedActions &&
                            item == ManualRouteAction.bypass) ||
                        (_type.supportsAdvancedActions &&
                            item == ManualRouteAction.proxy &&
                            (widget.existing == null || _boundProxy)))
                      DropdownMenuItem(
                        value: item,
                        child: Text(_ruleActionLabel(item.wireName)),
                      ),
                ],
                onChanged: _saving || _boundProxy
                    ? null
                    : (value) {
                        if (value != null) setState(() => _action = value);
                      },
              ),
            ),
          ],
        ),
        if (_boundProxy)
          Text(
            strings.onlyChangesMatchingConditionsAndRule,
            style: theme.textTheme.labelSmall?.copyWith(color: t.tertiary),
          ),
        if (_action == ManualRouteAction.bypass)
          Text(
            strings.openwrtSTunAutomaticallyReorientedPrefers,
            style: theme.textTheme.labelSmall?.copyWith(color: t.tertiary),
          ),
        if (_type == ManualRouteType.mixed)
          _MixedRuleConditions(
            rows: _mixed,
            api: widget.api,
            enabled: !_saving,
            onAdd: () =>
                setState(() => _mixed.add(_MixedConditionDraft.empty())),
            onDelete: (row) => setState(() => _mixed.remove(row)),
            onChange: (row, value) => setState(() => row.condition = value),
          )
        else
          field(
            strings.matchValue,
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 6,
              children: [
                SizedBox(
                  height: 210,
                  child: TextFormField(
                    key: const ValueKey('routing-rule-values'),
                    controller: _values,
                    expands: true,
                    maxLines: null,
                    textAlignVertical: TextAlignVertical.top,
                    enabled: !_saving,
                    autocorrect: false,
                    enableSuggestions: false,
                    enableIMEPersonalizedLearning: false,
                    keyboardType: TextInputType.multiline,
                    onChanged: (_) => setState(() {}),
                    validator: (text) => RouteRuleDraft.validateValues(
                      _type,
                      (text ?? '').split('\n'),
                    ),
                    style: theme.textTheme.bodyLarge?.copyWith(
                      fontFamily: 'monospace',
                    ),
                    decoration: InputDecoration(
                      hintText: switch (_type) {
                        ManualRouteType.geoIp => 'cn\nprivate\nus',
                        ManualRouteType.geoSite =>
                          'geolocation-!cn\nyoutube\ngoogle',
                        ManualRouteType.ipCidr => '192.0.2.0/24\n2001:db8::/32',
                        _ => 'google.com\ntelegram.org\ngithub.com',
                      },
                      errorMaxLines: 3,
                      enabledBorder: t.dark
                          ? t.fieldBorder.copyWith(borderSide: BorderSide.none)
                          : null,
                    ),
                  ),
                ),
                Text(
                  switch (_type) {
                    ManualRouteType.geoSite => strings.fillInOrSearchForGeosite,
                    ManualRouteType.geoIp => strings.fillInGeoipAreaCodeE,
                    _ => strings.oneValuePerRowSavesEmpty,
                  },
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: t.tertiary,
                    fontWeight: FontWeight.w400,
                  ),
                ),
              ],
            ),
          ),
        if (_type.isGeo)
          _GeoTagSearch(
            key: ValueKey(_type),
            api: widget.api,
            type: _type,
            enabled: !_saving,
            onAdd: _addGeoTag,
          ),
        DecoratedBox(
          decoration: BoxDecoration(
            color: t.base,
            border: Border.all(color: t.border),
            borderRadius: BorderRadius.circular(t.radiusLarge),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
            child: Wrap(
              spacing: 20,
              runSpacing: 8,
              children: [
                AckwrapCheckbox(
                  key: const ValueKey('routing-rule-enabled'),
                  label: strings.enableRule,
                  value: _enabled,
                  inline: true,
                  onChanged: _saving
                      ? null
                      : (value) => setState(() => _enabled = value),
                ),
                AckwrapCheckbox(
                  key: const ValueKey('routing-rule-invert'),
                  label: strings.reverseMatch,
                  value: _invert,
                  inline: true,
                  onChanged: _saving
                      ? null
                      : (value) => setState(() => _invert = value),
                ),
              ],
            ),
          ),
        ),
        if (_error case final error?)
          AckwrapNotice(message: error, isError: true),
      ],
    );
    final preview = _RulePreview(
      draft: _draft,
      mixedValues: _type == ManualRouteType.mixed ? _mixedValues : null,
      key: const ValueKey('routing-draft-preview'),
    );
    return PopScope<bool>(
      canPop: !_saving,
      child: AckwrapDialog(
        size: AckwrapDialogSize.wide,
        panelKey: const ValueKey('routing-rule-editor-panel'),
        closable: !_saving,
        focusClose: true,
        reserveScrollbarSpace: narrow,
        title: Row(
          spacing: 8,
          children: [
            const Icon(Icons.alt_route, size: 18),
            Flexible(
              child: Text(
                widget.existing == null
                    ? strings.addRouteRule
                    : strings.editRouteRules,
              ),
            ),
          ],
        ),
        content: Form(
          key: _form,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final twoColumns =
                  MediaQuery.sizeOf(context).width >= 1024 &&
                  constraints.maxWidth >=
                      MediaQuery.textScalerOf(context).scale(740);
              if (!twoColumns) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 20,
                  children: [fields, preview],
                );
              }
              final formWidth = (constraints.maxWidth - 20) / 1.9;
              return Stack(
                children: [
                  SizedBox(width: formWidth, child: fields),
                  Positioned(
                    top: 0,
                    bottom: 0,
                    right: 0,
                    width: constraints.maxWidth - 20 - formWidth,
                    child: preview,
                  ),
                ],
              );
            },
          ),
        ),
        actions: [
          AckwrapActionButton(
            label: strings.cancel,
            onPressed: _saving ? null : () => Navigator.of(context).pop(),
          ),
          AckwrapActionButton(
            key: const ValueKey('routing-rule-save'),
            label: _saving ? strings.saving : strings.saveRules,
            icon: Icons.save_outlined,
            variant: AckwrapButtonVariant.successAction,
            onPressed: _saving ? null : _save,
          ),
        ],
      ),
    );
  }
}

/// Only previews the currently supported local draft, not the full config,
/// and never calls the backend while the user types.
class _RulePreview extends StatefulWidget {
  const _RulePreview({super.key, required this.draft, this.mixedValues});

  final RouteRuleDraft draft;
  final Iterable<String>? mixedValues;

  @override
  State<_RulePreview> createState() => _RulePreviewState();
}

class _RulePreviewState extends State<_RulePreview> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final type = Theme.of(context).textTheme;
    final visible = !t.mobile || _expanded;
    final header = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        spacing: 8,
        children: [
          Icon(Icons.data_object, size: 16, color: t.text),
          Expanded(
            child: Text(strings.sendBoxRulePreview, style: type.titleSmall),
          ),
          if (t.mobile)
            Icon(
              _expanded ? Icons.expand_less : Icons.expand_more,
              size: 18,
              color: t.secondary,
            ),
        ],
      ),
    );
    return Container(
      decoration: BoxDecoration(
        color: t.base,
        border: Border.all(color: t.border),
        borderRadius: BorderRadius.circular(t.radiusLarge),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (t.mobile)
            Semantics(
              button: true,
              expanded: _expanded,
              child: InkWell(
                borderRadius: BorderRadius.circular(t.radiusLarge),
                onTap: () => setState(() => _expanded = !_expanded),
                child: header,
              ),
            )
          else
            header,
          if (visible) ...[
            Divider(height: 1, color: t.line),
            Flexible(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 480),
                child: SingleChildScrollView(
                  primary: false,
                  padding: const EdgeInsets.all(16),
                  child: SelectableText(
                    const JsonEncoder.withIndent('  ').convert(
                      previewRouteRuleDraft(
                        widget.draft,
                        mixedValues: widget.mixedValues,
                      ),
                    ),
                    style: type.bodySmall?.copyWith(
                      fontFamily: 'monospace',
                      color: t.secondary,
                      height: 2,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _DeleteRuleDialog extends StatelessWidget {
  const _DeleteRuleDialog({required this.rule});

  final DesktopRouteRule rule;

  @override
  Widget build(BuildContext context) {
    return AckwrapDialog(
      size: AckwrapDialogSize.small,
      focusClose: true,
      title: Text(strings.deleteRule),
      content: Text(
        strings.deleteThisWillOnlyRemoveRules((_ruleName(rule)).toString()),
      ),
      actions: [
        AckwrapActionButton(
          label: strings.cancel,
          onPressed: () => Navigator.of(context).pop(false),
        ),
        AckwrapActionButton(
          label: strings.confirmDelete,
          variant: AckwrapButtonVariant.danger,
          onPressed: () => Navigator.of(context).pop(true),
        ),
      ],
    );
  }
}
