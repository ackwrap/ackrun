part of 'routing_page.dart';

class _RoutingGeoSection extends StatefulWidget {
  const _RoutingGeoSection({
    super.key,
    required this.api,
    required this.refreshRevision,
    required this.events,
  });

  final RoutingApi api;
  final int refreshRevision;
  final Stream<RealtimeEvent>? events;

  @override
  State<_RoutingGeoSection> createState() => _RoutingGeoSectionState();
}

class _RoutingGeoSectionState extends State<_RoutingGeoSection> {
  final _dialogs = SourceDialogScope();
  final _pending = <int, (int, String)>{};
  final _progress = <int, double>{};
  List<DesktopGeoAsset>? _assets;
  StreamSubscription<RealtimeEvent>? _events;
  Timer? _timer;
  int _writeRevision = 0, _idleReads = 0;
  bool _expanded = false, _reading = false, _writing = false, _queued = false;
  bool _delayed = false;
  String? _error;

  List<DesktopGeoAsset> get _items => _assets ?? const [];
  bool get _syncing =>
      _pending.isNotEmpty || _items.any((item) => item.syncStatus == 'syncing');
  bool get _canWrite => _assets != null && !_writing && _error == null;
  bool get _canSync => _canWrite && !_syncing && !_delayed;

  @override
  void initState() {
    super.initState();
    _listen();
    _requestRead();
  }

