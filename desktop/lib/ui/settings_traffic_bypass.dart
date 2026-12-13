part of 'settings_page.dart';

class _TrafficBypassPane extends StatefulWidget {
  const _TrafficBypassPane({
    super.key,
    required this.api,
    required this.coreStopped,
    required this.onOpenNetwork,
  });

  final DesktopSettingsApi? api;
  final bool coreStopped;
  final VoidCallback onOpenNetwork;

  @override
  State<_TrafficBypassPane> createState() => _TrafficBypassPaneState();
}

class _TrafficBypassPaneState extends State<_TrafficBypassPane> {
  final _dialogs = SourceDialogScope();
  List<TrafficBypassRule>? _saved;
  List<TrafficBypassRule> _draft = const [];
  var _reading = false;
  var _saving = false;
  var _needsRead = false;
  String? _error;

  bool get _canEdit => _saved != null && !_reading && !_saving && !_needsRead;

  Set<String> _interfaces(List<TrafficBypassRule> rules) => {
    for (final rule in rules)
      if (rule.kind == TrafficBypassKind.networkInterface) rule.value.trim(),
  };

  bool get _changesInterfaces =>
      _saved != null && !setEquals(_interfaces(_saved!), _interfaces(_draft));

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _dialogs.dispose();
    super.dispose();
  }

  void _useSaved(List<TrafficBypassRule> values) {
    _saved = values;
    _draft = values;
    _needsRead = false;
    _error = null;
  }

  Future<void> _load() async {
    final api = widget.api;
    if (api == null || _reading || _saving) return;
    setState(() => _reading = true);
    try {
      final values = await api.getTrafficBypassRules();
      if (mounted) setState(() => _useSaved(values));
    } catch (_) {
      if (mounted) {
        _fail(strings.readTrafficExclusionsFailed, needsRead: true);
      }
    } finally {
      if (mounted) setState(() => _reading = false);
    }
  }

  Future<void> _add() async {
    if (!_canEdit || _dialogs.isOpen) return;
    final mobile = SystemVpnScope.maybeOf(context) != null;
    final row = await _dialogs.show<TrafficBypassRule>(
      context,
      (_) => _BypassEditor(existing: _draft, mobile: mobile),
      dismissible: true,
    );
    if (row == null || !mounted || !_canEdit) return;
    setState(() => _draft = [..._draft, row]);
  }

  void _remove(int index) {
    if (!_canEdit || _dialogs.isOpen) return;
    setState(() => _draft = _draft.toList()..removeAt(index));
  }

  void _fail(String error, {bool needsRead = false}) => setState(() {
    _error = error;
    _needsRead = needsRead;
  });

  Future<void> _save() async {
    final api = widget.api;
    final baseline = _saved;
    if (api == null || baseline == null || !_canEdit || _dialogs.isOpen) return;
    final changesInterfaces = _changesInterfaces;
    if (changesInterfaces && !widget.coreStopped) return;
    final intended = _draft;
    if (listEquals(baseline, intended)) {
      AckwrapToastHost.show(
        context,
        strings.thereNoExclusionsToSave,
        kind: AckwrapToastKind.info,
      );
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    var attempted = false;
    try {
      final latest = await api.getTrafficBypassRules();
      if (!mounted) return;
      // A whole-list PUT must not knowingly overwrite edits made in another
      // client. The existing endpoint has no atomic version precondition.
      if (!listEquals(baseline, latest)) {
        _fail(strings.backendListHasBeenChangedAnd, needsRead: true);
        return;
      }
      if (changesInterfaces) {
        final core = await api.getNetworkCoreStatus();
        if (!mounted) return;
        if (core?.permitsChanges != true || !widget.coreStopped) {
          _fail(strings.stopCoreBeforeSavingInterfaceFor);
          return;
        }
        final ok = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(strings.configReviewTitle),
            content: Text(strings.confirmProtectionInterfaces),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(strings.cancel),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(strings.apply),
              ),
            ],
          ),
        );
        if (!mounted ||
            ok != true ||
            widget.api != api ||
            !widget.coreStopped) {
          return;
        }
      }

      var accepted = false;
      try {
        attempted = true;
        await api.setTrafficBypassRules(
          intended,
          confirmProtection: changesInterfaces,
        );
        accepted = true;
      } catch (_) {
        // A backend failure may follow a partial save. Verify, never retry
        // the whole-list PUT automatically, and do not echo rule data.
      }
      if (!mounted) return;
      List<TrafficBypassRule>? actual;
      try {
        actual = await api.getTrafficBypassRules();
      } catch (_) {
        // No trustworthy state to base another save on.
      }
      if (!mounted) return;
      if (accepted && actual != null && _matchesSaved(intended, actual)) {
        final confirmed = actual;
        setState(() => _useSaved(confirmed));
        AckwrapToastHost.show(
          context,
          strings.flowExclusionSettingsSavedConfigurationWill,
          kind: AckwrapToastKind.success,
        );
      } else if (!accepted && listEquals(baseline, actual)) {
        _fail(strings.couldNotSaveTrafficExclusionCheck);
      } else {
        _fail(strings.couldNotVerifySavedResultsReading, needsRead: true);
      }
    } catch (_) {
      if (mounted) {
        _fail(
          attempted
              ? strings.couldNotVerifySavedResultsReading
              : strings.couldNotVerifyStatusBeforeSave,
          needsRead: true,
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  bool _matchesSaved(
    List<TrafficBypassRule> intended,
    List<TrafficBypassRule> actual,
  ) {
    TrafficBypassRule normalized(TrafficBypassRule rule) => (
      kind: rule.kind,
      value: normalizedTrafficBypassValue(rule.kind, rule.value) ?? rule.value,
      remark: rule.remark.trim(),
    );
    return listEquals(
      intended.map(normalized).toList(),
      actual.map(normalized).toList(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final lockInterface = _changesInterfaces && !widget.coreStopped;
    return _SettingsCard(
      key: const ValueKey('traffic-bypass-card'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 16,
        children: [
          _BypassHeading(
            onOpenNetwork: widget.onOpenNetwork,
            onAdd: _canEdit ? _add : null,
          ),
          if (widget.api == null)
            AckwrapNotice(message: strings.connectingToServerAllowsForManaged),
          if (_error case final error?)
            AckwrapNotice(
              message: error,
              isError: true,
              actionLabel: _needsRead ? strings.reread : null,
              onAction: !_reading && _needsRead ? _load : null,
            ),
          if (_reading || _saved != null)
            _BypassList(
              rules: _draft,
              loading: _reading,
              onRemove: _canEdit ? _remove : null,
            ),
          if (lockInterface)
            Text(
              strings.interfacesExcludeUnsavedChangesAndMust,
              style: _settingCaption(
                context,
                color: AckwrapTokens.of(context).warning,
              ),
            ),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 130),
              child: AckwrapActionButton(
                key: const ValueKey('traffic-bypass-save'),
                label: _saving
                    ? strings.saving
                    : strings.saveTrafficExclusionSettings,
                size: AckwrapButtonSize.toolbar,
                onPressed: _canEdit && !lockInterface ? _save : null,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _BypassHeading extends StatelessWidget {
  const _BypassHeading({required this.onOpenNetwork, required this.onAdd});
  final VoidCallback onOpenNetwork;
  final VoidCallback? onAdd;

  @override
  Widget build(BuildContext context) {
    final caption = _settingCaption(context);
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      spacing: 12,
      runSpacing: 12,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 4,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 8,
              children: [
                Icon(
                  Icons.gpp_bad_outlined,
                  size: 18,
                  color: AckwrapTokens.of(context).accent,
                ),
                Semantics(
                  header: true,
                  child: Text(
                    strings.trafficExclusions,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
              ],
            ),
            Text(
              strings.specifiesWhichTrafficBypassesTransparencyAgent,
              style: caption,
            ),
            if (SystemVpnScope.maybeOf(context) == null)
              Text(
                strings.interfaceExclusionAlsoBypassesIpCidr,
                style: caption.copyWith(height: 20 / 12),
              ),
            _SettingsLink(
              strings.viewNetworkAndFirewall,
              onPressed: onOpenNetwork,
            ),
          ],
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 111),
          child: AckwrapActionButton(
            key: const ValueKey('traffic-bypass-add'),
            label: strings.addExclusions,
            icon: Icons.add_rounded,
            size: AckwrapButtonSize.toolbar,
            onPressed: onAdd,
          ),
        ),
      ],
    );
  }
}

class _BypassEditor extends StatefulWidget {
  const _BypassEditor({required this.existing, this.mobile = false});
  final List<TrafficBypassRule> existing;
  final bool mobile;

  @override
  State<_BypassEditor> createState() => _BypassEditorState();
}

class _BypassEditorState extends State<_BypassEditor> {
  final _form = GlobalKey<FormState>();
  final _value = TextEditingController();
  final _remark = TextEditingController();
  late var _kind = widget.mobile
      ? TrafficBypassKind.domain
      : TrafficBypassKind.process;
  var _initialized = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final mobile = widget.mobile || SystemVpnScope.maybeOf(context) != null;
    if ((!_initialized || mobile) &&
        mobile &&
        (_kind == TrafficBypassKind.process ||
            _kind == TrafficBypassKind.networkInterface)) {
      _kind = TrafficBypassKind.domain;
    }
    _initialized = true;
  }

  @override
  void dispose() {
    _value.dispose();
    _remark.dispose();
    super.dispose();
  }

  String? _validateValue(String? input) {
    final text = input?.trim() ?? '';
    if (text.isEmpty) return strings.enterMatchingValueForExclusion;
    final comparable = normalizedTrafficBypassValue(_kind, text)?.toLowerCase();
    if (comparable == null) return _kind.invalid;
    final duplicate = widget.existing.any(
      (rule) =>
          rule.kind == _kind &&
          normalizedTrafficBypassValue(_kind, rule.value)?.toLowerCase() ==
              comparable,
    );
    return duplicate ? strings.exclusionAlreadyExists : null;
  }

  void _addDraft() {
    if (!_validateSettings(_form)) return;
    Navigator.of(context).pop<TrafficBypassRule>((
      kind: _kind,
      value: _value.text.trim(),
      remark: _remark.text.trim(),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final mobile = widget.mobile || SystemVpnScope.maybeOf(context) != null;
    final label = _settingCaption(context).copyWith(height: 19.5 / 12);
    return AckwrapDialog(
      panelKey: const ValueKey('traffic-bypass-dialog'),
      size: AckwrapDialogSize.small,
      focusClose: true,
      title: Text(strings.addExclusions),
      content: Form(
        key: _form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 16,
          children: [
            AckwrapField(
              label: strings.exclusionType,
              labelStyle: label,
              child: AckwrapSelect<TrafficBypassKind>(
                fieldKey: const ValueKey('traffic-bypass-type'),
                value: _kind,
                items: [
                  for (final kind in TrafficBypassKind.values)
                    if (!mobile ||
                        (kind != TrafficBypassKind.process &&
                            kind != TrafficBypassKind.networkInterface))
                      DropdownMenuItem(value: kind, child: Text(kind.label)),
                ],
                onChanged: (kind) {
                  if (kind != null) setState(() => _kind = kind);
                },
              ),
            ),
            _SettingsField(
              key: const ValueKey('traffic-bypass-value'),
              label: strings.matchValue,
              labelStyle: label,
              controller: _value,
              enabled: true,
              hint: _kind.example,
              maxLength: 255,
              validator: _validateValue,
            ),
            _SettingsField(
              key: const ValueKey('traffic-bypass-remark'),
              label: strings.remarksOptional,
              labelStyle: label,
              controller: _remark,
              enabled: true,
              hint: strings.leaveEmpty,
              maxLength: 200,
              validator: (value) =>
                  validTrafficBypassRemark(value?.trim() ?? '')
                  ? null
                  : strings.enterSingleLineCommentWithin200,
            ),
          ],
        ),
      ),
      actions: [
        AckwrapActionButton(
          label: strings.cancel,
          size: AckwrapButtonSize.regular,
          onPressed: () => Navigator.of(context).pop(),
        ),
        AckwrapActionButton(
          key: const ValueKey('traffic-bypass-stage'),
          label: strings.add,
          size: AckwrapButtonSize.regular,
          variant: AckwrapButtonVariant.primary,
          onPressed: _addDraft,
        ),
      ],
    );
  }
}
