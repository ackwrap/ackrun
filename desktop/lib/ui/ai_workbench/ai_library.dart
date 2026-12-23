part of 'ai_workbench_page.dart';

extension _Library on _AiWorkbenchPageState {
  String _modelSignature(_Row p) => jsonEncode([
    p['enabled'],
    p['protocol'],
    p['base_url'],
    p['network_exit'],
    _defaultExit,
    p['has_key'],
    p['preferred_account'],
    p['accounts'],
  ]);

  bool _noAccount(_Row p) {
    final accounts = _rows(p['accounts']);
    return (p['requires_account'] == true || accounts.isNotEmpty) &&
        !accounts.any((a) => a['enabled'] == true && !_expiredAccount(a));
  }

  // Keep discovery out of build(). Account revisions and exit choices
  // invalidate the successful or failed attempt, realtime usage updates do not.
  void _syncModelDirectories() {
    if (!mounted || !available || _importingAccounts) return;
    final now = DateTime.now();
    final ids = providers.map((p) => p['id']).toSet();
    _modelRefresh.removeWhere((id, _) => !ids.contains(id));
    for (final p in providers) {
      if (_modelFetches.length >= 2) break;
      final id = p['id'];
      if (id is! String ||
          p['enabled'] != true ||
          _modelFetches.containsKey(id) ||
          _noAccount(p) ||
          (p['has_key'] != true &&
              _rows(p['accounts']).isEmpty &&
              !_localProviderAddress(p['base_url'] as String? ?? ''))) {
        continue;
      }
      final previous = _modelRefresh[id];
      final result = _providerTests[id];
      final cooldown = result?['ok'] == false &&
              !const {'AI_MODELS_AUTH', 'AI_MODELS_LIMIT', 'AI_AUTH_EXPIRED'}
                  .contains(result?['code'])
          ? const Duration(seconds: 30)
          : const Duration(minutes: 15);
      if (previous != null &&
          previous.signature == _modelSignature(p) &&
          now.difference(previous.time) < cooldown) {
        continue;
      }
      unawaited(_testProvider(id));
    }
  }

  Future<void> _testProvider(String id) async {
    final call = widget.call;
    final provider = providers.where((p) => p['id'] == id).firstOrNull;
    if (call == null ||
        provider == null ||
        _modelFetches.containsKey(id) ||
        _noAccount(provider)) {
      return;
    }
    final signature = _modelSignature(provider);
    final token = Object();
    final exitRevision = _exitRevision;
    bool current() =>
        mounted &&
        _modelFetches[id] == token &&
        _exitRevision == exitRevision &&
        providers.any((p) => p['id'] == id && _modelSignature(p) == signature);
    _updateState(() {
      _modelFetches[id] = token;
      _modelRefresh[id] = (signature: signature, time: DateTime.now());
      _providerTests.remove(id);
    });
    try {
      final result = _Row.from(
        await call(
          ManagementRoute.postAiTestProvider,
          body: {
            'id': id,
            if (provider['enabled'] == true) 'sync_models': true,
          },
        ) as Map,
      );
      if (!current()) return;
      _updateState(() {
        _providerTests[id] = result;
        if (result['ok'] == true &&
            result['models'] is List &&
            (result['models'] as List).isNotEmpty) {
          final rows = providers;
          final match = rows.firstWhere((p) => p['id'] == id);
          match['models'] = List<String>.from(result['models']);
          _status = {
            ..._status,
            'workspace': {...(_status['workspace'] as Map), 'providers': rows},
          };
        }
      });
    } catch (e) {
      if (current()) {
        _updateState(
          () => _providerTests[id] = {
            'ok': false,
            'code': e is ApiException ? e.code : null,
            'latency_ms': 0,
          },
        );
      }
    } finally {
      if (mounted && _modelFetches[id] == token) {
        if (!current()) _modelRefresh.remove(id);
        _updateState(() => _modelFetches.remove(id));
        scheduleMicrotask(_syncModelDirectories);
      }
    }
  }

  String _modelResult(_Row result) {
    if (result['ok'] == true) {
      final count = (result['model_count'] as num? ?? 0).toInt();
      if (count == 0) return strings.aiDirectoryEmpty;
      return [
        strings.aiTestDirectoryOk(
          count,
          (result['latency_ms'] as num? ?? 0).toInt(),
        ),
        if (result['more'] == true) strings.aiDirectoryPartial,
      ].join(' · ');
    }
    return switch (result['code']) {
      'AI_ACCOUNT_UNAVAILABLE' => strings.aiAccountUnavailable,
      'AI_MODELS_AUTH' ||
      'AI_AUTH_EXPIRED' ||
      'AI_AUTH_FAILED' => strings.aiDirectoryAuth,
      'AI_MODELS_LIMIT' => strings.aiDirectoryRate,
      'AI_MODELS_FORMAT' => strings.aiDirectoryFormat,
      _ => _networkError(result['code']) ?? strings.aiDirectoryFailed,
    };
  }