  @override
  void didUpdateWidget(_RoutingGeoSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.events != widget.events) _listen();
    if (oldWidget.refreshRevision != widget.refreshRevision) _requestRead();
  }

  @override
  void dispose() {
    _timer?.cancel();
    unawaited(_events?.cancel());
    _dialogs.dispose();
    super.dispose();
  }

  void _listen() {
    unawaited(_events?.cancel());
    _events = widget.events?.listen((event) {
      if (event.geoSync case (:final id, :final status, :final progress)) {
        if (!_items.any((item) => item.id == id)) return;
        if (status == 'syncing') {
          final first = !_progress.containsKey(id);
          if (_progress[id] != progress) {
            setState(() => _progress[id] = progress);
          }
          if (first) _requestRead();
        } else {
          _progress.remove(id);
          _requestRead();
        }
      } else if (event.type == 'geo.sync_all' ||
          event.type == 'local.realtime.connected') {
        _requestRead();
        if (event.geoSyncFailures case final count? when count > 0) {
          _toast(
            strings.geoDatabaseUpdateCompletedFailed(count.toString()),
            error: true,
          );
        }
      }
    });
  }

  void _requestRead() {
    _queued = true;
    if (_reading || _writing) return;
    _timer?.cancel();
    _queued = false;
    setState(() => _reading = true);
    unawaited(_load(_writeRevision));
  }

  Future<void> _load(int revision) async {
    List<DesktopGeoAsset>? assets;
    String? error;
    try {
      assets = await widget.api.listGeoAssets();
    } catch (failure) {
      error = _geoError(failure, strings.readGeoDatabaseStatusFailed);
    }
    if (!mounted) return;
    setState(() {
      _reading = false;
      if (revision != _writeRevision || _writing) {
        _queued = true;
      } else {
        _error = error;
        if (assets != null) _acceptAssets(assets);
      }
    });
    if (_queued) {
      _requestRead();
    } else {
      _scheduleRead();
    }
  }

  void _acceptAssets(List<DesktopGeoAsset> assets) {
    _assets = assets;
    final byId = {for (final row in assets) row.id: row};
    _pending.removeWhere((id, baseline) {
      final current = byId[id];
      return current == null ||
          (const {'updated', 'failed'}.contains(current.syncStatus) &&
              (current.updatedAt, current.syncStatus) != baseline);
    });
    if (_pending.isEmpty || assets.any((row) => row.syncStatus == 'syncing')) {
      _idleReads = 0;
    } else if (++_idleReads >= 5) {
      _pending.clear();
      _delayed = true;
    }
    _progress.removeWhere(
      (id, _) => byId[id]?.syncStatus != 'syncing' && !_pending.containsKey(id),
    );
  }

  void _scheduleRead() {
    _timer?.cancel();
    if (_syncing && _error == null) {
      _timer = Timer(const Duration(seconds: 2), _requestRead);
    }
  }

  void _watch(Iterable<DesktopGeoAsset> assets) {
    for (final row in assets) {
      _pending[row.id] = (row.updatedAt, row.syncStatus);
      _progress.remove(row.id);
    }
    _idleReads = 0;
    _delayed = false;
  }

  void _toast(String message, {bool error = false}) {
    AckwrapToastHost.show(
      context,
      message,
      kind: error ? AckwrapToastKind.error : AckwrapToastKind.success,
    );
  }

  Future<void> _sync([DesktopGeoAsset? item]) async {
    if (!_canSync || _items.isEmpty) return;
    final targets = item == null ? _items : [item];
    setState(() {
      _writing = true;
      _writeRevision++;
      _watch(targets);
    });
    try {
      await widget.api.syncGeoAssets(id: item?.id);
      if (mounted) _toast(strings.geoDatabaseHasBeenUpdated);
    } catch (error) {
      if (!mounted) return;
      for (final target in targets) {
        _pending.remove(target.id);
      }
      _toast(
        _geoError(error, strings.couldNotConfirmThatUpdateHas),
        error: true,
      );
    } finally {
      if (mounted) {
        setState(() => _writing = false);
        _requestRead();
      }
    }
  }

  Future<void> _edit(DesktopGeoAsset asset) async {
    if (!_canWrite || asset.schedule == null) return;
    final saved = await _dialogs.show<bool>(
      context,
      (_) => _GeoScheduleDialog(
        asset: asset,
        save: (draft) => _saveSchedule(asset, draft),
      ),
      dismissible: true,
    );
    if (mounted && saved == true) {
      _toast(strings.autoupdateSettingsSaved(asset.name.toString()));
    }
  }

  Future<String?> _saveSchedule(
    DesktopGeoAsset original,
    GeoUpdateSchedule draft,
  ) async {
    final latest = _items.where((row) => row.id == original.id).firstOrNull;
    if (!_canWrite ||
        latest?.schedule != original.schedule ||
        latest?.source != original.source) {
      return strings.databaseSettingsHaveBeenChangedClose;
    }
    if (original.schedule == draft) return null;
    setState(() {
      _writing = true;
      _writeRevision++;
    });
    var confirmed = false;
    try {
      final saved = await widget.api.saveGeoUpdateSchedule(original.id, draft);
      if (!mounted) return strings.connectionsHaveBeenSwitched;
      if (original.schedule?.useProxy != draft.useProxy) _watch([saved]);
      final assets = await widget.api.listGeoAssets();
      if (!mounted) return strings.connectionsHaveBeenSwitched;
      setState(() {
        _error = null;
        _acceptAssets(assets);
      });
      confirmed = true;
      return assets.any((row) => row.id == original.id && row.schedule == draft)
          ? null
          : strings.readsSettingsDifferentlyFromSubmissionClose;
    } catch (error) {
      return _geoError(error, strings.unableToConfirmGeoAutoupdateSettings);
    } finally {
      if (mounted) {
        setState(() => _writing = false);
        if (!confirmed || _queued) {
          _requestRead();
        } else {
          _scheduleRead();
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).textTheme, t = AckwrapTokens.of(context);
    final available = _items.where((item) => item.available).length;
    final failed = _items.where((item) => item.syncStatus == 'failed').length;
    final active = _items
        .where((item) => item.syncStatus == 'syncing')
        .firstOrNull;
    final progress = _progress[active?.id]?.round();
    final status = switch ((_error, _assets, _syncing, failed)) {
      (final String _, _, _, _) => strings.notAvailable3,
      (_, null, _, _) => strings.reading5,
      (_, _, true, _) =>
        progress == null
            ? strings.updating
            : strings.updateing(progress.toString()),
      (_, _, _, > 0) => strings.updatesFailed(failed.toString()),
      _ => strings.available(available.toString(), _items.length.toString()),
    };
    return _RoutingSection(
      key: const ValueKey('routing-geo-section'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            expanded: _expanded,
            child: TextButton(
              key: const ValueKey('routing-geo-disclosure'),
              style:
                  ackwrapButtonStyle(
                    context,
                    variant: AckwrapButtonVariant.ghost,
                  ).copyWith(
                    minimumSize: WidgetStatePropertyAll(
                      Size(0, t.controlHeight(20)),
                    ),
                    padding: const WidgetStatePropertyAll(EdgeInsets.zero),
                  ),
              onPressed: () => setState(() => _expanded = !_expanded),
              child: Row(
                spacing: 8,
                children: [
                  Icon(Icons.storage_outlined, size: 17, color: t.text),
                  Expanded(
                    child: Text(strings.geoDatabase2, style: theme.titleSmall),
                  ),
                  Text(
                    status,
                    style: theme.bodySmall?.copyWith(
                      color: _error != null || (failed > 0 && !_syncing)
                          ? t.error
                          : t.secondary,
                    ),
                  ),
                  Icon(
                    _expanded
                        ? Icons.keyboard_arrow_up
                        : Icons.keyboard_arrow_down,
                    size: 16,
                    color: t.secondary,
                  ),
                ],
              ),
            ),
          ),
          Visibility(
            visible: _expanded,
            maintainState: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: 16),
                _RoutingActionBar(
                  title: Text(
                    strings.updateAndQuery,
                    style: theme.bodyMedium?.copyWith(color: t.secondary),
                  ),
                  menuLabel: strings.databaseOperations,
                  compactWidth: 192,
                  actions: [
                    (
                      _syncing ? status : strings.updateAll,
                      Icons.refresh,
                      _canSync && _items.isNotEmpty ? _sync : null,
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                if (_error != null || _delayed) ...[
                  AckwrapNotice(
                    message: _error ?? strings.resultsOfNewUpdateNotYet,
                    isError: _error != null,
                    actionLabel: strings.refreshStatus,
                    onAction: _reading
                        ? null
                        : () {
                            setState(() => _delayed = false);
                            _requestRead();
                          },
                  ),
                  const SizedBox(height: 12),
                ],
                AckwrapFormColumns(
                  columns: 2,
                  minViewportWidth: 1024,
                  minColumnWidth: 300,
                  children: [
                    for (final item in _items)
                      _GeoAssetCard(
                        key: ValueKey('geo-asset:${item.id}'),
                        asset: item,
                        progress: item.syncStatus == 'syncing'
                            ? _progress[item.id]
                            : null,
                        pending: _pending.containsKey(item.id),
                        onUpdate: _canSync ? () => _sync(item) : null,
                        onSchedule: _canWrite && item.schedule != null
                            ? () => _edit(item)
                            : null,
                        query: _GeoQueryFields(
                          asset: item,
                          api: widget.api,
                          dialogs: _dialogs,
                          enabled: _error == null && item.available,
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _GeoAssetCard extends StatefulWidget {
  const _GeoAssetCard({
    super.key,
    required this.asset,
    required this.progress,
    required this.pending,
    required this.query,
    this.onUpdate,
    this.onSchedule,
  });
  final DesktopGeoAsset asset;
  final double? progress;
  final bool pending;
  final Widget query;
  final VoidCallback? onUpdate, onSchedule;

  @override
  State<_GeoAssetCard> createState() => _GeoAssetCardState();
}

class _GeoAssetCardState extends State<_GeoAssetCard> {
  bool _details = false;

  @override
  Widget build(BuildContext context) {
    final asset = widget.asset;
    final progress = widget.progress;
    final syncing = asset.syncStatus == 'syncing';
    final failed = asset.syncStatus == 'failed';
    final theme = Theme.of(context).textTheme;
    final t = AckwrapTokens.of(context);
    final status = syncing
        ? strings.updated(
            (progress == null ? '' : ' ${progress.round()}%').toString(),
          )
        : widget.pending
        ? strings.waitingForUpdate
        : failed
        ? strings.updateFailed
        : asset.available
        ? strings.updated2
        : strings.uncached;
    return _GeoBox(
      padding: 17,
      progress: syncing
          ? LinearProgressIndicator(
              value: progress == null ? null : progress.clamp(0, 100) / 100,
              minHeight: 3,
              semanticsLabel: strings.updateProgress(asset.name.toString()),
            )
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          _RoutingActionBar(
            title: Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(asset.name, style: theme.titleSmall),
                _GeoPill(asset.format),
                Text(
                  asset.source,
                  style: theme.labelSmall?.copyWith(color: t.secondary),
                ),
                Text(
                  status,
                  style: theme.labelSmall?.copyWith(
                    color: syncing
                        ? t.accent
                        : failed
                        ? t.error
                        : t.tertiary,
                  ),
                ),
              ],
            ),
            menuLabel: strings.operation2(asset.name.toString()),
            compactWidth: 414,
            actions: [
              (
                syncing && progress != null
                    ? '${progress.round()}%'
                    : strings.update,
                Icons.refresh,
                widget.onUpdate,
              ),
              (strings.autoupdate, Icons.schedule, widget.onSchedule),
            ],
          ),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Semantics(
              expanded: _details,
              child: TextButton(
                style:
                    ackwrapButtonStyle(
                      context,
                      variant: AckwrapButtonVariant.ghost,
                    ).copyWith(
                      minimumSize: WidgetStatePropertyAll(
                        Size(0, t.controlHeight(16)),
                      ),
                      padding: const WidgetStatePropertyAll(EdgeInsets.zero),
                    ),
                onPressed: () => setState(() => _details = !_details),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      _details ? Icons.arrow_drop_down : Icons.arrow_right,
                      size: 14,
                    ),
                    Text(strings.dataDescription),
                  ],
                ),
              ),
            ),
          ),
          if (_details)
            Text(
              asset.source == 'Loyalsoldier' && asset.type == 'GeoSite'
                  ? strings.geositeClassificationConvertedFromDatDatabase
                  : strings.classificationStreamsUseSrssAvailableUpstream,
              style: theme.bodySmall?.copyWith(color: t.secondary),
            ),
          if (failed && !widget.pending)
            Text(
              asset.available
                  ? strings.failedToUpdateCheckNetworkOr
                  : strings.failedToUpdateCheckNetworkOr2,
              style: theme.bodySmall?.copyWith(color: t.error),
            ),
          if (asset.type == 'GeoIP' || asset.type == 'GeoSite') ...[
            const Divider(height: 1),
            widget.query,
          ],
        ],
      ),
    );
  }
}

String _geoError(Object error, String message) => switch (error) {
  ApiException(statusCode: 401 || 403) =>
    strings.accessDeniedCheckTotokenOrPermissions,
  ApiException(statusCode: 404) => strings.databaseOrInterfaceNotFoundOn,
  _ => message,
};

class _GeoBox extends StatelessWidget {
  const _GeoBox({required this.child, this.padding = 13.0, this.progress});
  final Widget? progress;
  final Widget child;
  final double padding;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: t.glass ? t.panelInset(context) : t.base,
        border: Border.all(color: t.border),
        borderRadius: BorderRadius.circular(t.radiusLarge),
      ),
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          Padding(padding: EdgeInsets.all(padding), child: child),
          if (progress case final bar?)
            Positioned(left: padding, right: padding, bottom: 6, child: bar),
        ],
      ),
    );
  }
}

class _GeoPill extends StatelessWidget {
  const _GeoPill(this.label);
  final String label;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: t.glass ? t.panelInset(context, strong: true) : t.buttonFill,
        shape: const StadiumBorder(),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        child: Text(
          label,
          style: Theme.of(context).textTheme.labelSmall
              ?.copyWith(color: t.secondary),
        ),
      ),
    );
  }
}
