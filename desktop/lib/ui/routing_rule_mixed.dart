part of 'routing_page.dart';

// The object identity keeps an input and its lookup state with its own row
// even when an earlier condition is removed.
class _MixedConditionDraft {
  _MixedConditionDraft(this.condition);
  _MixedConditionDraft.empty()
    : this((type: ManualRouteType.domainSuffix, value: ''));

  MixedRouteCondition condition;
}

class _MixedRuleConditions extends StatelessWidget {
  const _MixedRuleConditions({
    required this.rows,
    required this.api,
    required this.enabled,
    required this.onAdd,
    required this.onDelete,
    required this.onChange,
  });

  final List<_MixedConditionDraft> rows;
  final RoutingApi api;
  final bool enabled;
  final VoidCallback onAdd;
  final ValueChanged<_MixedConditionDraft> onDelete;
  final void Function(_MixedConditionDraft, MixedRouteCondition) onChange;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final text = Theme.of(context).textTheme;
    final label = text.bodySmall?.copyWith(fontWeight: FontWeight.w500);
    final note = text.labelSmall?.copyWith(color: t.tertiary);
    BoxDecoration box(Color fill, Color border) => BoxDecoration(
      color: fill,
      border: Border.all(color: border),
      borderRadius: BorderRadius.circular(t.radiusLarge),
    );

    Widget entry(int index, _MixedConditionDraft row) {
      final (:type, :value) = row.condition;
      final select = AckwrapSelect<ManualRouteType>(
        label: strings.matchType,
        fieldKey: ValueKey('routing-mixed-type:$index'),
        value: type,
        items: [
          for (final option in ManualRouteType.values)
            if (option != ManualRouteType.mixed &&
                (option != ManualRouteType.processName ||
                    SystemVpnScope.maybeOf(context) == null ||
                    type == option))
              DropdownMenuItem(
                value: option,
                enabled: option != ManualRouteType.processName ||
                    SystemVpnScope.maybeOf(context) == null,
                child: Text(_manualTypeLabel(option)),
              ),
        ],
        onChanged: !enabled
            ? null
            : (next) {
                if (next != null) onChange(row, (type: next, value: value));
              },
      );
      final input = _MixedRuleValue(
        api: api,
        type: type,
        value: value,
        index: index,
        enabled: enabled && (type != ManualRouteType.processName ||
            SystemVpnScope.maybeOf(context) == null),
        onChanged: (text) => onChange(row, (type: type, value: text)),
      );
      return Container(
        key: ObjectKey(row),
        padding: const EdgeInsets.all(12),
        decoration: box(t.elevated, t.line),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 8,
          children: [
            Row(
              spacing: 12,
              children: [
                Expanded(
                  child: Text(
                    strings.condition((index + 1).toString()),
                    style: label,
                  ),
                ),
                if (rows.length > 1)
                  Tooltip(
                    message: strings.removeCondition((index + 1).toString()),
                    child: AckwrapActionButton(
                      key: ValueKey('routing-mixed-delete:$index'),
                      label: strings.delete,
                      icon: Icons.delete_outline,
                      variant: AckwrapButtonVariant.dangerAction,
                      onPressed: enabled ? () => onDelete(row) : null,
                    ),
                  ),
              ],
            ),
            LayoutBuilder(
              builder: (context, constraints) {
                final inline =
                    MediaQuery.sizeOf(context).width >= 640 &&
                    constraints.maxWidth >=
                        MediaQuery.textScalerOf(context).scale(320);
                return inline
                    ? Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 8,
                        children: [
                          SizedBox(width: 180, child: select),
                          Expanded(child: input),
                        ],
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: 8,
                        children: [select, input],
                      );
              },
            ),
          ],
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: box(t.base, t.border),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          Row(
            spacing: 12,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 4,
                  children: [
                    Text(strings.mixedMatchingConditions, style: label),
                    Text(strings.oneConditionHitsItCreatedWith, style: note),
                  ],
                ),
              ),
              AckwrapActionButton(
                key: const ValueKey('routing-mixed-add'),
                label: strings.addCondition,
                icon: Icons.add,
                onPressed: enabled ? onAdd : null,
              ),
            ],
          ),
          for (final (index, row) in rows.indexed) entry(index, row),
        ],
      ),
    );
  }
}

class _MixedRuleValue extends StatefulWidget {
  const _MixedRuleValue({
    required this.api,
    required this.type,
    required this.value,
    required this.index,
    required this.enabled,
    required this.onChanged,
  });

  final RoutingApi api;
  final ManualRouteType type;
  final String value;
  final int index;
  final bool enabled;
  final ValueChanged<String> onChanged;

  @override
  State<_MixedRuleValue> createState() => _MixedRuleValueState();
}

class _MixedRuleValueState extends State<_MixedRuleValue> with _GeoTagLookup {
  late final _text = TextEditingController(text: widget.value);
  final _focus = FocusNode();

  @override
  RoutingApi get _lookupApi => widget.api;
  @override
  ManualRouteType get _lookupType => widget.type;
  @override
  bool get _lookupEnabled => widget.enabled && widget.type.isGeo;
  @override
  String get _lookupFailure => strings.tabLoadingFailedResearchOrManually;

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (_focus.hasFocus) _searchGeoTags(_text.text, immediate: true);
    });
  }

  @override
  void didUpdateWidget(_MixedRuleValue oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.type != widget.type ||
        (oldWidget.enabled && !widget.enabled)) {
      _cancelLookup();
      _notice = _error = null;
    }
  }

  @override
  void dispose() {
    _focus.dispose();
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final text = Theme.of(context).textTheme;
    final type = widget.type;
    return AckwrapField(
      label: strings.matchValue,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 4,
        children: [
          TextFormField(
            key: ValueKey('routing-mixed-value:${widget.index}'),
            controller: _text,
            focusNode: _focus,
            enabled: widget.enabled,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            textInputAction: TextInputAction.next,
            validator: (value) =>
                validateMixedRouteCondition(type, value ?? ''),
            onChanged: (value) {
              widget.onChanged(value);
              _searchGeoTags(value);
            },
            style: text.bodySmall?.copyWith(fontFamily: 'monospace'),
            decoration: InputDecoration(
              hintText: switch (type) {
                ManualRouteType.ipCidr => '192.0.2.0/24',
                ManualRouteType.geoIp => 'cn',
                ManualRouteType.geoSite => 'geolocation-!cn',
                ManualRouteType.ruleSet => 'geosite-cn',
                ManualRouteType.processName => 'chrome.exe',
                _ => 'google.com',
              },
              errorMaxLines: 2,
            ),
          ),
          if (type.isGeo) ...[
            Text(
              type == ManualRouteType.geoSite
                  ? strings.searchableDatabaseClassificationGeolocationCnBelongs
                  : strings.onlyFillInAreaCodesE,
              style: text.labelSmall?.copyWith(color: t.tertiary),
            ),
            if (_error ?? _notice case final message?)
              Semantics(
                liveRegion: true,
                child: Text(
                  message,
                  style: text.labelSmall?.copyWith(
                    color: _error == null ? t.tertiary : t.error,
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }
}
