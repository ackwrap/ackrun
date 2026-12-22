part of 'ai_workbench_page.dart';

extension _RouteTopologyView on _AiWorkbenchPageState {
  _Row? get _telemetry => _status['telemetry'] is Map
      ? _Row.from(_status['telemetry'] as Map)
      : null;

  Widget _overviewLiveRequestsCard() {
    final tel = _telemetry;
    final inFlight = _rows(tel?['in_flight']);
    if (!running) return const SizedBox.shrink();
    final t = AckwrapTokens.of(context);
    return AdvancedToolSection(
      title: strings.aiLiveRequestsTitle,
      description: inFlight.isEmpty
          ? strings.aiLiveRequestsIdle
          : strings.aiLiveRequestsCount(inFlight.length),
      actions: [
        AckwrapActionButton(
          label: strings.aiRouting,
          icon: Icons.alt_route_rounded,
          onPressed: () => _go(_Tab.routes),
        ),
      ],
      child: inFlight.isEmpty
          ? Text(
              strings.aiLiveRequestsIdle,
              style: Theme.of(context).textTheme.bodySmall,
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 8,
              children: [
                for (final r in inFlight)
                  Row(
                    children: [
                      Icon(Icons.bolt_rounded, size: 16, color: t.success),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '${r['client']}  →  ${r['provider_name']} / ${r['model']}',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      _tag(context, '${r['elapsed_ms'] ?? 0} ms', active: true),
                    ],
                  ),
              ],
            ),
    );
  }

  Future<void> _toggleSeatPause(String seatKey, bool nextPaused) async {
    await _send(
      ManagementRoute.postAiWorkspace,
      body: {'action': 'route_seat_pause', 'id': seatKey, 'paused': nextPaused},
    );
  }

  List<_Row> get _conditionRules => _rows(workspaceSettings['condition_rules']);

  String _weekdayShort(int day) => switch (day) {
    0 => strings.aiWeekdaySun,
    1 => strings.aiWeekdayMon,
    2 => strings.aiWeekdayTue,
    3 => strings.aiWeekdayWed,
    4 => strings.aiWeekdayThu,
    5 => strings.aiWeekdayFri,
    6 => strings.aiWeekdaySat,
    _ => '$day',
  };

  String _intentLabel(String intent) => switch (intent) {
    'coding' => strings.aiIntentCoding,
    'translation' => strings.aiIntentTranslation,
    'reasoning' => strings.aiIntentReasoning,
    'writing' => strings.aiIntentWriting,
    'chat' => strings.aiIntentChat,
    _ => strings.aiIntentAny,
  };

  Widget _intentRoutingSection() {
    return _AiIntentRoutingCard(
      intentConfig: workspaceSettings['intent'] is Map
          ? _Row.from(workspaceSettings['intent'] as Map)
          : const {},
      providers: providers,
      routes: routes,
      providerTests: _providerTests,
      favorites: _favoriteModels,
      recentKeys: _recentModels,
      onToggleFavorite: _toggleFavoriteModel,
      busy: _busy,
      onSave: (cfg) async {
        final result = await _sendAndReturn(
          ManagementRoute.postAiWorkspace,
          body: {'action': 'intent_settings', 'intent': cfg},
        );
        return result != null;
      },
    );
  }

  Future<void> _openRouteSimulatorDialog() async {
    final call = widget.call;
    if (call == null) return;
    await showDialog<void>(
      context: context,
      builder: (_) => _RouteSimulatorDialog(
        providers: providers,
        routes: routes,
        simulate: (payload) async => _Row.from(
          await call(
            ManagementRoute.postAiPreview,
            body: {'action': 'route_simulate', 'simulation': payload},
          ) as Map,
        ),
      ),
    );
  }

