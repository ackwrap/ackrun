part of 'ai_workbench_page.dart';

extension _Library on _AiWorkbenchPageState {
  Future<void> _testProvider(String id) async {
    final call = widget.call;
    if (call == null || _testingProviderId != null) return;
    final revision = _revision;
    _updateState(() => _testingProviderId = id);
    try {
      final result = _Row.from(
        await call(ManagementRoute.postAiTestProvider, body: {'id': id}) as Map,
      );
      if (!mounted || revision != _revision) return;
      _updateState(() => _providerTests[id] = result);
    } catch (e) {
      if (!mounted || revision != _revision) return;
      _updateState(
        () => _providerTests[id] = {
          'ok': false,
          'code': advancedToolError(e),
          'latency_ms': 0,
        },
      );
    } finally {
      if (mounted && _testingProviderId == id) {
        _updateState(() => _testingProviderId = null);
      }
    }
  }

  Future<void> _remove(_Row item, bool route) async {
    await showDialog<bool>(
      context: context,
      builder: (context) => AdvancedEditDialog<bool>(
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
        if (route)
          AckwrapActionButton(
            key: const ValueKey('ai-route-simulator-btn'),
            label: strings.aiRouteSimTitle,
            icon: Icons.science_outlined,
            onPressed: _busy || providers.isEmpty
                ? null
                : _openRouteSimulatorDialog,
          ),
        if (route)
          AckwrapActionButton(
            key: const ValueKey('ai-route-autogroup-btn'),
            label: strings.aiAutoGroup,
            icon: Icons.auto_awesome_outlined,
            onPressed: _busy || providers.length < 2
                ? null
                : _openAutoGroupDialog,
          ),
        AckwrapActionButton(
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

  bool _routeEnabled(_Row routeItem, [Set<String>? seen]) {
    final visited = seen ?? <String>{};
    final id = routeItem['id'] as String? ?? '';
    if (id.isNotEmpty && !visited.add(id)) return false;
    final members = _rows(routeItem['members']);
    if (members.isEmpty) return false;
    return members.every((m) {
      final childRouteId = m['route'] as String? ?? '';
      if (childRouteId.isNotEmpty) {
        final child = routes.where((r) => r['id'] == childRouteId).firstOrNull;
        return child != null && _routeEnabled(child, {...visited});
      }
      return providers.any(
        (p) => p['id'] == m['provider'] && p['enabled'] == true,
      );
    });
  }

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
            if (_providerTests[id] case final probe?)
              Text(
                probe['ok'] == true
                    ? strings.aiTestDirectoryOk(
                        (probe['model_count'] as num? ?? 0).toInt(),
                        (probe['latency_ms'] as num? ?? 0).toInt(),
                      )
                    : probe['code'] == 'AI_EXIT_UNAVAILABLE'
                    ? strings.aiExitUnavailable
                    : strings.aiTestDirectoryFailed(
                        (probe['code'] as String?) ?? 'FAILED',
                        (probe['latency_ms'] as num? ?? 0).toInt(),
                      ),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: probe['ok'] == true ? t.success : t.error,
                ),
              ),
          ],
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (active && _status['model'] == null)
                AckwrapActionButton(
                  label: strings.aiShowModels,
                  icon: Icons.view_in_ar_outlined,
                  onPressed: () => _go(_Tab.models),
                )
              else
                AckwrapActionButton(
                  label: running ? strings.aiSwitch : strings.aiStart,
                  variant: AckwrapButtonVariant.primary,
                  icon: running
                      ? Icons.swap_horiz_rounded
                      : Icons.play_arrow_rounded,
                  onPressed: _busy || !enabled ? null : () => _activate(item),
                ),
              AckwrapActionButton(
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
              if (!route)
                AckwrapActionButton(
                  key: ValueKey('ai-provider-test-$id'),
                  label: _testingProviderId == id
                      ? strings.aiTesting
                      : strings.aiTestProvider,
                  icon: Icons.network_check_rounded,
                  onPressed: _busy || _testingProviderId != null
                      ? null
                      : () => _testProvider(id),
                ),
              if (!route)
                AckwrapActionButton(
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
              IconButton(
                tooltip: referenced ? strings.aiInGroup : strings.aiRemove,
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

  Future<void> _openProvider([_Row? item]) => showDialog<bool>(
    context: context,
    builder: (_) => _ProviderEditor(
      item: item,
      save: _edit,
      active: () => mounted,
      chooseExit: (value) => _pickExit(value, provider: true),
    ),
  );
  Future<void> _openRoute([_Row? item]) => showDialog<bool>(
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
      await showDialog<void>(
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
                            AckwrapActionButton(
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
