part of 'settings_page.dart';

class _CoreAndGeoPane extends _SettingsPane<CoreAndGeoSettings> {
  const _CoreAndGeoPane({
    super.key,
    required super.api,
    required super.revision,
  });

  @override
  State<_CoreAndGeoPane> createState() => _CoreAndGeoPaneState();
}

class _CoreAndGeoPaneState extends State<_CoreAndGeoPane>
    with _SettingsState<CoreAndGeoSettings, _CoreAndGeoPane> {
  GeoDataSource? _pendingSource;
  var _preparingGeo = false;
  var _sourceControlRevision = 0;

  @override
  void didUpdateWidget(_CoreAndGeoPane oldWidget) {
    if (!identical(oldWidget.api, widget.api)) {
      _pendingSource = null;
      _preparingGeo = false;
      _sourceControlRevision++;
    }
    super.didUpdateWidget(oldWidget);
  }

  @override
  Future<CoreAndGeoSettings> read(DesktopSettingsApi api) =>
      api.getCoreAndGeoSettings();

  Future<void> _autoStart(bool enabled) => _commitInline(
    (api) => api.setAutoStartCore(enabled),
    success: () => enabled
        ? strings.coreActivatedAutomatically
        : strings.coreTurnedOffAutomatically,
    verified: (value) => value.autoStart == enabled,
  );

  Future<CoreAndGeoSettings?> _readForSwitch(DesktopSettingsApi api) async {
    try {
      return await read(api);
    } catch (_) {
      // The transport may include deployment details. Keep messages local.
      return null;
    }
  }

  Future<void> _switchSource(GeoDataSource? next) async {
    final api = widget.api;
    final previous = _saved?.source;
    if (!_canEdit || api == null || next == null || next == previous) return;
    final revision = _readRevision;
    bool owns() => _owns(api) && _readRevision == revision;
    setState(() {
      _saving = true;
      _pendingSource = next;
      _error = null;
    });
    void showReadback(CoreAndGeoSettings? value, [String Function()? error]) =>
        setState(() {
          _saved = value;
          _error = error;
          // A fast rejection can leave the FormField's local selection changed
          // without ever rendering a different initialValue during the write.
          if (value?.source != next) _sourceControlRevision++;
        });

    try {
      final latest = await _readForSwitch(api);
      if (!owns()) return;
      if (latest == null || latest.source != previous) {
        showReadback(
          latest,
          () => latest == null
              ? strings.geoDataSourceCheckFailed
              : strings.backendGeoDataSourceHasChanged,
        );
        return;
      }

      setState(() => _preparingGeo = true);
      var accepted = false;
      var rejected = false;
      try {
        await api.setGeoDataSource(next);
        accepted = true;
      } on ApiException catch (error) {
        rejected = error.statusCode == 400 || error.statusCode == 500;
      } catch (_) {
        // Without a definitive response the server may still be preparing.
      }
      if (!owns()) return;
      setState(() => _preparingGeo = false);
      final confirmed = await _readForSwitch(api);
      if (!mounted || !owns()) return;
      if (confirmed == null || (!accepted && !rejected)) {
        showReadback(null, () => strings.couldNotConfirmGeoDataSource);
      } else if (accepted && confirmed.source == next) {
        showReadback(confirmed);
        AckwrapToastHost.show(
          context,
          strings.geoDataSourcesHaveBeenSwitched,
          kind: AckwrapToastKind.success,
        );
      } else if (rejected && confirmed.source == previous) {
        showReadback(confirmed);
        AckwrapToastHost.show(
          context,
          strings.geoDataSourceSwitchFailedOriginal,
          kind: AckwrapToastKind.error,
        );
      } else {
        showReadback(confirmed, () => strings.geoDataSourceChangeUnconfirmed);
      }
    } finally {
      if (owns()) {
        setState(() {
          _saving = false;
          _pendingSource = null;
          _preparingGeo = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final value = _saved;
    final t = AckwrapTokens.of(context);
    final caption = _settingCaption(context).copyWith(height: 20 / 12);
    final label = _settingLabel(
      context,
      large: true,
    ).copyWith(fontWeight: FontWeight.w500);
    final checkbox = Checkbox(
      key: const ValueKey('settings-auto-start'),
      value: value?.autoStart == true,
      onChanged: _canEdit ? (value) => _autoStart(value!) : null,
      semanticLabel: strings.runEmbeddedCoreOnStartup,
      visualDensity: t.compact ? VisualDensity.compact : VisualDensity.standard,
      materialTapTargetSize: t.tapTargets,
    );
    final autoStart = _CoreGeoBox(
      key: const ValueKey('settings-auto-start-box'),
      child: Row(
        spacing: 16,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 4,
              children: [
                Text(strings.runEmbeddedCoreOnStartup, style: label),
                Text(strings.whenDeviceActivatedOrNoRecovery, style: caption),
              ],
            ),
          ),
          SizedBox.square(
            dimension: t.controlHeight(18),
            child: t.compact
                ? Transform.scale(
                    scale: 16 / 18,
                    transformHitTests: false,
                    child: checkbox,
                  )
                : checkbox,
          ),
        ],
      ),
    );
    final busy = _loading || _saving;
    return _SettingsCard(
      key: const ValueKey('settings-core-geo-card'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          _SettingsHeading(
            title: strings.coreAndGeoSettings,
            icon: Icons.tune_rounded,
          ),
          const SizedBox(height: 16),
          if (_notice case final notice?) ...[
            notice,
            const SizedBox(height: 12),
          ],
          Opacity(opacity: busy ? .7 : 1, child: autoStart),
          const SizedBox(height: 12),
          Opacity(
            opacity: busy ? .7 : 1,
            child: _CoreGeoBox(
              key: const ValueKey('settings-geo-source-box'),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 8,
                children: [
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final title = Text(
                        strings.geoDataSources,
                        key: const ValueKey('settings-geo-source-label'),
                        style: label,
                      );
                      final select = Padding(
                        // The WebUI's label gives the select a 6 px top inset.
                        padding: const EdgeInsets.only(top: 6),
                        child: AckwrapSelect<GeoDataSource>(
                          key: ValueKey(_sourceControlRevision),
                          fieldKey: const ValueKey('settings-geo-source'),
                          label: strings.geoDataSources,
                          showLabel: false,
                          value: _pendingSource ?? value?.source,
                          items: [
                            for (final source in GeoDataSource.values)
                              DropdownMenuItem(
                                value: source,
                                child: Text(source.label),
                              ),
                          ],
                          onChanged: _canEdit ? _switchSource : null,
                        ),
                      );
                      final scale = MediaQuery.textScalerOf(context);
                      final inline =
                          MediaQuery.sizeOf(context).width >= 640 &&
                          constraints.maxWidth >= scale.scale(252);
                      return Flex(
                        direction: inline ? Axis.horizontal : Axis.vertical,
                        mainAxisAlignment: inline
                            ? MainAxisAlignment.spaceBetween
                            : MainAxisAlignment.start,
                        crossAxisAlignment: inline
                            ? CrossAxisAlignment.center
                            : CrossAxisAlignment.stretch,
                        spacing: inline ? 16 : 12,
                        children: [
                          Flexible(flex: inline ? 1 : 0, child: title),
                          SizedBox(
                            width: inline
                                ? math.min(
                                    208,
                                    constraints.maxWidth - 16 - scale.scale(86),
                                  )
                                : null,
                            child: select,
                          ),
                        ],
                      );
                    },
                  ),
                  Text(
                    strings.missingCategoryAutomaticallyReturnsSagernetToggles,
                    key: const ValueKey('settings-geo-source-help'),
                    style: caption,
                  ),
                  if (_pendingSource != null)
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        _preparingGeo
                            ? strings.downloadingAndValidatingGeoDataWait
                            : strings.checkingGeoDataSource,
                        key: const ValueKey('settings-geo-source-progress'),
                        style: caption.copyWith(color: t.accent),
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

class _CoreGeoBox extends StatelessWidget {
  const _CoreGeoBox({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    return Container(
      decoration: BoxDecoration(
        color: t.base,
        border: Border.all(color: t.border),
        borderRadius: BorderRadius.circular(t.radiusLarge),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: child,
    );
  }
}