  Future<void> _remove(_Row item, bool route) async {
    await _showAiDialog<bool>(
      context: context,
      builder: (context) => AdvancedEditDialog<bool>(
        actionSize: AckwrapButtonSize.field,
        title: '${strings.aiRemove} · ${item['name']}',
        label: strings.aiRemove,
        active: () => mounted,
        variant: AckwrapButtonVariant.dangerAction,
        content: (_) => Text(strings.aiRemoveHint),
        submit: () => _edit({
          'action': route ? 'delete_route' : 'delete_provider',
          'id': item['id'],
        }),
      ),
    );
  }

  Widget _library(bool route) {
    final allItems = route ? routes : providers;
    final q = route ? '' : _providerSearch.trim().toLowerCase();
    final items = q.isEmpty
        ? allItems
        : allItems.where((p) {
            final models = List<String>.from(p['models'] ?? []);
            return (p['name'] ?? '').toString().toLowerCase().contains(q) ||
                (p['protocol'] ?? '').toString().toLowerCase().contains(q) ||
                (p['base_url'] ?? '').toString().toLowerCase().contains(q) ||
                _rows(p['accounts']).any(
                  (a) => (a['name'] as String? ?? '').toLowerCase().contains(q),
                ) ||
                models.any((m) => m.toLowerCase().contains(q));
          }).toList();
    final canCreate = !route || providers.any((p) => p['enabled'] == true);
    return AdvancedToolSection(
      title: route ? strings.aiRouting : strings.aiProviders,
      description: route ? strings.aiRouteHint : strings.aiProviderHint,
      actions: [
        if (running) _stopButton(),
        if (!route)
          _aiAction(
            key: const ValueKey('ai-scan-local-services-btn'),
            label: strings.aiLocalServicesScan,
            icon: Icons.computer_rounded,
            onPressed: _busy || widget.call == null
                ? null
                : _openLocalServicesImport,
          ),
        if (!route)
          _aiAction(
            key: const ValueKey('ai-import-subscriptions-btn'),
            label: strings.aiSubImport,
            icon: Icons.badge_outlined,
            onPressed: _busy || widget.call == null
                ? null
                : _openSubscriptionImport,
          ),
        if (route)
          _aiAction(
            key: const ValueKey('ai-route-simulator-btn'),
            label: strings.aiRouteSimTitle,
            icon: Icons.science_outlined,
            onPressed: _busy || providers.isEmpty
                ? null
                : _openRouteSimulatorDialog,
          ),
        if (route)
          _aiAction(
            key: const ValueKey('ai-route-autogroup-btn'),
            label: strings.aiAutoGroup,
            icon: Icons.auto_awesome_outlined,
            onPressed: _busy || providers.length < 2
                ? null
                : _openAutoGroupDialog,
          ),
        _aiAction(
          label: route ? strings.aiRouteAdd : strings.aiProviderAdd,
          icon: Icons.add,
          variant: AckwrapButtonVariant.primary,
          onPressed: !canCreate || _busy
              ? null
              : () {
                  if (route) {
                    _openRoute();
                  } else {
                    _openProvider();
                  }
                },
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          if (!route && allItems.isNotEmpty)
            TextField(
              key: const ValueKey('ai-provider-search'),
              onChanged: (v) => _updateState(() => _providerSearch = v),
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search_rounded),
                hintText: strings.aiProviderSearch,
              ),
            ),
          if (items.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 28),
              child: Center(
                child: Text(
                  route && canCreate
                      ? strings.aiEmptyRoutes
                      : strings.aiEmptyProviders,
                ),
              ),
            ),
          for (final item in items) _libraryRow(item, route),
          if (running)
            Text(
              strings.aiActiveLock,
              style: Theme.of(context).textTheme.bodySmall,
            ),
        ],
      ),
    );
  }

  bool _routeEnabled(_Row routeItem, [Set<String>? seen]) =>
      _isRouteEnabled(routes, providers, routeItem, seen);

  Widget _libraryRow(_Row item, bool route) {
    final t = AckwrapTokens.of(context);
    final id = item['id'] as String;
    final active = id == source;
    final locked = _active(id) || _busy;
    final members = _rows(item['members']);
    final enabled = route ? _routeEnabled(item) : item['enabled'] == true;
    final referenced = route
        ? routes.any(
            (r) =>
                r['id'] != id &&
                _rows(r['members']).any((m) => m['route'] == id),
          )
        : routes.any(
            (r) => _rows(r['members']).any((m) => m['provider'] == id),
          );
    final models = List<String>.from(item['models'] ?? []);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        border: Border.all(color: active ? t.accentBorder : t.line),
        borderRadius: BorderRadius.circular(t.radiusMedium),
        color: active ? t.accentWash : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          Row(
            children: [
              Icon(
                route ? Icons.alt_route_rounded : Icons.dns_outlined,
                color: active ? t.accent : t.secondary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  item['name'],
                  style: Theme.of(context).textTheme.titleSmall,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              _tag(
                context,
                active
                    ? strings.aiActive
                    : enabled
                    ? strings.aiReady
                    : strings.aiDisabled,
                active: active,
              ),
            ],
          ),
          if (route)
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(switch (item['strategy']) {
                  'priority' => strings.aiPriority,
                  'round_robin' => strings.aiRound,
                  'weighted' => strings.aiStrategyWeighted,
                  'cost' => strings.aiStrategyCost,
                  'latency' => strings.aiStrategyLatency,
                  'sticky' => strings.aiStrategySticky,
                  'quota' => strings.aiStrategyQuota,
                  'context' => strings.aiStrategyContext,
                  _ => '${item['strategy'] ?? ''}',
                }, style: TextStyle(color: t.accent)),
                for (final (i, m) in members.indexed) ...[
                  if (i > 0) const Icon(Icons.arrow_forward_rounded, size: 16),
                  if ((m['route'] as String? ?? '').isNotEmpty)
                    _tag(
                      context,
                      '${strings.aiNestedGroupTag} · ${_name(m['route'])}'
                      '${(m['weight'] as num? ?? 1) > 1 ? ' ×${m['weight']}' : ''}',
                      active: true,
                    )
                  else
                    _tag(
                      context,
                      '${_name(m['provider'])} / ${m['model']}'
                      '${(m['weight'] as num? ?? 1) > 1 ? ' ×${m['weight']}' : ''}',
                    ),
                ],
              ],
            )
          else ...[
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _tag(context, switch (item['protocol']) {
                  'openai' => strings.aiOpen,
                  'anthropic' => 'Anthropic',
                  _ => strings.aiGemini,
                }),
                _tag(
                  context,
                  item['has_key'] == true
                      ? strings.aiKeySaved
                      : strings.aiKeyNone,
                ),
                for (final model in models.take(4)) _tag(context, model),
                if (models.length > 4) _tag(context, '+${models.length - 4}'),
              ],
            ),
            _providerExit(item),
            Material(
              type: MaterialType.transparency,
              child: _accountSection(item),
            ),
            if (_noAccount(item)) ...[
              if (_rows(item['accounts']).any(_expiredAccount))
                Text(
                  strings.aiDirectoryExpired,
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: t.warning),
                ),
            ] else if (_providerTests[id] case final probe?) ...[
              Text(
                _modelResult(probe),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: probe['ok'] == true ? t.success : t.error,
                ),
              ),
              if (probe['network'] case final Map trace)
                Text(
                  _exitSummary(trace),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
            ],
          ],
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (active && _status['model'] == null)
                _aiAction(
                  label: strings.aiShowModels,
                  icon: Icons.view_in_ar_outlined,
                  onPressed: () => _go(_Tab.models),
                )
              else
                _aiAction(
                  label: running ? strings.aiSwitch : strings.aiStart,
                  variant: AckwrapButtonVariant.primary,
                  icon: running
                      ? Icons.swap_horiz_rounded
                      : Icons.play_arrow_rounded,
                  onPressed: _busy || !enabled ? null : () => _activate(item),
                ),
              Tooltip(
                message: locked ? strings.aiActiveLock : '',
                child: _aiAction(
                  label: strings.aiEdit,
                  icon: Icons.edit_outlined,
                  onPressed: locked
                      ? null
                      : () {
                          if (route) {
                            _openRoute(item);
                          } else {
                            _openProvider(item);
                          }
                        },
                ),
              ),
              if (!route)
                _aiAction(
                  key: ValueKey('ai-provider-test-$id'),
                  label: _modelFetches.containsKey(id)
                      ? strings.aiTesting
                      : strings.aiTestProvider,
                  icon: Icons.sync_rounded,
                  onPressed:
                      _busy || _modelFetches.containsKey(id) || _noAccount(item)
                      ? null
                      : () => _testProvider(id),
                ),
              if (!route)
                Tooltip(
                  message: locked ? strings.aiActiveLock : '',
                  child: _aiAction(
                    label: enabled ? strings.aiDisable : strings.aiEnable,
                    onPressed: locked
                        ? null
                        : () => _send(
                            ManagementRoute.postAiWorkspace,
                            body: {
                              'action': 'provider',
                              'provider': {...item, 'enabled': !enabled},
                            },
                          ),
                  ),
                ),
              IconButton(
                tooltip: locked
                    ? strings.aiActiveLock
                    : referenced
                    ? strings.aiInGroup
                    : strings.aiRemove,
                onPressed: locked || referenced
                    ? null
                    : () => _remove(item, route),
                icon: Icon(
                  Icons.delete_outline_rounded,
                  size: 19,
                  color: locked || referenced ? t.secondary : t.error,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _openLocalServicesImport() async {
    final probe = widget.localModelServicesProbe ?? discoverLocalModelServices;
    final discovered = await probe();
    if (!mounted) return;
    await _showAiDialog<void>(
      context: context,
      builder: (dialog) {
        final t = AckwrapTokens.of(dialog);
        var importingId = '';
        String? err;
        return StatefulBuilder(
          builder: (dialogContext, setLocal) => AlertDialog(
            key: const ValueKey('ai-local-services-dialog'),
            title: Text(strings.aiLocalServicesTitle),
            scrollable: true,
            content: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 10,
                children: [
                  Text(
                    strings.aiLocalServicesHint,
                    style: Theme.of(dialogContext).textTheme.bodySmall,
                  ),
                  if (err != null) AckwrapNotice(message: err!, isError: true),
                  if (discovered.isEmpty)
                    Text(strings.aiLocalServicesEmpty)
                  else
                    for (final svc in discovered)
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          border: Border.all(color: t.line),
                          borderRadius: BorderRadius.circular(t.radiusSmall),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          spacing: 8,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    spacing: 2,
                                    children: [
                                      Text(
                                        svc.name,
                                        style: Theme.of(
                                          dialogContext,
                                        ).textTheme.titleSmall,
                                      ),
                                      Text(
                                        svc.baseUrl,
                                        style: Theme.of(
                                          dialogContext,
                                        ).textTheme.bodySmall,
                                      ),
                                    ],
                                  ),
                                ),
                                _aiAction(
                                  key: ValueKey('ai-local-service-add-${svc.id}'),
                                  label: strings.aiLocalServicesAdd,
                                  variant: AckwrapButtonVariant.primary,
                                  onPressed: importingId.isNotEmpty
                                      ? null
                                      : () async {
                                          setLocal(() {
                                            importingId = svc.id;
                                            err = null;
                                          });
                                          try {
                                            final existing = providers
                                                .where(
                                                  (p) =>
                                                      (p['base_url'] as String? ??
                                                              '')
                                                          .replaceFirst(
                                                            RegExp(r'/+$'),
                                                            '',
                                                          ) ==
                                                      svc.baseUrl.replaceFirst(
                                                        RegExp(r'/+$'),
                                                        '',
                                                      ),
                                                )
                                                .firstOrNull;
                                            final mergedModels = <String>{
                                              if (existing != null)
                                                ...List<String>.from(
                                                  existing['models'] ?? const [],
                                                ),
                                              ...svc.models,
                                            }.take(128).toList();
                                            await _edit({
                                              'action': 'provider',
                                              'provider': {
                                                if (existing != null)
                                                  'id': existing['id'],
                                                'name':
                                                    existing?['name'] ??
                                                    svc.name,
                                                'protocol': svc.protocol,
                                                'base_url': svc.baseUrl,
                                                'enabled': true,
                                                'models': mergedModels,
                                                'model_catalog':
                                                    enrichModelCatalogSpecs(
                                                      mergedModels,
                                                    ),
                                              },
                                            });
                                            if (!mounted) return;
                                            if (dialogContext.mounted) {
                                              Navigator.pop(dialogContext);
                                            }
                                            AckwrapToastHost.show(
                                              context,
                                              strings.aiLocalServicesAdded(
                                                svc.name,
                                              ),
                                            );
                                          } catch (e) {
                                            if (dialogContext.mounted) {
                                              setLocal(() {
                                                importingId = '';
                                                err = advancedToolError(e);
                                              });
                                            }
                                          }
                                        },
                                ),
                              ],
                            ),
                            if (svc.models.isNotEmpty)
                              Wrap(
                                spacing: 6,
                                runSpacing: 4,
                                children: [
                                  for (final m in svc.models.take(8))
                                    _tag(dialogContext, m),
                                  if (svc.models.length > 8)
                                    _tag(
                                      dialogContext,
                                      '+${svc.models.length - 8}',
                                    ),
                                ],
                              ),
                          ],
                        ),
                      ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: Text(strings.close),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _openProvider([_Row? item]) async {
    final saved = await _showAiDialog<bool>(
      context: context,
      builder: (_) => _ProviderEditor(
        item: item,
        save: _edit,
        active: () => mounted,
        probeModels: widget.call == null
            ? null
            : (body) async => _Row.from(
                await widget.call!(
                  ManagementRoute.postAiTestProvider,
                  body: body,
                ) as Map,
              ),
        exitEditor: (value, onSelection) => _AiExitDialog(
          value: value,
          provider: true,
          defaultExit: _defaultExit,
          events: widget.realtimeEvents,
          active: () => mounted && widget.call != null,
          load: () async => _Row.from(
            await widget.call!(
              ManagementRoute.postAiPreview,
              body: {'action': 'network_options'},
            ) as Map,
          ),
          onSelection: onSelection,
        ),
      ),
    );
    if (saved == true && mounted) {
      scheduleMicrotask(_syncModelDirectories);
    }
  }
  Future<void> _openRoute([_Row? item]) => _showAiDialog<bool>(
    context: context,
    builder: (_) => _RouteEditor(
      item: item,
      providers: providers,
      routes: routes,
      save: _edit,
      active: () => mounted,
    ),
  );

  Future<void> _openAutoGroupDialog() async {
    final call = widget.call;
    if (call == null) return;
    try {
      Future<List<_Row>> preview() async {
        final response = await call(
          ManagementRoute.postAiPreview,
          body: {'action': 'auto_group_preview'},
        ) as Map;
        return _rows(response['groups']);
      }

      final groups = await preview();
      if (!mounted) return;
      await _showAiDialog<void>(
        context: context,
        builder: (_) => _AutoGroupDialog(
          groups: groups,
          onCreate: (modelKey, strategy) async {
            await _edit({
              'action': 'route_auto_group',
              if (modelKey != null && modelKey.isNotEmpty) 'model': modelKey,
              'route': {'strategy': strategy},
            });
            return preview();
          },
        ),
      );
    } catch (e) {
      if (mounted) _updateState(() => _error = advancedToolError(e));
    }
  }

  Future<void> _openCatalogSyncDialog() async {
    final call = widget.call;
    if (call == null || providers.isEmpty) return;
    await _showAiDialog<void>(
      context: context,
      builder: (_) => _CatalogSyncDialog(
        providers: [
          for (final p in providers)
            if ((p['models'] as List?)?.isNotEmpty == true) p,
          for (final p in providers)
            if ((p['models'] as List?)?.isNotEmpty != true) p,
        ],
        preview: (providerId, sourceUrl) async {
          final resp = await call(
            ManagementRoute.postAiPreview,
            body: {
              'action': 'catalog_sync_preview',
              'id': providerId,
              if (sourceUrl.trim().isNotEmpty) 'sample': sourceUrl.trim(),
            },
          ) as Map;
          return resp['catalog_sync'] is Map
              ? _Row.from(resp['catalog_sync'] as Map)
              : _Row.from(resp);
        },
        apply: (providerId, revision, specs) async {
          final ok = await _edit({
            'action': 'catalog_sync_apply',
            'id': providerId,
            'catalog_revision': revision,
            'model_catalog': specs,
          });
          if (ok && mounted) {
            AckwrapToastHost.show(context, strings.aiCatalogSyncApplied);
          }
          return ok;
        },
      ),
    );
  }
}

class _AutoGroupDialog extends StatefulWidget {
  const _AutoGroupDialog({required this.groups, required this.onCreate});
  final List<_Row> groups;
  final Future<List<_Row>> Function(String? modelKey, String strategy) onCreate;

  @override
  State<_AutoGroupDialog> createState() => _AutoGroupDialogState();
}

class _AutoGroupDialogState extends State<_AutoGroupDialog> {
  String _strategy = 'priority';
  bool _saving = false;
  late List<_Row> _groups = widget.groups;
  String? _error;

  String _strategyLabel(String s) => switch (s) {
    'priority' => strings.aiPriority,
    'round_robin' => strings.aiRound,
    'weighted' => strings.aiStrategyWeighted,
    'cost' => strings.aiStrategyCost,
    'latency' => strings.aiStrategyLatency,
    'sticky' => strings.aiStrategySticky,
    'quota' => strings.aiStrategyQuota,
    'context' => strings.aiStrategyContext,
    _ => s,
  };

  Future<void> _run(String? key) async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final updated = await widget.onCreate(key, _strategy);
      if (mounted) setState(() => _groups = updated);
    } catch (e) {
      if (mounted) setState(() => _error = advancedToolError(e));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final pendingCount = _groups.where((g) => g['exists'] != true).length;
    return AlertDialog(
      title: Text(strings.aiAutoGroupTitle),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 10,
            children: [
              Text(
                strings.aiAutoGroupHint,
                style: Theme.of(context).textTheme.bodySmall,
              ),
              if (_error != null)
                AckwrapNotice(message: _error!, isError: true),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final s in [
                    'priority',
                    'quota',
                    'context',
                    'cost',
                    'latency',
                    'round_robin',
                  ])
                    AckwrapChoice(
                      label: _strategyLabel(s),
                      selected: _strategy == s,
                      onPressed: () {
                        if (!_saving) setState(() => _strategy = s);
                      },
                    ),
                ],
              ),
              if (_groups.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  child: Text(strings.aiAutoGroupEmpty),
                ),
              for (final g in _groups)
                Builder(
                  builder: (context) {
                    final key = g['key'] as String? ?? '';
                    final exists = g['exists'] == true;
                    final provNames = List<String>.from(
                      g['provider_names'] ?? [],
                    );
                    return Container(
                      key: ValueKey('ai-autogroup-item-$key'),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        border: Border.all(color: t.line),
                        borderRadius: BorderRadius.circular(t.radiusSmall),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              spacing: 4,
                              children: [
                                Text(
                                  g['suggested_name'] as String? ?? key,
                                  style: Theme.of(context).textTheme.titleSmall,
                                ),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 4,
                                  children: [
                                    for (final pn in provNames)
                                      _tag(context, pn),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          if (exists)
                            _tag(context, strings.aiAutoGroupExists)
                          else
                            _aiAction(
                              key: ValueKey('ai-autogroup-create-$key'),
                              label: strings.aiAutoGroupCreateOne,
                              onPressed: _saving ? null : () => _run(key),
                            ),
                        ],
                      ),
                    );
                  },
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: Text(strings.aiClose),
        ),
        if (pendingCount > 0)
          FilledButton(
            key: const ValueKey('ai-autogroup-create-all'),
            onPressed: _saving ? null : () => _run(null),
            child: Text('${strings.aiAutoGroupCreateAll} ($pendingCount)'),
          ),
      ],
    );
  }
}