  Widget _conditionRulesSection() {
    final t = AckwrapTokens.of(context);
    return AdvancedToolSection(
      key: const ValueKey('ai-condition-rules-section'),
      title: strings.aiCondRulesTitle,
      description: strings.aiCondRulesHint,
      actions: [
        AckwrapActionButton(
          key: const ValueKey('ai-cond-simulate'),
          label: strings.aiCondSimulate,
          icon: Icons.play_arrow_outlined,
          onPressed: _busy || _conditionRules.isEmpty
              ? null
              : () => _openConditionRuleDialog(simulate: true),
        ),
        AckwrapActionButton(
          key: const ValueKey('ai-cond-rule-add'),
          label: strings.aiCondRuleAdd,
          icon: Icons.add,
          variant: AckwrapButtonVariant.primary,
          onPressed: _busy || providers.isEmpty
              ? null
              : _openConditionRuleDialog,
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          if (_conditionRules.isEmpty) Text(strings.aiCondRulesEmpty),
          for (final (i, r) in _conditionRules.indexed)
            Container(
              key: ValueKey('ai-cond-rule-${r['id']}'),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                border: Border.all(color: t.line),
                borderRadius: BorderRadius.circular(t.radiusSmall),
              ),
              child: _itemWithActions(
                summary: [
                  Icon(
                    Icons.rule_rounded,
                    size: 18,
                    color: r['enabled'] == true ? t.accent : t.secondary,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 4,
                      children: [
                        Text(
                          '${i + 1}. ${r['name'] ?? ''}',
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            if ((r['client'] as String? ?? '').isNotEmpty)
                              _tag(context, r['client'] as String),
                            if (r['has_image'] == true)
                              _tag(context, strings.aiCondHasImage),
                            if (r['has_reasoning'] == true)
                              _tag(context, strings.aiCondHasReasoning),
                            if (r['is_compact'] == true)
                              _tag(context, strings.aiCondIsCompact),
                            if ((r['min_context_chars'] as num? ?? 0) > 0)
                              _tag(
                                context,
                                '≥ ${_count(r['min_context_chars'] as num)} chars',
                              ),
                            if ((r['time_window'] as String? ?? '').isNotEmpty)
                              _tag(context, r['time_window'] as String),
                            if ((r['weekdays'] as List? ?? const []).isNotEmpty)
                              _tag(
                                context,
                                (r['weekdays'] as List)
                                    .map(
                                      (d) => _weekdayShort((d as num).toInt()),
                                    )
                                    .join(' / '),
                              ),
                            if ((r['project'] as String? ?? '').isNotEmpty)
                              _tag(context, 'proj:${r['project']}'),
                            if ((r['intent'] as String? ?? '').isNotEmpty)
                              _tag(
                                context,
                                _intentLabel(r['intent'] as String),
                              ),
                            _tag(
                              context,
                              '→ ${_name(r['target_source'] as String? ?? '')}'
                              '${(r['target_model'] as String? ?? '').isNotEmpty ? ' / ${r['target_model']}' : ''}',
                              active: r['enabled'] == true,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
                actions: [
                  IconButton(
                    key: ValueKey('ai-cond-edit-${r['id']}'),
                    tooltip: strings.aiEdit,
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    onPressed: _busy
                        ? null
                        : () => _openConditionRuleDialog(existing: r),
                  ),
                  for (final delta in [-1, 1])
                    IconButton(
                      tooltip: delta < 0 ? strings.aiUp : strings.aiDown,
                      icon: Icon(
                        delta < 0 ? Icons.arrow_upward : Icons.arrow_downward,
                        size: 18,
                      ),
                      onPressed:
                          _busy ||
                              i + delta < 0 ||
                              i + delta >= _conditionRules.length
                          ? null
                          : () => _send(
                              ManagementRoute.postAiWorkspace,
                              body: {
                                'action': 'condition_rule_move',
                                'id': r['id'],
                                'position': i + delta,
                              },
                            ),
                    ),
                  Switch(
                    value: r['enabled'] == true,
                    onChanged: _busy
                        ? null
                        : (v) => _send(
                            ManagementRoute.postAiWorkspace,
                            body: {
                              'action': 'condition_rule_save',
                              'condition_rule': {...r, 'enabled': v},
                            },
                          ),
                  ),
                  IconButton(
                    tooltip: strings.aiRemove,
                    onPressed: _busy
                        ? null
                        : () => _send(
                            ManagementRoute.postAiWorkspace,
                            body: {
                              'action': 'condition_rule_delete',
                              'id': r['id'],
                            },
                          ),
                    icon: Icon(
                      Icons.delete_outline_rounded,
                      size: 18,
                      color: t.error,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _openConditionRuleDialog({
    _Row? existing,
    bool simulate = false,
  }) async {
    final result = await showDialog<Map<String, Object?>>(
      context: context,
      builder: (_) => _ConditionRuleDialog(
        existing: existing,
        simulate: simulate,
        providers: providers,
        routes: routes,
        providerTests: _providerTests,
        favorites: _favoriteModels,
        recentKeys: _recentModels,
        onToggleFavorite: _toggleFavoriteModel,
      ),
    );
    if (!mounted || result == null) return;
    if (!simulate) {
      await _send(
        ManagementRoute.postAiWorkspace,
        body: {'action': 'condition_rule_save', 'condition_rule': result},
      );
      return;
    }
    final call = widget.call;
    if (call == null) return;
    try {
      final data = await call(
        ManagementRoute.postAiPreview,
        body: {'action': 'condition_preview', 'condition_rule': result},
      ) as Map;
      if (!mounted) return;
      final rule = data['match'] as Map?;
      final text = rule == null
          ? strings.aiCondNoMatch
          : [
              rule['name'],
              _name(rule['target_source']),
              rule['target_model'],
            ].whereType<String>().where((v) => v.isNotEmpty).join(' → ');
      await showDialog<void>(
        context: context,
        builder: (d) => AlertDialog(
          title: Text(strings.aiCondSimulate),
          content: Text(text),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(d),
              child: Text(strings.aiClose),
            ),
          ],
        ),
      );
    } catch (e) {
      if (mounted) _updateState(() => _error = advancedToolError(e));
    }
  }

  List<Widget> _routeTopologySections() {
    if (!running || _telemetry == null) return const [];
    final tel = _telemetry!;
    final inFlight = _rows(tel['in_flight']);
    final members = _rows(tel['members']);
    final decisions = _rows(tel['decisions']);
    final strategy = tel['strategy'] as String? ?? 'priority';
    final routeName = (tel['route_name'] as String? ?? '').isNotEmpty
        ? tel['route_name'] as String
        : _name(source);
    final t = AckwrapTokens.of(context);
    final totalHits = members.fold<int>(
      0,
      (sum, m) => sum + ((m['hits'] as num?)?.toInt() ?? 0),
    );

    final clientNodes = <({String name, int activeCount, bool connected})>[];
    final activeByClient = <String, int>{};
    for (final req in inFlight) {
      final c = (req['client'] as String? ?? 'client').trim();
      activeByClient[c] = (activeByClient[c] ?? 0) + 1;
    }
    for (final st in _cliStatuses) {
      final dep = st.dependsOnGateway(_runningPort);
      final active = activeByClient.entries
          .where((e) => e.key.toLowerCase().contains(st.client.id))
          .fold<int>(0, (s, e) => s + e.value);
      if (dep || active > 0) {
        clientNodes.add((
          name: st.client.displayName,
          activeCount: active,
          connected: dep || active > 0,
        ));
      }
    }
    if (clientNodes.isEmpty) {
      for (final e in activeByClient.entries) {
        clientNodes.add((name: e.key, activeCount: e.value, connected: true));
      }
    }
    if (clientNodes.isEmpty) {
      clientNodes.add((
        name: strings.aiClients,
        activeCount: 0,
        connected: false,
      ));
    }

    String strategyLabel(String s) => switch (s) {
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

    String memberStateLabel(_Row m) {
      final state = m['state'] as String? ?? 'ready';
      final cool = (m['cooldown_sec'] as num? ?? 0).toInt();
      return switch (state) {
        'responding' => strings.aiRouteStateResponding,
        'cooldown' => strings.aiRouteStateCooldown(cool),
        'paused' => strings.aiRouteStatePaused,
        'exhausted' => strings.aiRouteStateExhausted,
        'unavailable' => strings.aiRouteStateUnavailable,
        _ => strings.aiRouteStateReady,
      };
    }

    Color memberStateColor(_Row m) => switch (m['state']) {
      'responding' => t.success,
      'cooldown' => t.warning,
      'exhausted' => t.error,
      'unavailable' => t.error,
      'paused' => t.secondary,
      _ => t.accent,
    };

    final treeNodes = _rows(tel['tree']);
    final lastDecision = decisions.isNotEmpty ? decisions.first : null;
    final lastHitPath = List<String>.from(lastDecision?['route_path'] ?? []);

    Widget buildTreeNode(_Row node, int depth) {
      final isRoute = node['kind'] == 'route';
      final children = _rows(node['children']);
      final nodeName = node['name'] as String? ?? '';
      final isLastHit = isRoute
          ? lastHitPath.contains(nodeName)
          : (lastDecision != null &&
                lastDecision['selected_provider'] == nodeName &&
                (lastDecision['selected_model'] == node['model'] ||
                    (node['model'] as String? ?? '').isEmpty) &&
                ((node['account_name'] as String? ?? '').isEmpty ||
                    lastDecision['selected_account'] == node['account_name']));
      final qPct = node['quota_remaining_pct'] as num?;
      return Padding(
        padding: EdgeInsets.only(left: depth * 18.0, top: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 4,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                border: Border.all(color: isLastHit ? t.accentBorder : t.line),
                borderRadius: BorderRadius.circular(t.radiusSmall),
                color: isLastHit ? t.accentWash : t.panelInset(context),
              ),
              child: Wrap(
                spacing: 6,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Icon(
                    isRoute ? Icons.alt_route_rounded : Icons.circle,
                    size: isRoute ? 15 : 8,
                    color: isRoute ? t.accent : memberStateColor(node),
                  ),
                  Text(
                    isRoute
                        ? nodeName
                        : '$nodeName'
                              '${(node['account_name'] as String? ?? '').isNotEmpty ? ' · ${node['account_name']}' : ''}'
                              '${(node['model'] as String? ?? '').isNotEmpty ? ' / ${node['model']}' : ''}',
                    style: isRoute
                        ? Theme.of(context).textTheme.titleSmall
                        : Theme.of(context).textTheme.bodyMedium,
                  ),
                  if (isRoute && (node['strategy'] as String? ?? '').isNotEmpty)
                    _tag(context, strategyLabel(node['strategy'] as String)),
                  if (!isRoute) ...[
                    _tag(
                      context,
                      memberStateLabel(node),
                      active: node['state'] == 'responding' || isLastHit,
                    ),
                    if (qPct != null)
                      _tag(context, strings.aiQuotaRemaining(qPct.round())),
                    if ((node['context_window'] as num? ?? 0) > 0)
                      _tag(
                        context,
                        '${((node['context_window'] as num) / 1000).round()}K ctx',
                      ),
                  ],
                ],
              ),
            ),
            for (final child in children) buildTreeNode(child, depth + 1),
          ],
        ),
      );
    }

    return [
      AdvancedToolSection(
        key: const ValueKey('ai-route-topology-section'),
        title: strings.aiTopologyTitle,
        description: strings.aiTopologyHint,
        actions: [
          _tag(
            context,
            '${strings.aiLiveRequestsTitle}: ${inFlight.length}',
            active: inFlight.isNotEmpty,
          ),
        ],
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 14,
          children: [
            LayoutBuilder(
              builder: (context, constraints) {
                final wide = constraints.maxWidth >= 680;
                final leftCol = Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 8,
                  children: [
                    Text(
                      strings.aiClients,
                      style: Theme.of(context).textTheme.labelMedium
                          ?.copyWith(color: t.secondary),
                    ),
                    for (final c in clientNodes)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          border: Border.all(
                            color: c.activeCount > 0 ? t.accentBorder : t.line,
                          ),
                          borderRadius: BorderRadius.circular(t.radiusSmall),
                          color: c.activeCount > 0
                              ? t.accentWash
                              : t.panelInset(context),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.circle,
                              size: 8,
                              color: c.activeCount > 0
                                  ? t.success
                                  : c.connected
                                  ? t.accent
                                  : t.secondary,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                c.name,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            if (c.activeCount > 0)
                              _tag(context, '${c.activeCount}', active: true),
                          ],
                        ),
                      ),
                  ],
                );

                final centerNode = Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    border: Border.all(color: t.accentBorder),
                    borderRadius: BorderRadius.circular(t.radiusMedium),
                    color: t.accentWash,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 6,
                    children: [
                      Icon(Icons.alt_route_rounded, color: t.accent),
                      Text(
                        routeName,
                        style: Theme.of(context).textTheme.titleSmall,
                        textAlign: TextAlign.center,
                      ),
                      _tag(context, strategyLabel(strategy), active: true),
                    ],
                  ),
                );

                final rightCol = Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 8,
                  children: [
                    Text(
                      '${strings.aiProviders} / ${strings.aiModels}',
                      style: Theme.of(context).textTheme.labelMedium
                          ?.copyWith(color: t.secondary),
                    ),
                    for (final m in members)
                      Container(
                        key: ValueKey('ai-topology-member-${m['seat_key']}'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          border: Border.all(
                            color: m['state'] == 'responding'
                                ? t.success
                                : m['state'] == 'cooldown'
                                ? t.warning
                                : t.line,
                          ),
                          borderRadius: BorderRadius.circular(t.radiusSmall),
                          color: t.panelInset(context),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.circle,
                              size: 8,
                              color: memberStateColor(m),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                '${m['provider_name']}'
                                '${(m['account_name'] as String? ?? '').isNotEmpty ? ' · ${m['account_name']}' : ''}'
                                '${(m['model'] as String? ?? '').isNotEmpty ? ' / ${m['model']}' : ''}',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            if (m['quota_remaining_pct'] is num) ...[
                              const SizedBox(width: 6),
                              _tag(
                                context,
                                strings.aiQuotaRemaining(
                                  (m['quota_remaining_pct'] as num).round(),
                                ),
                              ),
                            ],
                            const SizedBox(width: 6),
                            _tag(
                              context,
                              memberStateLabel(m),
                              active: m['state'] == 'responding',
                            ),
                          ],
                        ),
                      ),
                  ],
                );

                if (!wide) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 10,
                    children: [
                      leftCol,
                      Center(
                        child: Icon(Icons.south_rounded, color: t.secondary),
                      ),
                      centerNode,
                      Center(
                        child: Icon(Icons.south_rounded, color: t.secondary),
                      ),
                      rightCol,
                    ],
                  );
                }

                return CustomPaint(
                  painter: _TopologyLinesPainter(
                    leftCount: clientNodes.length,
                    rightStates: [
                      for (final m in members) m['state'] as String? ?? 'ready',
                    ],
                    accent: t.accent,
                    success: t.success,
                    warning: t.warning,
                    muted: t.line,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Expanded(flex: 3, child: leftCol),
                      const SizedBox(width: 34),
                      Expanded(flex: 2, child: centerNode),
                      const SizedBox(width: 34),
                      Expanded(flex: 4, child: rightCol),
                    ],
                  ),
                );
              },
            ),
            if (treeNodes.isNotEmpty) ...[
              const Divider(height: 1),
              Text(
                strings.aiTopologyTreeTitle,
                style: Theme.of(context).textTheme.titleSmall,
              ),
              for (final root in treeNodes) buildTreeNode(root, 0),
            ],
            if (members.isNotEmpty) ...[
              const Divider(height: 1),
              for (final m in members)
                Builder(
                  builder: (context) {
                    final seatKey = m['seat_key'] as String? ?? '';
                    final hits = (m['hits'] as num? ?? 0).toInt();
                    final failed = (m['failed'] as num? ?? 0).toInt();
                    final share = totalHits > 0 ? hits / totalHits : 0.0;
                    final paused = m['paused'] == true;
                    final avgLat = (m['avg_latency_ms'] as num? ?? 0).toInt();
                    final avgFb = (m['avg_first_byte_ms'] as num? ?? 0).toInt();
                    final routePath = List<String>.from(m['route_path'] ?? []);
                    final qPct = m['quota_remaining_pct'] as num?;
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: 6,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                '${m['provider_name']}'
                                '${(m['account_name'] as String? ?? '').isNotEmpty ? ' · ${m['account_name']}' : ''}'
                                '${(m['model'] as String? ?? '').isNotEmpty ? '  /  ${m['model']}' : ''}',
                                style: Theme.of(context).textTheme.titleSmall,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const SizedBox(width: 8),
                            AckwrapActionButton(
                              key: ValueKey('ai-seat-toggle-$seatKey'),
                              label: paused
                                  ? strings.aiRouteResumeMember
                                  : strings.aiRoutePauseMember,
                              icon: paused
                                  ? Icons.play_arrow_rounded
                                  : Icons.pause_rounded,
                              onPressed: _busy
                                  ? null
                                  : () => _toggleSeatPause(seatKey, !paused),
                            ),
                          ],
                        ),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            if (routePath.length > 1)
                              _tag(context, routePath.join(' › ')),
                            if (qPct != null)
                              _tag(
                                context,
                                strings.aiQuotaRemaining(qPct.round()),
                              ),
                            _tag(
                              context,
                              '${strings.aiRouteHits} $hits'
                              '${totalHits > 0 ? ' (${(share * 100).toStringAsFixed(0)}%)' : ''}',
                            ),
                            if (avgLat > 0) _tag(context, '$avgLat ms'),
                            if (avgFb > 0)
                              _tag(context, '${strings.aiFirstByte} $avgFb ms'),
                            if (failed > 0)
                              _tag(context, '${strings.aiFailed} $failed'),
                          ],
                        ),
                        LinearProgressIndicator(value: share.clamp(0.0, 1.0)),
                      ],
                    );
                  },
                ),
            ],
            if (decisions.isNotEmpty) ...[
              const Divider(height: 1),
              Text(
                strings.aiRouteDecisionsTitle,
                style: Theme.of(context).textTheme.titleSmall,
              ),
              for (final d in decisions.take(8))
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    border: Border.all(color: t.line),
                    borderRadius: BorderRadius.circular(t.radiusSmall),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 4,
                    children: [
                      Row(
                        children: [
                          Text(
                            '${d['status']}',
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: ((d['status'] as num? ?? 0) >= 400)
                                  ? t.error
                                  : t.success,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              '${d['client']}  →  ${d['selected_provider']}'
                              '${(d['selected_account'] as String? ?? '').isNotEmpty ? ' · ${d['selected_account']}' : ''}'
                              ' / ${d['selected_model']}',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          Text(
                            '${d['duration_ms'] ?? 0} ms',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                      if ((d['route_path'] as List? ?? const []).isNotEmpty ||
                          (d['detected_intent'] as String? ?? '').isNotEmpty ||
                          (d['matched_rule'] as String? ?? '').isNotEmpty)
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            if ((d['matched_rule'] as String? ?? '').isNotEmpty)
                              _tag(context, d['matched_rule'] as String),
                            if ((d['detected_intent'] as String? ?? '')
                                .isNotEmpty)
                              _tag(
                                context,
                                _intentLabel(d['detected_intent'] as String),
                              ),
                            if ((d['route_path'] as List? ?? const [])
                                .isNotEmpty)
                              _tag(
                                context,
                                (d['route_path'] as List).join(' › '),
                              ),
                          ],
                        ),
                      if ((d['failover_reason'] as String? ?? '').isNotEmpty)
                        Text(
                          '${strings.aiFailoverReason}: ${d['failover_reason']}',
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(color: t.warning),
                        ),
                      for (final step in List<String>.from(d['steps'] ?? []))
                        Text(
                          '  • $step',
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(color: t.secondary),
                        ),
                    ],
                  ),
                ),
            ],
          ],
        ),
      ),
    ];
  }
}

