part of 'settings_page.dart';

class _ExperimentalPane extends StatefulWidget {
  const _ExperimentalPane({super.key, required this.api});

  final DesktopSettingsApi? api;

  @override
  State<_ExperimentalPane> createState() => _ExperimentalPaneState();
}

class _ExperimentalPaneState extends State<_ExperimentalPane> {
  final _form = GlobalKey<FormState>();
  final _port = TextEditingController();
  final _secret = TextEditingController();
  ExperimentalSettings? _saved;
  var _cacheEnabled = false;
  var _storeFakeIp = false;
  var _storeDns = false;
  var _showSecret = false;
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

  @override
  void dispose() {
    _port.dispose();
    _secret.dispose();
    super.dispose();
  }

  void _populate(ExperimentalSettings values) {
    _saved = values;
    _port.text = values.port;
    _secret.text = values.secret;
    _cacheEnabled = values.cacheEnabled;
    _storeFakeIp = values.storeFakeIp;
    _storeDns = values.storeDns;
    _showSecret = false;
    _needsRead = false;
    _error = null;
  }

  Future<ExperimentalSettingsSnapshot?> _read(DesktopSettingsApi api) async {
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
      _showSecret = false;
      _error = null;
    });
    final snapshot = await _read(api);
    if (!mounted) return;
    setState(() {
      _reading = false;
      if (snapshot != null) {
        _populate(snapshot.values);
      } else {
        _needsRead = true;
        _error = strings.readExperimentalSettingsFailed;
      }
    });
  }

  void _generateSecret() {
    if (!_canEdit) return;
    const alphabet =
        'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';
    final random = math.Random.secure();
    _secret.text = List.generate(
      32,
      (_) => alphabet[random.nextInt(64)],
    ).join();
  }

  Future<void> _save() async {
    final api = widget.api;
    final baseline = _saved;
    if (api == null || baseline == null || !_canEdit) return;
    if (!_validateSettings(_form)) return;
    final intended = ExperimentalSettings(
      port: normalizedExperimentalPort(_port.text)!,
      secret: _secret.text,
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
      _showSecret = false;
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
      if (!baseline.sameValues(latest.values)) {
        _fail(strings.backendSettingsHaveChangedButNot, needsRead: true);
        return;
      }

      var accepted = false;
      try {
        await api.setExperimentalSettings(intended, latest: latest);
        accepted = true;
      } catch (_) {
        // A failed response can follow a partial application. Read back
        // before deciding whether it is safe to offer another save.
      }
      if (!mounted) return;
      final current = (await _read(api))?.values;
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
          const _ExperimentalHeading(),
          const SizedBox(height: 20),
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
              child: Form(
                key: _form,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 24,
                  children: [
                    _ExperimentalApiFields(
                      port: _port,
                      secret: _secret,
                      enabled: _canEdit,
                      showSecret: _showSecret,
                      onGenerate: _generateSecret,
                      onReveal: () =>
                          setState(() => _showSecret = !_showSecret),
                    ),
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
            ),
        ],
      ),
    );
  }
}

class _ExperimentalHeading extends StatelessWidget {
  const _ExperimentalHeading();

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final scale = MediaQuery.textScalerOf(context);
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      spacing: 12,
      runSpacing: 12,
      children: [
        ConstrainedBox(
          constraints: BoxConstraints(minWidth: scale.scale(149)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 4,
            children: [
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                children: [
                  Semantics(
                    header: true,
                    child: Text(
                      strings.experimentalSettings,
                      style: Theme.of(
                        context,
                      ).textTheme.titleSmall!.copyWith(height: 20 / 13),
                    ),
                  ),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(t.radiusSmall),
                      color: t.warning.withValues(alpha: .12),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      child: Text(
                        strings.experimental,
                        style: _settingCaption(context, color: t.warning),
                      ),
                    ),
                  ),
                ],
              ),
              Text(
                strings.flashApiWithRunningCacheConfiguration,
                style: _settingCaption(context),
              ),
            ],
          ),
        ),
        ConstrainedBox(
          constraints: BoxConstraints(minWidth: scale.scale(123)),
          child: Text(
            strings.flashApiMandatory,
            style: _settingCaption(context, color: t.success),
          ),
        ),
      ],
    );
  }
}