class _CatalogSyncDialog extends StatefulWidget {
  const _CatalogSyncDialog({
    required this.providers,
    required this.preview,
    required this.apply,
  });

  final List<_Row> providers;
  final Future<_Row> Function(String providerId, String sourceUrl) preview;
  final Future<bool> Function(
    String providerId,
    String revision,
    List<_Row> specs,
  )
  apply;

  @override
  State<_CatalogSyncDialog> createState() => _CatalogSyncDialogState();
}

class _CatalogSyncSourcePreset {
  const _CatalogSyncSourcePreset(this.id, this.label, this.url);
  final String id;
  final String label;
  final String url;
}

const List<_CatalogSyncSourcePreset> _kCatalogSyncSources = [
  _CatalogSyncSourcePreset(
    'models_dev',
    'models.dev',
    'https://models.dev/api.json',
  ),
  _CatalogSyncSourcePreset(
    'openrouter',
    'OpenRouter',
    'https://openrouter.ai/api/v1/models',
  ),
  _CatalogSyncSourcePreset(
    'litellm_cdn',
    'LiteLLM (CDN)',
    'https://cdn.jsdelivr.net/gh/BerriAI/litellm@main/model_prices_and_context_window.json',
  ),
  _CatalogSyncSourcePreset(
    'litellm_github',
    'LiteLLM (GitHub)',
    'https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json',
  ),
];