class _ConditionRuleDialog extends StatefulWidget {
  final _Row? existing;
  final bool simulate;
  const _ConditionRuleDialog({
    required this.existing,
    required this.simulate,
    required this.providers,
    required this.routes,
    required this.providerTests,
    required this.favorites,
    required this.recentKeys,
    required this.onToggleFavorite,
  });

  final List<_Row> providers;
  final List<_Row> routes;
  final Map<String, _Row> providerTests;
  final Set<String> favorites;
  final List<String> recentKeys;
  final ValueChanged<String> onToggleFavorite;

  @override
  State<_ConditionRuleDialog> createState() => _ConditionRuleDialogState();
}

class _ConditionRuleDialogState extends State<_ConditionRuleDialog> {
  final _name = TextEditingController();
  final _minChars = TextEditingController();
  final _timeWindow = TextEditingController();
  final _project = TextEditingController();
  String _client = '';
  String _intent = '';
  final Set<int> _weekdays = {};
  bool _hasImage = false;
  bool _hasReasoning = false;
  bool _isCompact = false;
  AiModelSelection? _target;
  bool _invalid = false;

  static const _intents = [
    '',
    'coding',
    'translation',
    'reasoning',
    'writing',
    'chat',
  ];

  String _weekdayLabel(int day) => switch (day) {
    0 => strings.aiWeekdaySun,
    1 => strings.aiWeekdayMon,
    2 => strings.aiWeekdayTue,
    3 => strings.aiWeekdayWed,
    4 => strings.aiWeekdayThu,
    5 => strings.aiWeekdayFri,
    6 => strings.aiWeekdaySat,
    _ => '$day',
  };

