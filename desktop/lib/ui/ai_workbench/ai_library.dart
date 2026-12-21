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
                models.any((m) => m.toLowerCase().contains(q));
          }).toList();
    final canCreate = !route || providers.any((p) => p['enabled'] == true);
    return AdvancedToolSection(
      title: route ? strings.aiRouting : strings.aiProviders,
      description: route ? strings.aiRouteHint : strings.aiProviderHint,
      actions: [
        if (running) _stopButton(),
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

  Widget _libraryRow(_Row item, bool route) {
    final t = AckwrapTokens.of(context);
    final id = item['id'] as String;
    final active = id == source;
    final locked = _active(id) || _busy;
    final members = _rows(item['members']);
    final enabled = route
        ? members.every(
            (m) => providers.any(
              (p) => p['id'] == m['provider'] && p['enabled'] == true,
            ),
          )
        : item['enabled'] == true;
    final referenced =
        !route &&
        routes.any((r) => _rows(r['members']).any((m) => m['provider'] == id));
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
                Text(
                  switch (item['strategy']) {
                    'priority' => strings.aiPriority,
                    'round_robin' => strings.aiRound,
                    'weighted' => strings.aiStrategyWeighted,
                    'cost' => strings.aiStrategyCost,
                    'latency' => strings.aiStrategyLatency,
                    'sticky' => strings.aiStrategySticky,
                    _ => '${item['strategy'] ?? ''}',
                  },
                  style: TextStyle(color: t.accent),
                ),
                for (final (i, m) in members.indexed) ...[
                  if (i > 0) const Icon(Icons.arrow_forward_rounded, size: 16),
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
                _tag(
                  context,
                  switch (item['protocol']) {
                    'openai' => strings.aiOpen,
                    'anthropic' => 'Anthropic',
                    _ => strings.aiGemini,
                  },
                ),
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
            if (_providerTests[id] case final probe?)
              Text(
                probe['ok'] == true
                    ? strings.aiTestDirectoryOk(
                        (probe['model_count'] as num? ?? 0).toInt(),
                        (probe['latency_ms'] as num? ?? 0).toInt(),
                      )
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
    builder: (_) =>
        _ProviderEditor(item: item, save: _edit, active: () => mounted),
  );
  Future<void> _openRoute([_Row? item]) => showDialog<bool>(
    context: context,
    builder: (_) => _RouteEditor(
      item: item,
      providers: providers,
      save: _edit,
      active: () => mounted,
    ),
  );
}