class _CatalogSyncDialogState extends State<_CatalogSyncDialog> {
  late String _providerId = widget.providers.first['id'] as String? ?? '';
  final _url = TextEditingController();
  bool _busy = false;
  String? _error;
  _Row? _preview;
  final Set<String> _selected = {};
  String _previewUrl = '';

  String _activePresetId() {
    final current = _url.text.trim();
    if (current.isEmpty) return _kCatalogSyncSources.first.id;
    for (final src in _kCatalogSyncSources) {
      if (src.url == current) return src.id;
    }
    return 'custom';
  }

  void _selectPreset(_CatalogSyncSourcePreset preset) {
    if (_busy) return;
    setState(() {
      _url.text = preset.url;
      _clearPreview();
    });
    unawaited(_fetch());
  }

  Future<void> _tryNextFallback() async {
    if (_busy) return;
    final activeId = _activePresetId();
    final idx = _kCatalogSyncSources.indexWhere((s) => s.id == activeId);
    final next = _kCatalogSyncSources[(idx + 1) % _kCatalogSyncSources.length];
    setState(() {
      _url.text = next.url;
      _clearPreview();
    });
    await _fetch();
  }

  @override
  void initState() {
    super.initState();
    _url.addListener(() {
      if (_preview != null && _url.text.trim() != _previewUrl) {
        setState(_clearPreview);
      } else {
        setState(() {});
      }
    });
    unawaited(_fetch());
  }