  String _intentLabel(String intent) => switch (intent) {
    'coding' => strings.aiIntentCoding,
    'translation' => strings.aiIntentTranslation,
    'reasoning' => strings.aiIntentReasoning,
    'writing' => strings.aiIntentWriting,
    'chat' => strings.aiIntentChat,
    _ => strings.aiIntentAny,
  };

  @override
  void initState() {
    super.initState();
    final r = widget.existing;
    if (r == null) return;
    _name.text = r['name'] ?? '';
    _client = r['client'] ?? '';
    _intent = r['intent'] ?? '';
    _project.text = r['project'] ?? '';
    _weekdays.addAll(
      (r['weekdays'] as List? ?? const []).map((d) => (d as num).toInt()),
    );
    _minChars.text = '${r['min_context_chars'] ?? 0}';
    _timeWindow.text = r['time_window'] ?? '';
    _hasImage = r['has_image'] == true;
    _hasReasoning = r['has_reasoning'] == true;
    _isCompact = r['is_compact'] == true;
    final id = r['target_source'] as String;
    final route = widget.routes.where((v) => v['id'] == id).firstOrNull;
    final provider = widget.providers.where((v) => v['id'] == id).firstOrNull;
    if (route != null || provider != null) {
      _target = AiModelSelection(
        modelId: r['target_model'] ?? '',
        routeId: route?['id'],
        routeName: route?['name'],
        providerId: provider?['id'],
        providerName: provider?['name'],
      );
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _minChars.dispose();
    _timeWindow.dispose();
    _project.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(
      widget.simulate
          ? strings.aiCondSimulate
          : widget.existing == null
          ? strings.aiCondRuleAdd
          : strings.aiEdit,
    ),
    content: SizedBox(
      width: 500,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 10,
          children: [
            if (_invalid)
              AckwrapNotice(message: strings.aiCondInvalid, isError: true),
            if (widget.simulate)
              Text(strings.aiCondSimulateHint)
            else ...[
              advancedTextField(
                strings.aiName,
                _name,
                key: const ValueKey('ai-cond-name-input'),
                enabled: true,
              ),
              AiModelPickerTrigger(
                key: const ValueKey('ai-cond-target-picker'),
                label: _target?.displayLabel ?? '',
                placeholder: strings.aiPickerSelectModel,
                onTap: () async {
                  final picked = await showAiModelPicker(
                    context,
                    providers: widget.providers,
                    routes: widget.routes,
                    providerTests: widget.providerTests,
                    favorites: widget.favorites,
                    recentKeys: widget.recentKeys,
                    onToggleFavorite: widget.onToggleFavorite,
                    allowRoutes: true,
                    allowCustom: false,
                  );
                  if (picked != null && mounted) {
                    setState(() => _target = picked);
                  }
                },
              ),
            ],
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                AckwrapChoice(
                  label: strings.aiPresetAll,
                  selected: _client.isEmpty,
                  onPressed: () => setState(() => _client = ''),
                ),
                for (final c in AiCliClient.values)
                  AckwrapChoice(
                    label: c.displayName,
                    selected: _client == c.id,
                    onPressed: () => setState(() => _client = c.id),
                  ),
              ],
            ),
            CheckboxListTile(
              key: const ValueKey('ai-cond-image-check'),
              contentPadding: EdgeInsets.zero,
              value: _hasImage,
              onChanged: (v) => setState(() => _hasImage = v == true),
              title: Text(strings.aiCondHasImage),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: _hasReasoning,
              onChanged: (v) => setState(() => _hasReasoning = v == true),
              title: Text(strings.aiCondHasReasoning),
            ),
            CheckboxListTile(
              key: const ValueKey('ai-cond-compact-check'),
              contentPadding: EdgeInsets.zero,
              value: _isCompact,
              onChanged: (v) => setState(() => _isCompact = v == true),
              title: Text(strings.aiCondIsCompact),
            ),
            AckwrapFormColumns(
              columns: 2,
              children: [
                advancedTextField(
                  widget.simulate
                      ? strings.aiCondSampleChars
                      : strings.aiCondMinChars,
                  _minChars,
                  hint: '100000',
                  enabled: true,
                  keyboardType: TextInputType.number,
                ),
                advancedTextField(
                  widget.simulate
                      ? strings.aiCondSampleTime
                      : strings.aiCondTimeWindow,
                  _timeWindow,
                  hint: widget.simulate ? '14:30' : '00:00-08:00',
                  enabled: true,
                ),
              ],
            ),
            Text(
              strings.aiCondWeekdays,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final day in [1, 2, 3, 4, 5, 6, 0])
                  AckwrapChoice(
                    key: ValueKey('ai-cond-weekday-$day'),
                    label: _weekdayLabel(day),
                    selected: _weekdays.contains(day),
                    onPressed: () {
                      setState(() {
                        if (!_weekdays.add(day)) _weekdays.remove(day);
                      });
                    },
                  ),
              ],
            ),
            advancedTextField(
              strings.aiCondProject,
              _project,
              key: const ValueKey('ai-cond-project-input'),
              hint: 'ackrun',
              enabled: true,
            ),
            Text(
              strings.aiCondIntent,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final intent in _intents)
                  AckwrapChoice(
                    key: ValueKey(
                      'ai-cond-intent-${intent.isEmpty ? 'any' : intent}',
                    ),
                    label: _intentLabel(intent),
                    selected: _intent == intent,
                    onPressed: () => setState(() => _intent = intent),
                  ),
              ],
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(strings.aiCancel),
      ),
      FilledButton(
        key: const ValueKey('ai-cond-save-submit'),
        onPressed: () {
          final n = _name.text.trim();
          final target = _target;
          final minC = _minChars.text.trim().isEmpty
              ? 0
              : int.tryParse(_minChars.text.trim());
          final time = _timeWindow.text.trim();
          final timeParts = time.split('-');
          if ((!widget.simulate && (n.isEmpty || target == null)) ||
              minC == null ||
              minC < 0 ||
              minC > 10000000 ||
              (time.isNotEmpty &&
                  (timeParts.length != (widget.simulate ? 1 : 2) ||
                      timeParts.any(
                        (p) =>
                            !RegExp(r'^([01][0-9]|2[0-3]):[0-5][0-9]$')
                                .hasMatch(p),
                      )))) {
            setState(() => _invalid = true);
            return;
          }
          Navigator.pop(context, <String, Object?>{
            if (widget.existing != null) 'id': widget.existing!['id'],
            'name': n,
            'enabled': widget.existing?['enabled'] ?? true,
            'client': _client,
            'has_image': _hasImage,
            'has_reasoning': _hasReasoning,
            'is_compact': _isCompact,
            'min_context_chars': minC,
            'time_window': _timeWindow.text.trim(),
            if (_weekdays.isNotEmpty) 'weekdays': (_weekdays.toList()..sort()),
            if (_project.text.trim().isNotEmpty)
              'project': _project.text.trim(),
            if (_intent.isNotEmpty) 'intent': _intent,
            if (target != null) ...{
              'target_source': target.routeId ?? target.providerId,
              'target_model': target.isRoute ? '' : target.modelId,
            },
          });
        },
        child: Text(widget.simulate ? strings.aiCondSimulate : strings.aiSave),
      ),
    ],
  );
}

