part of 'settings_page.dart';

class _ExperimentalPane extends StatefulWidget {
  const _ExperimentalPane({super.key, required this.api});

  final DesktopSettingsApi? api;

  @override
  State<_ExperimentalPane> createState() => _ExperimentalPaneState();
}

class _ExperimentalPaneState extends State<_ExperimentalPane> {
  ExperimentalSettings? _saved;
  var _cacheEnabled = false;
  var _storeFakeIp = false;
  var _storeDns = false;
  var _reading = false;
  var _saving = false;
  var _needsRead = false;
  String? _error;

  bool get _canEdit => _saved != null && !_reading && !_saving && !_needsRead;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  void _populate(ExperimentalSettings values) {
    _saved = values;
    _cacheEnabled = values.cacheEnabled;
    _storeFakeIp = values.storeFakeIp;
    _storeDns = values.storeDns;
    _needsRead = false;
    _error = null;
  }

  Future<ExperimentalSettings?> _read(DesktopSettingsApi api) async {
    try {
      return await api.getExperimentalSettings();
    } catch (_) {
      // Backend messages can contain configuration details. Never echo them.
      return null;
    }
  }

  void _fail(String message, {bool needsRead = false}) => setState(() {
    _error = message;
    _needsRead = needsRead;
  });

  Future<void> _load() async {
    final api = widget.api;
    if (api == null || _reading || _saving) return;
    setState(() {
      _reading = true;
      _error = null;
    });
    final values = await _read(api);
    if (!mounted) return;
    setState(() {
      _reading = false;
      if (values != null) {
        _populate(values);
      } else {
        _needsRead = true;
        _error = strings.readExperimentalSettingsFailed;
      }
    });
  }

  Future<void> _save() async {
    final api = widget.api;
    final baseline = _saved;
    if (api == null || baseline == null || !_canEdit) return;
    final intended = baseline.withCache(
      cacheEnabled: _cacheEnabled,
      storeFakeIp: _storeFakeIp,
      storeDns: _storeDns,
    );
    if (intended.sameValues(baseline)) {
      AckwrapToastHost.show(
        context,
        strings.thereNoExperimentalFeatureSetupTo,
        kind: AckwrapToastKind.info,
      );
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final latest = await _read(api);
      if (!mounted) return;
      if (latest == null) {
        _fail(strings.couldNotVerifySettingsBeforeSave, needsRead: true);
        return;
      }
      // Avoid knowingly replacing a newer form value. The existing PUT
      // endpoint does not give clients an atomic version precondition.
      if (!baseline.sameValues(latest)) {
        _fail(strings.backendSettingsHaveChangedButNot, needsRead: true);
        return;
      }

      var accepted = false;
      try {
        await api.setExperimentalSettings(intended);
        accepted = true;
      } catch (_) {
        // A failed response can follow a partial application. Read back
        // before deciding whether it is safe to offer another save.
      }
      if (!mounted) return;
      final current = await _read(api);
      if (!mounted) return;
      if (accepted && current != null && intended.sameValues(current)) {
        setState(() => _populate(current));
        AckwrapToastHost.show(
          context,
          strings.experimentalFeatureSettingsSaved,
          kind: AckwrapToastKind.success,
        );
      } else if (!accepted && current != null && baseline.sameValues(current)) {
        _fail(strings.couldNotSaveExperimentalFeatureSettings);
      } else {
        _fail(strings.couldNotVerifySavedResultsReading, needsRead: true);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return _SettingsCard(
      key: const ValueKey('experimental-card'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.api == null)
            AckwrapNotice(message: strings.experimentalFunctionsCanBeManagedBy)
          else if (_reading && _saved == null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 48),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  strings.loadingSettings,
                  textAlign: TextAlign.center,
                  style: _settingLabel(
                    context,
                    large: true,
                  ).copyWith(color: AckwrapTokens.of(context).secondary),
                ),
              ),
            ),
          if (_error case final error?) ...[
            AckwrapNotice(
              message: error,
              isError: true,
              actionLabel: _needsRead ? strings.reread : null,
              onAction: !_reading && _needsRead ? _load : null,
            ),
            if (_saved != null) const SizedBox(height: 16),
          ],
          if (_saved != null)
            FocusTraversalGroup(
              policy: OrderedTraversalPolicy(),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 24,
                children: [
                  _ExperimentalCache(
                    cacheEnabled: _cacheEnabled,
                    storeFakeIp: _storeFakeIp,
                    storeDns: _storeDns,
                    onCache: _canEdit
                        ? (value) => setState(() => _cacheEnabled = value)
                        : null,
                    onFakeIp: _canEdit
                        ? (value) => setState(() => _storeFakeIp = value)
                        : null,
                    onDns: _canEdit
                        ? (value) => setState(() => _storeDns = value)
                        : null,
                  ),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minWidth: 143),
                      child: _ExperimentalTab.save.wrap(
                        AckwrapActionButton(
                          key: const ValueKey('experimental-save'),
                          label: _saving
                              ? strings.saving
                              : strings.saveExperimentalSettings,
                          size: AckwrapButtonSize.toolbar,
                          onPressed: _canEdit ? _save : null,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