  void _clearPreview() {
    _preview = null;
    _selected.clear();
    _error = null;
  }

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  Future<void> _fetch() async {
    if (_providerId.isEmpty || _busy) return;
    setState(() {
      _busy = true;
      _clearPreview();
    });
    try {
      _previewUrl = _url.text.trim();
      late _Row res;
      try {
        res = await widget.preview(_providerId, _previewUrl);
      } on ApiException catch (e) {
        // Only the automatic source can fall back. A user-chosen URL or
        // a blocked network exit must never silently switch destinations.
        if (!mounted || _previewUrl.isNotEmpty ||
            !const {
              'AI_CATALOG_FAILED', 'AI_CATALOG_FORMAT', 'AI_NETWORK_TIMEOUT',
              'AI_NETWORK_DNS', 'AI_NETWORK_CONNECT',
            }.contains(e.code)) {
          rethrow;
        }
        _previewUrl = _kCatalogSyncSources[1].url;
        _url.text = _previewUrl;
        res = await widget.preview(_providerId, _previewUrl);
      }
      if (!mounted) return;
      final revision = res['catalog_revision'];
      if (revision is! String ||
          revision.isEmpty ||
          res['provider_id'] != _providerId ||
          _previewUrl != _url.text.trim()) {
        setState(() => _error = strings.aiCatalogSyncChanged);
        return;
      }
      final items = _rows(res['items']);
      setState(() {
        _preview = res;
        _selected
          ..clear()
          ..addAll(
            items
                .where((it) => it['changed'] == true)
                .map((it) => it['model_id'] as String? ?? '')
                .where((id) => id.isNotEmpty),
          );
      });
    } catch (e) {
      if (mounted) setState(() => _error = advancedToolError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _apply() async {
    final items = _rows(_preview?['items']);
    final specs = [
      for (final it in items)
        if (_selected.contains(it['model_id']) && it['proposed'] is Map)
          _Row.from(it['proposed'] as Map),
    ];
    if (specs.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final ok = await widget.apply(
        _providerId,
        _preview!['catalog_revision'] as String,
        specs,
      );
      if (ok && mounted) Navigator.pop(context);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        if (e is ApiException && e.code == 'AI_PLAN_CHANGED') {
          _clearPreview();
          _error = strings.aiCatalogSyncChanged;
        } else {
          _error = advancedToolError(e);
        }
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _specSummary(_Row spec) {
    final parts = <String>[];
    final ctx = (spec['context_window'] as num? ?? 0).toInt();
    if (ctx > 0) parts.add('${(ctx / 1000).round()}K ctx');
    final inP = _effectivePrice(spec, null, 'input');
    final outP = _effectivePrice(spec, null, 'output');
    if (inP != null || outP != null) {
      parts.add('${_priceLabel(inP)} / ${_priceLabel(outP)}');
    }
    final read = _effectivePrice(spec, null, 'cache_read');
    final write = _effectivePrice(spec, null, 'cache_write');
    if (read != null || write != null) {
      parts.add('${strings.aiCatalogCacheRates} ${_priceLabel(read)} / ${_priceLabel(write)}');
    }
    if (spec['supports_vision'] == true) parts.add(strings.aiModelVision);
    if (spec['supports_reasoning'] == true) parts.add(strings.aiModelReasoning);
    return parts.isEmpty ? '—' : parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final items = _rows(_preview?['items']);
    return AlertDialog(
      title: Text(strings.aiCatalogSync),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 10,
            children: [
              Text(
                strings.aiCatalogSyncHint,
                style: Theme.of(context).textTheme.bodySmall,
              ),
              if (_error != null)
                AckwrapNotice(message: _error!, isError: true),
              _aiSelect(
                key: const ValueKey('ai-catalog-sync-provider'),
                value: widget.providers.any((p) => p['id'] == _providerId)
                    ? _providerId
                    : null,
                label: strings.aiCatalogSyncProvider,
                items: [
                  for (final p in widget.providers)
                    DropdownMenuItem(
                      value: p['id'] as String,
                      child: Text(
                        '${p['name']} · ${p['protocol']}',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: _busy
                    ? null
                    : (v) {
                        if (v != null) {
                          setState(() {
                            _providerId = v;
                            _clearPreview();
                          });
                          unawaited(_fetch());
                        }
                      },
              ),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final src in _kCatalogSyncSources)
                    AckwrapChoice(
                      key: ValueKey('ai-catalog-source-${src.id}'),
                      label: src.label,
                      selected: _activePresetId() == src.id,
                      onPressed: () => _selectPreset(src),
                    ),
                ],
              ),
              advancedTextField(
                strings.aiCatalogSyncUrl,
                _url,
                key: const ValueKey('ai-catalog-sync-url'),
                hint: _kCatalogSyncSources.first.url,
                enabled: !_busy,
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _aiAction(
                    key: const ValueKey('ai-catalog-sync-fetch'),
                    label: strings.aiCatalogSyncPreview,
                    icon: Icons.cloud_download_outlined,
                    onPressed: _busy || _providerId.isEmpty ? null : _fetch,
                  ),
                  if (_error != null && _error != strings.aiCatalogSyncChanged)
                    _aiAction(
                      key: const ValueKey('ai-catalog-sync-fallback'),
                      label: strings.aiCatalogSyncTryFallback,
                      icon: Icons.swap_horiz_rounded,
                      onPressed: _busy || _providerId.isEmpty
                          ? null
                          : _tryNextFallback,
                    ),
                ],
              ),
              if (_busy) const LinearProgressIndicator(),
              if (_preview != null) ...[
                const Divider(height: 1),
                if (items.isEmpty)
                  Text(strings.aiCatalogSyncEmpty)
                else
                  for (final it in items)
                    Builder(
                      builder: (context) {
                        final mid = it['model_id'] as String? ?? '';
                        final remoteId = it['remote_id'] as String? ?? '';
                        final changed = it['changed'] == true;
                        final cur = it['current'] is Map
                            ? _Row.from(it['current'] as Map)
                            : const <String, dynamic>{};
                        final prop = it['proposed'] is Map
                            ? _Row.from(it['proposed'] as Map)
                            : const <String, dynamic>{};
                        return Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            border: Border.all(
                              color: changed ? t.accentBorder : t.line,
                            ),
                            borderRadius: BorderRadius.circular(t.radiusSmall),
                          ),
                          child: CheckboxListTile(
                            key: ValueKey('ai-catalog-sync-item-$mid'),
                            contentPadding: EdgeInsets.zero,
                            value: _selected.contains(mid),
                            onChanged: _busy || !changed
                                ? null
                                : (v) => setState(() {
                                    if (v == true) {
                                      _selected.add(mid);
                                    } else {
                                      _selected.remove(mid);
                                    }
                                  }),
                            title: Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(
                                  mid,
                                  style: Theme.of(context).textTheme.titleSmall,
                                ),
                                if (remoteId.isNotEmpty && remoteId != mid)
                                  _tag(context, remoteId),
                                if (!changed)
                                  _tag(context, strings.aiCatalogSyncUnchanged),
                              ],
                            ),
                            subtitle: Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Text(
                                '${_specSummary(cur)}  →  ${_specSummary(prop)}',
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ),
                          ),
                        );
                      },
                    ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: Text(strings.aiClose),
        ),
        if (_preview != null && _selected.isNotEmpty)
          FilledButton(
            key: const ValueKey('ai-catalog-sync-apply'),
            onPressed: _busy ? null : _apply,
            child: Text('${strings.aiCatalogSyncApply} (${_selected.length})'),
          ),
      ],
    );
  }
}