class _TopologyLinesPainter extends CustomPainter {
  const _TopologyLinesPainter({
    required this.leftCount,
    required this.rightStates,
    required this.accent,
    required this.success,
    required this.warning,
    required this.muted,
  });

  final int leftCount;
  final List<String> rightStates;
  final Color accent;
  final Color success;
  final Color warning;
  final Color muted;

  @override
  void paint(Canvas canvas, Size size) {
    final centerY = size.height / 2;
    final leftEndX = size.width * (3 / 9.2);
    final midStartX = size.width * (3.5 / 9.2);
    final midEndX = size.width * (5.6 / 9.2);
    final rightStartX = size.width * (6.1 / 9.2);

    final leftPaint = Paint()
      ..color = accent.withValues(alpha: 0.45)
      ..strokeWidth = 1.6
      ..style = PaintingStyle.stroke;

    for (var i = 0; i < leftCount; i++) {
      final y = size.height * (i + 1) / (leftCount + 1);
      final p = Path()
        ..moveTo(leftEndX, y)
        ..cubicTo(
          (leftEndX + midStartX) / 2,
          y,
          (leftEndX + midStartX) / 2,
          centerY,
          midStartX,
          centerY,
        );
      canvas.drawPath(p, leftPaint);
    }

    final rCount = rightStates.length;
    for (var i = 0; i < rCount; i++) {
      final y = size.height * (i + 1) / (rCount + 1);
      final state = rightStates[i];
      final color = switch (state) {
        'responding' => success,
        'cooldown' => warning,
        'paused' => muted,
        _ => accent.withValues(alpha: 0.5),
      };
      final paint = Paint()
        ..color = color
        ..strokeWidth = state == 'responding' ? 2.4 : 1.5
        ..style = PaintingStyle.stroke;
      final p = Path()
        ..moveTo(midEndX, centerY)
        ..cubicTo(
          (midEndX + rightStartX) / 2,
          centerY,
          (midEndX + rightStartX) / 2,
          y,
          rightStartX,
          y,
        );
      canvas.drawPath(p, paint);
    }
  }

