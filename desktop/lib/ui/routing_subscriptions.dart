part of 'routing_page.dart';

class _RoutingSubscriptionsSection extends StatefulWidget {
  const _RoutingSubscriptionsSection({
    super.key,
    required this.api,
    required this.refreshRevision,
    required this.events,
    required this.onRulesChanged,
  });

  final RoutingApi api;
  final int refreshRevision;
  final Stream<RealtimeEvent>? events;
  final VoidCallback onRulesChanged;

  @override
  State<_RoutingSubscriptionsSection> createState() =>
      _RoutingSubscriptionsSectionState();
}

class _RoutingSubscriptionsSectionState
    extends State<_RoutingSubscriptionsSection> {
  static List<AckwrapTableColumn> get _columns => [
    (strings.nameAddress, 248),
    (strings.setOfRulesTag, 169),
    (strings.formatDownload, 107),
    (strings.autosync, 132),
    (strings.status, 77),
    (strings.operation, 108),
  ];
  final _dialogs = SourceDialogScope();
  final _expected = <int, (int?, String)>{};
  List<DesktopRouteSubscription>? _items;
  StreamSubscription<RealtimeEvent>? _events;
  Timer? _poll, _eventRefresh;
  bool _reading = false, _readQueued = false, _writing = false;
  bool _formats = false, _delayed = false;
  int _idleReads = 0, _writeRevision = 0;
  String? _readError;

  bool get _canWrite => _items != null && _readError == null && !_writing;
  bool _syncing(DesktopRouteSubscription item) =>
      item.syncing || _expected.containsKey(item.id);

  @override
  void initState() {
    super.initState();
    _listen();
    _requestRead();
  }

  @override
  void didUpdateWidget(_RoutingSubscriptionsSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.events != widget.events) _listen();
    if (oldWidget.refreshRevision != widget.refreshRevision) _requestRead();
  }

  @override
  void dispose() {
    unawaited(_events?.cancel());
    _eventRefresh?.cancel();
    _poll?.cancel();
    _dialogs.dispose();
    super.dispose();
  }

  void _listen() {
    unawaited(_events?.cancel());
    _events = widget.events?.listen((event) {
      if (event.type == 'route_rule_subscription.sync' ||
          event.type == 'route_rule_subscription.sync_all' ||
          event.type == 'local.realtime.connected') {
        // Only the event kind crosses the session boundary. Fetch current
        // metadata rather than showing raw event errors or trusting stale data.
        _eventRefresh ??= Timer(const Duration(milliseconds: 200), () {
          _eventRefresh = null;
          _requestRead();
        });
      }
    });
  }

  void _requestRead() {
    _readQueued = true;
    _flushRead();
  }

  void _flushRead() {
    if (!mounted || !_readQueued || _reading || _writing) return;
    _readQueued = false;
    _poll?.cancel();
    setState(() => _reading = true);
    unawaited(_load());
  }

  Future<void> _load() async {
    final revision = _writeRevision;
    List<DesktopRouteSubscription>? items;
    String? error;
    try {
      items = await widget.api.listRuleSubscriptions();
    } catch (failure) {
      error = _ruleSubscriptionError(
        failure,
        strings.readRuleSubscriptionsFailed,
      );
    }
    if (!mounted) return;
    setState(() {
      _reading = false;
      if (_writing || revision != _writeRevision) {
        _readQueued = true;
        return;
      }
      _readError = error;
      if (items != null) {
        _items = items;
        _observeSync(items);
      }
    });
    if (_readQueued) {
      _flushRead();
    } else if (error == null && (_items?.any(_syncing) ?? false)) {
      // Fallback for disconnected WebSockets and the queueing gap before the
      // server claims the next subscription in a batch.
      _poll = Timer(const Duration(seconds: 2), _requestRead);
    }
  }

  void _observeSync(List<DesktopRouteSubscription> items) {
    if (_expected.isEmpty) return;
    final byId = {for (final item in items) item.id: item};
    _expected.removeWhere((id, baseline) {
      final item = byId[id];
      return item == null ||
          ((item.syncStatus == 'updated' || item.syncStatus == 'failed') &&
              (item.updatedAt, item.syncStatus) != baseline);
    });
    if (_expected.isEmpty) return;
    if (items.any((item) => item.syncing)) {
      _idleReads = 0;
    } else if (++_idleReads >= 4) {
      _expected.clear();
      _delayed = true;
    }
  }

  void _watchSync(Iterable<DesktopRouteSubscription> items) {
    if (!mounted) return;
    for (final item in items) {
      _expected[item.id] = (item.updatedAt, item.syncStatus);
    }
    _idleReads = 0;
    _delayed = false;
  }

  Future<T> _write<T>(Future<T> Function() action) async {
    if (!mounted || !_canWrite) {
      throw const RuleSubscriptionChanged();
    }
    setState(() {
      _writing = true;
      _writeRevision++;
    });
    try {
      return await action();
    } finally {
      if (mounted) {
        setState(() => _writing = false);
        // A timeout or transport failure doesn't tell us if the write landed.
        // Read back instead of automatically sending it again.
        _requestRead();
      }
    }
  }

  void _toast(String text, {bool error = false}) {
    if (!mounted) return;
    AckwrapToastHost.show(
      context,
      text,
      kind: error ? AckwrapToastKind.error : AckwrapToastKind.success,
    );
  }

  Future<void> _act(
    Future<void> Function() action,
    String success,
    String failure,
  ) async {
    try {
      await _write(action);
      _toast(success);
    } catch (error) {
      _toast(_ruleSubscriptionError(error, failure), error: true);
    }
  }

  Future<void> _edit([DesktopRouteSubscription? item]) async {
    if (!_canWrite || (item != null && !item.canEdit)) return;
    final api = widget.api;
    final result = await _dialogs.show<_SubscriptionSaved>(
      context,
      (_) => _RuleSubscriptionEditor(
        existing: item,
        onSave: (draft) => _write(() async {
          final saved = item == null
              ? await api.createRuleSubscription(draft)
              : await api.updateRuleSubscription(item, draft);
          _watchSync([saved]);
          return saved;
        }),
      ),
      dismissible: true,
    );
    if (!mounted || result == null) return;
    _toast(
      item == null
          ? strings.ruleSubscriptionAdded
          : strings.ruleSubscriptionsUpdated,
    );
    if (result.reference case final action?) {
      await _reference(result.item, action, subscriptionAlreadySaved: true);
    }
  }

  Future<void> _manage(DesktopRouteSubscription item) async {
    if (!_canWrite) return;
    final result = await _dialogs.show<_SubscriptionCommand>(
      context,
      (_) => _RuleSubscriptionActions(item: item, syncing: _syncing(item)),
      dismissible: true,
    );
    if (!mounted || result == null) return;
    final api = widget.api;
    switch (result) {
      case _SubscriptionEdit():
        await _edit(item);
      case _SubscriptionDelete():
        final confirm = await _dialogs.show<bool>(
          context,
          (_) => _DeleteRuleSubscription(item: item),
          dismissible: true,
        );
        if (mounted && confirm == true) {
          await _act(
            () => api.deleteRuleSubscription(item),
            strings.ruleSubscriptionDeleted,
            strings.ruleSubscriptionDeleteUnconfirmed,
          );
        }
      case _SubscriptionSync():
        final current = _items?.where((row) => row.id == item.id).firstOrNull;
        if (current == null || _syncing(current)) return;
        await _act(
          () async {
            await api.syncRuleSubscription(current);
            _watchSync([current]);
          },
          strings.updateInitiated(item.name.toString()),
          strings.subscriptionSyncStartUnconfirmed,
        );
      case _SubscriptionToggle():
        await _act(
          () async {
            final saved = await api.toggleRuleSubscription(item);
            _watchSync([saved]);
          },
          item.enabled
              ? strings.ruleSubscriptionDisabled
              : strings.ruleSubscriptionEnabled,
          strings.subscriptionStatusUpdateUnconfirmed,
        );
      case _SubscriptionPreview():
        await _dialogs.show<void>(
          context,
          (_) => _RuleSubscriptionContent(
            item: item,
            read: () => api.previewRuleSubscription(item),
          ),
          dismissible: true,
        );
      case _SubscriptionReference(:final action):
        await _reference(item, action);
    }
  }

  Future<void> _syncAll() async {
    final items = _items;
    if (!_canWrite || items == null || items.isEmpty || items.any(_syncing)) {
      return;
    }
    await _act(
      () async {
        await widget.api.syncAllRuleSubscriptions();
        _watchSync(items);
      },
      strings.ruleSubscriptionsHaveBeenFullyUpdated,
      strings.couldNotConfirmThatBatchSynchronization,
    );
  }

  Future<void> _reference(
    DesktopRouteSubscription item,
    RuleReferenceAction action, {
    bool subscriptionAlreadySaved = false,
  }) async {
    final api = widget.api;
    Future<void> save({
      RuleReferenceStrategy? strategy,
      RuleReferenceOptions? options,
    }) async {
      try {
        await _write(
          () => api.createRuleSubscriptionReference(
            item,
            action,
            strategy: strategy,
            options: options,
          ),
        );
      } finally {
        if (mounted) widget.onRulesChanged();
      }
    }

    if (action == RuleReferenceAction.proxy) {
      final saved = await _dialogs.show<bool>(
        context,
        (_) => _RuleStrategyDialog.forNewRule(
          name: item.name,
          load: api.loadRuleReferenceOptions,
          onSave: (strategy, options) =>
              save(strategy: strategy, options: options),
          pick: (selected, onChanged) => _dialogs.show<void>(
            context,
            (_) => SourceGroupPicker(
              options: api.referenceNodes,
              selected: selected,
              onChanged: onChanged,
            ),
            nested: true,
            dismissible: true,
          ),
        ),
        dismissible: true,
      );
      if (saved == true) {
        _toast(
          widget.api.savedMessage(strings.quotingRulesAndProxyStrategiesHave),
        );
      }
      return;
    }
    try {
      await save();
      _toast(widget.api.savedMessage(strings.quotedRulesHaveBeenCreatedAnd));
    } catch (error) {
      final text = _ruleSubscriptionError(
        error,
        strings.referenceRuleCreationUnconfirmed,
      );
      _toast(
        subscriptionAlreadySaved
            ? strings.subscriptionSaved(text.toString())
            : text,
        error: true,
      );
    }
  }

  List<Widget> _cells(BuildContext context, DesktopRouteSubscription item) {
    final t = AckwrapTokens.of(context);
    final type = Theme.of(context).textTheme;
    final body = type.bodySmall?.copyWith(height: 4 / 3);
    final hint = body?.copyWith(color: t.tertiary);
    final narrow = MediaQuery.sizeOf(context).width < 640;
    Widget pair(Widget primary, Widget detail) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 4,
      children: [primary, detail],
    );
    return [
      pair(
        AckwrapTableText(item.name, strong: true),
        Text(strings.addressHidden, style: hint),
      ),
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: t.glass ? t.panelInset(context, strong: true) : t.buttonFill,
            borderRadius: BorderRadius.circular(t.radiusSmall),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Text(
              item.tag,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: body?.copyWith(fontFamily: 'monospace'),
            ),
          ),
        ),
      ),
      pair(
        Text(item.format),
        Text(switch (item.useProxy) {
          true => strings.proxyDownload,
          false => strings.directDownloads,
          null => '—',
        }, style: hint),
      ),
      Text(switch (item.syncMode) {
        'off' => strings.scheduleOff,
        'daily' => strings.daily(item.syncTime.toString()),
        'weekly' when item.syncDay != null => strings.perWeek(
          item.syncDay.toString(),
          item.syncTime.toString(),
        ),
        'monthly' when item.syncDay != null => strings.daysPerMonth(
          item.syncDay.toString(),
          item.syncTime.toString(),
        ),
        _ => '—',
      }),
      pair(
        Text(
          item.enabled ? strings.enable : strings.disable,
          style: body?.copyWith(color: item.enabled ? t.success : t.tertiary),
        ),
        Text(
          _ruleSubscriptionSyncLabel(
            item,
            waiting: _expected.containsKey(item.id),
          ),
          style: body?.copyWith(
            color: _syncing(item)
                ? t.accent
                : item.syncStatus == 'failed'
                ? t.error
                : t.secondary,
          ),
        ),
      ),
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: t.controlHeight(narrow ? 32 : 28),
          ),
          child: AckwrapActionButton(
            key: ValueKey('rule-subscription-manage:${item.id}'),
            label: strings.management,
            icon: Icons.tune_rounded,
            size: AckwrapButtonSize.row,
            onPressed: _canWrite ? () => _manage(item) : null,
          ),
        ),
      ),
    ];
  }

  String _downloadText(DesktopRouteSubscription item) =>
      switch (item.useProxy) {
        true => strings.proxyDownload,
        false => strings.directDownloads,
        null => '—',
      };

  String _scheduleText(DesktopRouteSubscription item) =>
      switch (item.syncMode) {
        'off' => strings.scheduleOff,
        'daily' => strings.daily(item.syncTime.toString()),
        'weekly' when item.syncDay != null => strings.perWeek(
          item.syncDay.toString(),
          item.syncTime.toString(),
        ),
        'monthly' when item.syncDay != null => strings.daysPerMonth(
          item.syncDay.toString(),
          item.syncTime.toString(),
        ),
        _ => '—',
      };

  Widget _mobileTable(
    BuildContext context,
    List<DesktopRouteSubscription> items,
  ) {
    final t = AckwrapTokens.of(context);
    return AckwrapMobileTable(
      rowCount: items.length,
      rowKey: (index) => ValueKey(items[index].id),
      empty: _RoutingEmptyRow(strings.noRulesForSubscriptions),
      columns: [
        AckwrapMobileColumn(strings.name, horizontalPadding: 8),
        AckwrapMobileColumn(
          strings.status,
          width: 64,
          align: TextAlign.center,
          cellAlignment: Alignment.center,
        ),
        AckwrapMobileColumn(
          strings.operation,
          width: 60,
          align: TextAlign.center,
          cellAlignment: Alignment.center,
        ),
      ],
      cells: (context, index, scope) {
        final item = items[index];
        final scheduleText = _scheduleText(item);
        return [
          AckwrapMobileTitleCell(
            title: item.name,
            dimmed: !item.enabled,
            badge: AckwrapMobilePill(item.format),
            subtitle: '${item.tag} · $scheduleText',
          ),
          Column(
            mainAxisSize: MainAxisSize.min,
            spacing: 1.5,
            children: [
              Text(
                item.enabled ? strings.enable : strings.disable,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  height: 1.2,
                  color: item.enabled ? t.success : t.tertiary,
                ),
              ),
              Text(
                _ruleSubscriptionSyncLabel(
                  item,
                  waiting: _expected.containsKey(item.id),
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 10,
                  height: 1.2,
                  color: _syncing(item)
                      ? t.accent
                      : item.syncStatus == 'failed'
                      ? t.error
                      : t.secondary,
                ),
              ),
            ],
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Flexible(
                child: AckwrapMobileIconBtn(
                  key: ValueKey('rule-subscription-manage:${item.id}'),
                  icon: Icons.tune_rounded,
                  label: strings.management,
                  width: 26,
                  onPressed: _canWrite ? () => _manage(item) : null,
                ),
              ),
              Flexible(
                child: AckwrapMobileChevron(
                  expanded: scope.expanded,
                  onTap: scope.toggleExpanded,
                  label: strings.details,
                  width: 26,
                ),
              ),
            ],
          ),
        ];
      },
      expandedBuilder: (context, index) {
        final item = items[index];
        return AckwrapMobileDetailDrawer(
          items: [
            AckwrapMobileDetailItem(
              'Tag',
              Text(item.tag, style: const TextStyle(fontFamily: 'Consolas')),
            ),
            AckwrapMobileDetailItem(strings.format, Text(item.format)),
            AckwrapMobileDetailItem(
              strings.download,
              Text(_downloadText(item)),
            ),
            AckwrapMobileDetailItem(
              strings.synchronizationCycle,
              Text(_scheduleText(item)),
            ),
          ],
          actions: [
            AckwrapActionButton(
              label: strings.management,
              icon: Icons.tune_rounded,
              size: AckwrapButtonSize.row,
              onPressed: _canWrite ? () => _manage(item) : null,
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final mobile =
        AckwrapTokens.of(context).mobile ||
        SystemVpnScope.maybeOf(context) != null;
    final theme = Theme.of(context);
    final hint = theme.textTheme.bodySmall?.copyWith(color: t.secondary);
    final items = _items ?? const <DesktopRouteSubscription>[];
    return _RoutingSection(
      key: const ValueKey('routing-subscriptions-section'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _RoutingActionBar(
            title: Row(
              spacing: 8,
              children: [
                const Icon(Icons.cloud_outlined, size: 17),
                Flexible(
                  child: Text(
                    strings.ruleSubscriptions,
                    style: theme.textTheme.titleSmall,
                  ),
                ),
              ],
            ),
            menuLabel: strings.ruleSubscription2,
            compactWidth: SystemVpnScope.maybeOf(context) != null ? 540 : 310,
            actions: [
              (strings.newSubscription, Icons.add, _canWrite ? _edit : null),
              (
                strings.synchronizeAll,
                Icons.refresh,
                _canWrite && items.isNotEmpty && !items.any(_syncing)
                    ? _syncAll
                    : null,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Semantics(
              expanded: _formats,
              child: TextButton(
                style:
                    ackwrapButtonStyle(
                      context,
                      variant: AckwrapButtonVariant.ghost,
                    ).copyWith(
                      padding: const WidgetStatePropertyAll(EdgeInsets.zero),
                      minimumSize: WidgetStatePropertyAll(
                        Size(0, t.controlHeight(16)),
                      ),
                    ),
                onPressed: () => setState(() => _formats = !_formats),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      _formats ? Icons.arrow_drop_down : Icons.arrow_right,
                      size: 14,
                      color: t.secondary,
                    ),
                    Text(
                      strings.supportedFormat,
                      style: hint?.copyWith(height: 4 / 3),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (_formats) ...[
            const SizedBox(height: 8),
            Text(
              strings.supportsSingBoxBinarySourceAnd,
              style: hint?.copyWith(height: 5 / 3),
            ),
          ],
          if (_reading && _items == null) ...[
            const SizedBox(height: 16),
            LinearProgressIndicator(
              semanticsLabel: strings.readingRuleSubscriptions,
            ),
          ],
          if (_readError case final error?) ...[
            const SizedBox(height: 10),
            AckwrapNotice(
              message: error,
              isError: true,
              actionLabel: strings.refreshStatus,
              onAction: _reading ? null : _requestRead,
            ),
          ] else if (_delayed) ...[
            const SizedBox(height: 10),
            AckwrapNotice(
              message: strings.newSyncResultUnavailable,
              actionLabel: strings.refreshStatus,
              onAction: _reading
                  ? null
                  : () {
                      setState(() => _delayed = false);
                      _requestRead();
                    },
            ),
          ],
          SizedBox(height: mobile ? 10 : 16),
          if (_items != null)
            (mobile || MediaQuery.sizeOf(context).width < 640)
                ? _mobileTable(context, items)
                : AckwrapTable(
                    columns: _columns,
                    minimumWidth: 840,
                    cardViewportWidth: 640,
                    rowCount: items.length,
                    rowKey: (index) => ValueKey(items[index].id),
                    shrinkWrap: true,
                    cellInset: 12,
                    empty: _RoutingEmptyRow(strings.noRulesForSubscriptions),
                    cells: (context, index) => _cells(context, items[index]),
                    compactRow: (context, index) {
                      final item = items[index];
                      final cells = _cells(context, item);
                      return AckwrapTableCard(
                        key: ValueKey(item.id),
                        fields: [
                          cells.first,
                          AckwrapFormColumns(
                            columns: 2,
                            minColumnWidth: 102,
                            minViewportWidth: 0,
                            columnGap: 16,
                            children: [
                              for (var i = 1; i < _columns.length - 1; i++)
                                AckwrapTableField(_columns[i].$1, cells[i]),
                            ],
                          ),
                        ],
                        actions: [cells.last],
                      );
                    },
                  ),
        ],
      ),
    );
  }
}

String _ruleSubscriptionSyncLabel(
  DesktopRouteSubscription item, {
  bool waiting = false,
}) => switch (item.syncStatus) {
  'syncing' => strings.syncing((item.syncProgress.round()).toString()),
  _ when waiting => strings.waitingForSync,
  'updated' => strings.updated2,
  'failed' => strings.syncFailed,
  _ => strings.toSync,
};

String _ruleSubscriptionError(Object error, String fallback) => switch (error) {
  RuleSubscriptionChanged() => strings.subscriptionToRulesHasChangedOr,
  RuleSubscriptionReferenceExists() => strings.quotingRulesAlreadyExist,
  ApiException(statusCode: 401 || 403) =>
    strings.accessDeniedCheckTotokenOrPermissions,
  ApiException(statusCode: 404) => strings.subscriptionOrInterfaceHasNotBeen,
  ApiException(statusCode: 409) => strings.nameOrRuleSetChangeName,
  _ => fallback,
};

bool _subscriptionWriteUncertain(Object error) =>
    error is ApiException &&
    (error.statusCode == null || error.statusCode! >= 500);
