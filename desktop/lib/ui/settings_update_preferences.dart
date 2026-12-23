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

  bool get pending =>
      _saving ||
      (_saved != null &&
          (_acceleration != _saved!.acceleration ||
              (_acceleration == UpdateAcceleration.custom &&
                  _mirror.text.trim().isNotEmpty &&
                  _mirror.text.trim() != _saved!.mirror.trim())));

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
      return _saved?.mirror.trim().isNotEmpty == true
          ? null
          : strings.enterCustomMirrorUrl;
    }
    return validSettingsUrl(text) ? null : strings.enterValidHttpSUrlWithout;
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
      AckwrapToastHost.show(context, strings.noUpdateSettingsToSave);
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
          _error = () => latest == null
              ? strings.couldNotVerifyUpdateSettingsBeforeSave
              : strings.backendUpdateSettingsHaveBeenChanged;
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
          strings.updateProxySettingsSaved,
          kind: AckwrapToastKind.success,
        );
      } else if (!accepted &&
          confirmed != null &&
          baseline.matches(confirmed)) {
        setState(
          () =>
              _error = () => strings.cannotSaveUpdatedSettingsCheckAcceleration,
        );
      } else {
        setState(() {
          _saved = null;
          _error = () => strings.updateSettingsSaveUnconfirmed;
        });
      }
    } finally {
      if (_owns(api)) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final mobile = SystemVpnScope.maybeOf(context) != null;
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
              _SettingsHeading(
                title: strings.updateSettings,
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
                      strings.downloadAcceleration,
                      style: _settingLabel(context, large: true),
                    ),
                  ),
                  AckwrapSelect<UpdateAcceleration>(
                    label: strings.downloadAcceleration,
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
                  label: strings.customMirrorUrl,
                  largeLabel: true,
                  controller: _mirror,
                  enabled: _canEdit,
                  hint: _saved?.mirror.trim().isNotEmpty == true
                      ? strings.savedAddressLeftEmpty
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
                        mobile
                            ? strings.appUpdateProxyNoteMobile
                            : strings.versionsCheckToAccessGithubApi,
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
                    label: _saving
                        ? strings.saving
                        : strings.saveUpdateSettings,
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