  @override
  bool shouldRepaint(_TopologyLinesPainter oldDelegate) =>
      oldDelegate.leftCount != leftCount ||
      oldDelegate.rightStates.length != rightStates.length;
}

class _AiIntentRoutingCard extends StatefulWidget {
  const _AiIntentRoutingCard({
    required this.intentConfig,
    required this.providers,
    required this.routes,
    required this.providerTests,
    required this.favorites,
    required this.recentKeys,
    required this.onToggleFavorite,
    required this.busy,
    required this.onSave,
  });

  final _Row intentConfig;
  final List<_Row> providers;
  final List<_Row> routes;
  final Map<String, _Row> providerTests;
  final Set<String> favorites;
  final List<String> recentKeys;
  final ValueChanged<String> onToggleFavorite;
  final bool busy;
  final Future<bool> Function(Map<String, Object?> cfg) onSave;

  @override
  State<_AiIntentRoutingCard> createState() => _AiIntentRoutingCardState();
}

class _AiIntentRoutingCardState extends State<_AiIntentRoutingCard> {
  static const _intentKeys = [
    'coding',
    'translation',
    'reasoning',
    'writing',
    'chat',
  ];

  bool _enabled = false;
  String _mode = 'heuristic';
  String _classifierSource = '';
  String _classifierModel = '';
  final _timeoutCtrl = TextEditingController(text: '2500');
  final Map<String, String> _targets = {};
  bool _dirty = false;

  @override
  void initState() {
    super.initState();
    _syncFromWidget();
  }

  @override
  void didUpdateWidget(covariant _AiIntentRoutingCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_dirty) _syncFromWidget();
  }

  void _syncFromWidget() {
    final c = widget.intentConfig;
    _enabled = c['enabled'] == true;
    final mode = (c['mode'] as String? ?? '').trim();
    _mode = mode.isEmpty ? 'heuristic' : mode;
    _classifierSource = c['classifier_source'] as String? ?? '';
    _classifierModel = c['classifier_model'] as String? ?? '';
    final ms = (c['timeout_ms'] as num? ?? 2500).toInt();
    _timeoutCtrl.text = '${ms > 0 ? ms : 2500}';
    _targets.clear();
    if (c['intent_targets'] is Map) {
      for (final e in (c['intent_targets'] as Map).entries) {
        if (e.key is String &&
            e.value is String &&
            (e.value as String).isNotEmpty) {
          _targets[e.key as String] = e.value as String;
        }
      }
    }
  }

  @override
  void dispose() {
    _timeoutCtrl.dispose();
    super.dispose();
  }

  String _intentName(String k) => switch (k) {
    'coding' => strings.aiIntentCoding,
    'translation' => strings.aiIntentTranslation,
    'reasoning' => strings.aiIntentReasoning,
    'writing' => strings.aiIntentWriting,
    _ => strings.aiIntentChat,
  };

  String _sourceLabel(String id) {
    if (id.isEmpty) return strings.aiIntentAny;
    for (final r in widget.routes) {
      if (r['id'] == id) return r['name'] as String? ?? id;
    }
    for (final p in widget.providers) {
      if (p['id'] == id) return p['name'] as String? ?? id;
    }
    return id;
  }

  @override
  Widget build(BuildContext context) {
    final sources = [
      for (final r in widget.routes)
        (
          id: r['id'] as String,
          label: '${strings.aiNestedGroupTag} · ${r['name']}',
        ),
      for (final p in widget.providers)
        if (p['enabled'] == true)
          (id: p['id'] as String, label: p['name'] as String),
    ];
    return AdvancedToolSection(
      key: const ValueKey('ai-intent-routing-section'),
      title: strings.aiIntentTitle,
      description: strings.aiIntentHint,
      actions: [
        AckwrapActionButton(
          key: const ValueKey('ai-intent-save'),
          label: strings.aiSave,
          icon: Icons.save_outlined,
          variant: AckwrapButtonVariant.primary,
          onPressed: widget.busy
              ? null
              : () async {
                  final timeout =
                      int.tryParse(_timeoutCtrl.text.trim()) ?? 2500;
                  final saved = await widget.onSave({
                    'enabled': _enabled,
                    'mode': _mode,
                    if (_classifierSource.isNotEmpty)
                      'classifier_source': _classifierSource,
                    if (_classifierModel.isNotEmpty)
                      'classifier_model': _classifierModel,
                    'timeout_ms': timeout.clamp(200, 10000),
                    'intent_targets': Map<String, String>.from(_targets),
                  });
                  if (mounted && saved) setState(() => _dirty = false);
                },
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          SwitchListTile(
            key: const ValueKey('ai-intent-enable-switch'),
            contentPadding: EdgeInsets.zero,
            value: _enabled,
            onChanged: widget.busy
                ? null
                : (v) => setState(() {
                    _enabled = v;
                    _dirty = true;
                  }),
            title: Text(strings.aiIntentEnable),
          ),
          if (_enabled) ...[
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                AckwrapChoice(
                  key: const ValueKey('ai-intent-mode-heuristic'),
                  label: strings.aiIntentModeHeuristic,
                  selected: _mode != 'llm',
                  onPressed: () => setState(() {
                    _mode = 'heuristic';
                    _dirty = true;
                  }),
                ),
                AckwrapChoice(
                  key: const ValueKey('ai-intent-mode-llm'),
                  label: strings.aiIntentModeLlm,
                  selected: _mode == 'llm',
                  onPressed: () => setState(() {
                    _mode = 'llm';
                    _dirty = true;
                  }),
                ),
              ],
            ),
            if (_mode == 'llm')
              AckwrapFormColumns(
                columns: 2,
                children: [
                  AiModelPickerTrigger(
                    label: _classifierModel.isNotEmpty
                        ? '${_sourceLabel(_classifierSource)} / $_classifierModel'
                        : '',
                    placeholder: strings.aiIntentClassifier,
                    onTap: () async {
                      final picked = await showAiModelPicker(
                        context,
                        providers: widget.providers,
                        routes: const [],
                        providerTests: widget.providerTests,
                        favorites: widget.favorites,
                        recentKeys: widget.recentKeys,
                        onToggleFavorite: widget.onToggleFavorite,
                        allowRoutes: false,
                        allowCustom: false,
                      );
                      if (picked != null &&
                          picked.providerId != null &&
                          mounted) {
                        setState(() {
                          _classifierSource = picked.providerId!;
                          _classifierModel = picked.modelId;
                          _dirty = true;
                        });
                      }
                    },
                  ),
                  advancedTextField(
                    strings.aiIntentTimeout,
                    _timeoutCtrl,
                    enabled: !widget.busy,
                    keyboardType: TextInputType.number,
                  ),
                ],
              ),
            Text(
              strings.aiIntentTargets,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            for (final intent in _intentKeys)
              Row(
                children: [
                  SizedBox(width: 96, child: Text(_intentName(intent))),
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      key: ValueKey('ai-intent-target-$intent'),
                      initialValue: sources.any((s) => s.id == _targets[intent])
                          ? _targets[intent]
                          : '',
                      isExpanded: true,
                      items: [
                        DropdownMenuItem<String>(
                          value: '',
                          child: Text(strings.aiIntentAny),
                        ),
                        for (final s in sources)
                          DropdownMenuItem<String>(
                            value: s.id,
                            child: Text(
                              s.label,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: widget.busy
                          ? null
                          : (val) => setState(() {
                              if (val == null || val.isEmpty) {
                                _targets.remove(intent);
                              } else {
                                _targets[intent] = val;
                              }
                              _dirty = true;
                            }),
                    ),
                  ),
                ],
              ),
          ],
        ],
      ),
    );
  }
}

class _RouteSimulatorDialog extends StatefulWidget {
  const _RouteSimulatorDialog({
    required this.providers,
    required this.routes,
    required this.simulate,
  });

  final List<_Row> providers;
  final List<_Row> routes;
  final Future<_Row> Function(Map<String, Object?> payload) simulate;

  @override
  State<_RouteSimulatorDialog> createState() => _RouteSimulatorDialogState();
}

class _RouteSimulatorDialogState extends State<_RouteSimulatorDialog> {
  final _project = TextEditingController();
  final _prompt = TextEditingController();
  final _chars = TextEditingController();
  final _time = TextEditingController();
  final _sessionId = TextEditingController();
  final _requestedModel = TextEditingController();
  String _source = '';
  String _client = '';
  int? _weekday;
  bool _hasImage = false;
  bool _hasReasoning = false;
  bool _isCompact = false;
  bool _running = false;
  String? _error;
  _Row? _result;

  @override
  void dispose() {
    _project.dispose();
    _prompt.dispose();
    _sessionId.dispose();
    _requestedModel.dispose();
    _chars.dispose();
    _time.dispose();
    super.dispose();
  }

  String _weekdayLabel(int day) => switch (day) {
    0 => strings.aiWeekdaySun,
    1 => strings.aiWeekdayMon,
    2 => strings.aiWeekdayTue,
    3 => strings.aiWeekdayWed,
    4 => strings.aiWeekdayThu,
    5 => strings.aiWeekdayFri,
    6 => strings.aiWeekdaySat,
    _ => '$day',
  };

  Future<void> _run() async {
    setState(() {
      _running = true;
      _error = null;
    });
    try {
      final chars = int.tryParse(_chars.text.trim()) ?? 0;
      final out = await widget.simulate({
        if (_source.isNotEmpty) 'source': _source,
        if (_sessionId.text.trim().isNotEmpty)
          'session_id': _sessionId.text.trim(),
        if (_requestedModel.text.trim().isNotEmpty)
          'requested_model': _requestedModel.text.trim(),
        if (_client.isNotEmpty) 'client': _client,
        if (_project.text.trim().isNotEmpty) 'project': _project.text.trim(),
        if (_prompt.text.trim().isNotEmpty) 'sample_text': _prompt.text.trim(),
        'has_image': _hasImage,
        'has_reasoning': _hasReasoning,
        'is_compact': _isCompact,
        if (chars > 0) 'context_chars': chars,
        if (_time.text.trim().isNotEmpty) 'time_hm': _time.text.trim(),
        if (_weekday != null) ...{'has_weekday': true, 'weekday': _weekday},
      });
      if (!mounted) return;
      setState(() {
        _result = out['simulation'] is Map
            ? _Row.from(out['simulation'] as Map)
            : out;
      });
    } catch (e) {
      if (mounted) setState(() => _error = advancedToolError(e));
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final entries = [
      (id: '', label: strings.aiSimAutomatic),
      for (final r in widget.routes)
        (
          id: r['id'] as String,
          label: '${strings.aiNestedGroupTag} · ${r['name']}',
        ),
      for (final p in widget.providers)
        if (p['enabled'] == true)
          (id: p['id'] as String, label: p['name'] as String),
    ];
    final candidates = _rows(_result?['candidates']);
    final fallbackPath = List<String>.from(_result?['fallback_path'] ?? []);
    final steps = List<String>.from(_result?['steps'] ?? []);

    return AlertDialog(
      title: Text(strings.aiRouteSimTitle),
      content: SizedBox(
        width: 580,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 10,
            children: [
              Text(
                strings.aiRouteSimHint,
                style: Theme.of(context).textTheme.bodySmall,
              ),
              if (_error != null)
                AckwrapNotice(message: _error!, isError: true),
              if (entries.isNotEmpty)
                DropdownButtonFormField<String>(
                  key: const ValueKey('ai-sim-source'),
                  initialValue: entries.any((e) => e.id == _source)
                      ? _source
                      : entries.first.id,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: strings.aiRouteSimSource,
                  ),
                  items: [
                    for (final e in entries)
                      DropdownMenuItem(
                        value: e.id,
                        child: Text(e.label, overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: _running
                      ? null
                      : (v) {
                          if (v != null) setState(() => _source = v);
                        },
                ),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  AckwrapChoice(
                    label: strings.aiPresetAll,
                    selected: _client.isEmpty,
                    onPressed: () => setState(() => _client = ''),
                  ),
                  for (final c in AiCliClient.values)
                    AckwrapChoice(
                      label: c.displayName,
                      selected: _client == c.id,
                      onPressed: () => setState(() => _client = c.id),
                    ),
                ],
              ),
              AckwrapFormColumns(
                columns: 2,
                children: [
                  advancedTextField(
                    strings.aiSimSession,
                    _sessionId,
                    key: const ValueKey('ai-sim-session'),
                    enabled: !_running,
                  ),
                  advancedTextField(
                    strings.aiSimModel,
                    _requestedModel,
                    key: const ValueKey('ai-sim-model'),
                    enabled: !_running,
                  ),
                  advancedTextField(
                    strings.aiCondProject,
                    _project,
                    key: const ValueKey('ai-sim-project'),
                    hint: 'ackrun',
                    enabled: !_running,
                  ),
                  advancedTextField(
                    strings.aiCondSampleChars,
                    _chars,
                    key: const ValueKey('ai-sim-chars'),
                    hint: '40000',
                    enabled: !_running,
                    keyboardType: TextInputType.number,
                  ),
                ],
              ),
              AckwrapFormColumns(
                columns: 2,
                children: [
                  advancedTextField(
                    strings.aiCondSampleTime,
                    _time,
                    hint: '14:30',
                    enabled: !_running,
                  ),
                  Wrap(
                    spacing: 4,
                    runSpacing: 4,
                    children: [
                      for (final day in [1, 2, 3, 4, 5, 6, 0])
                        AckwrapChoice(
                          label: _weekdayLabel(day),
                          selected: _weekday == day,
                          onPressed: () => setState(
                            () => _weekday = _weekday == day ? null : day,
                          ),
                        ),
                    ],
                  ),
                ],
              ),
              advancedTextField(
                strings.aiRouteSimPrompt,
                _prompt,
                key: const ValueKey('ai-sim-prompt'),
                lines: 2,
                enabled: !_running,
              ),
              Wrap(
                spacing: 12,
                children: [
                  FilterChip(
                    label: Text(strings.aiCondHasImage),
                    selected: _hasImage,
                    onSelected: _running
                        ? null
                        : (v) => setState(() => _hasImage = v),
                  ),
                  FilterChip(
                    label: Text(strings.aiCondHasReasoning),
                    selected: _hasReasoning,
                    onSelected: _running
                        ? null
                        : (v) => setState(() => _hasReasoning = v),
                  ),
                  FilterChip(
                    key: const ValueKey('ai-sim-compact-chip'),
                    label: Text(strings.aiCondIsCompact),
                    selected: _isCompact,
                    onSelected: _running
                        ? null
                        : (v) => setState(() => _isCompact = v),
                  ),
                ],
              ),
              if (_result != null) ...[
                const Divider(height: 1),
                if (_result!['error'] == 'all_paused')
                  AckwrapNotice(
                    message: strings.aiRouteSimAllPaused,
                    isError: true,
                  ),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    if ((_result!['effective_route'] as String? ?? '')
                        .isNotEmpty)
                      _tag(
                        context,
                        '${_result!['effective_route']} · ${_result!['strategy'] ?? ''}',
                        active: true,
                      ),
                    if ((_result!['matched_rule'] as String? ?? '').isNotEmpty)
                      _tag(context, 'rule: ${_result!['matched_rule']}'),
                    if ((_result!['detected_intent'] as String? ?? '')
                        .isNotEmpty)
                      _tag(context, 'intent: ${_result!['detected_intent']}'),
                    if (_result!['intent_source'] == 'heuristic_preview')
                      _tag(context, strings.aiSimLocalPreview),
                    if ((_result!['estimated_tokens'] as num? ?? 0) > 0)
                      _tag(context, '~${_result!['estimated_tokens']} tokens'),
                  ],
                ),
                if (fallbackPath.isNotEmpty) ...[
                  Text(
                    strings.aiRouteSimFallback,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      for (final (i, label) in fallbackPath.indexed) ...[
                        if (i > 0)
                          const Icon(Icons.arrow_forward_rounded, size: 15),
                        _tag(context, '${i + 1}. $label', active: i == 0),
                      ],
                    ],
                  ),
                ],
                if (candidates.isNotEmpty) ...[
                  Text(
                    strings.aiRouteSimCandidates,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  for (final c in candidates)
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        border: Border.all(
                          color: c['selected'] == true
                              ? t.accentBorder
                              : c['eliminated'] == true
                              ? t.error
                              : t.line,
                        ),
                        borderRadius: BorderRadius.circular(t.radiusSmall),
                        color: c['selected'] == true
                            ? t.accentWash
                            : t.panelInset(context),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: 4,
                        children: [
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              _tag(
                                context,
                                c['eliminated'] == true
                                    ? strings.aiRouteSimEliminated
                                    : c['selected'] == true
                                    ? '#1 ${strings.aiRouteSimSelected}'
                                    : '#${c['rank']}',
                                active: c['selected'] == true,
                              ),
                              Text(
                                '${c['provider_name']}'
                                '${(c['account_name'] as String? ?? '').isNotEmpty ? ' · ${c['account_name']}' : ''}'
                                '${(c['model'] as String? ?? '').isNotEmpty ? ' / ${c['model']}' : ''}',
                                style: Theme.of(context).textTheme.titleSmall,
                              ),
                              if (c['quota_remaining_pct'] is num)
                                _tag(
                                  context,
                                  strings.aiQuotaRemaining(
                                    (c['quota_remaining_pct'] as num).round(),
                                  ),
                                ),
                              if ((c['api_format'] as String? ?? '').isNotEmpty)
                                _tag(context, 'api:${c['api_format']}'),
                              if ((c['context_window'] as num? ?? 0) > 0)
                                _tag(
                                  context,
                                  '${((c['context_window'] as num) / 1000).round()}K ctx',
                                ),
                            ],
                          ),
                          if ((c['route_path'] as List? ?? const []).isNotEmpty)
                            Text(
                              (c['route_path'] as List).join(' › '),
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          Text(
                            '${c['state'] ?? ''} · ${c['reason'] ?? ''}',
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(
                                  color: c['eliminated'] == true
                                      ? t.error
                                      : t.secondary,
                                ),
                          ),
                        ],
                      ),
                    ),
                ],
                if (steps.isNotEmpty)
                  for (final step in steps)
                    Text(
                      '  • $step',
                      style: Theme.of(context).textTheme.bodySmall
                          ?.copyWith(color: t.secondary),
                    ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _running ? null : () => Navigator.pop(context),
          child: Text(strings.aiClose),
        ),
        FilledButton(
          key: const ValueKey('ai-sim-run-btn'),
          onPressed: _running ? null : _run,
          child: Text(strings.aiRouteSimRun),
        ),
      ],
    );
  }
}
