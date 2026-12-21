part of 'ai_workbench_page.dart';

extension _RouteTopologyView on _AiWorkbenchPageState {
  _Row? get _telemetry =>
      _status['telemetry'] is Map ? _Row.from(_status['telemetry'] as Map) : null;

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
                      _tag(
                        context,
                        '${r['elapsed_ms'] ?? 0} ms',
                        active: true,
                      ),
                    ],
                  ),
              ],
            ),
    );
  }

  Future<void> _toggleSeatPause(String seatKey, bool nextPaused) async {
    await _send(
      ManagementRoute.postAiWorkspace,
      body: {
        'action': 'route_seat_pause',
        'id': seatKey,
        'paused': nextPaused,
      },
    );
  }

  List<_Row> get _conditionRules => _rows(workspaceSettings['condition_rules']);

  Widget _conditionRulesSection() {
    final t = AckwrapTokens.of(context);
    return AdvancedToolSection(
      key: const ValueKey('ai-condition-rules-section'),
      title: strings.aiCondRulesTitle,
      description: strings.aiCondRulesHint,
      actions: [
        AckwrapActionButton(
          key: const ValueKey('ai-cond-rule-add'),
          label: strings.aiCondRuleAdd,
          icon: Icons.add,
          variant: AckwrapButtonVariant.primary,
          onPressed: _busy || providers.isEmpty ? null : _openConditionRuleDialog,
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          if (_conditionRules.isEmpty) Text(strings.aiCondRulesEmpty),
          for (final r in _conditionRules)
            Container(
              key: ValueKey('ai-cond-rule-${r['id']}'),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                border: Border.all(color: t.line),
                borderRadius: BorderRadius.circular(t.radiusSmall),
              ),
              child: Row(
                children: [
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
                          r['name'] as String? ?? '',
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
                            if ((r['min_context_chars'] as num? ?? 0) > 0)
                              _tag(
                                context,
                                '≥ ${_count(r['min_context_chars'] as num)} chars',
                              ),
                            if ((r['time_window'] as String? ?? '').isNotEmpty)
                              _tag(context, r['time_window'] as String),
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

  Future<void> _openConditionRuleDialog() async {
    final result = await showDialog<Map<String, Object?>>(
      context: context,
      builder: (_) => _ConditionRuleDialog(
        providers: providers,
        routes: routes,
        providerTests: _providerTests,
        favorites: _favoriteModels,
        recentKeys: _recentModels,
        onToggleFavorite: _toggleFavoriteModel,
      ),
    );
    if (mounted && result != null) {
      await _send(
        ManagementRoute.postAiWorkspace,
        body: {'action': 'condition_rule_save', 'condition_rule': result},
      );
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
      final active =
          activeByClient.entries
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
      _ => s,
    };

    String memberStateLabel(_Row m) {
      final state = m['state'] as String? ?? 'ready';
      final cool = (m['cooldown_sec'] as num? ?? 0).toInt();
      return switch (state) {
        'responding' => strings.aiRouteStateResponding,
        'cooldown' => strings.aiRouteStateCooldown(cool),
        'paused' => strings.aiRouteStatePaused,
        _ => strings.aiRouteStateReady,
      };
    }

    Color memberStateColor(_Row m) => switch (m['state']) {
      'responding' => t.success,
      'cooldown' => t.warning,
      'paused' => t.secondary,
      _ => t.accent,
    };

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
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        color: t.secondary,
                      ),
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
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        color: t.secondary,
                      ),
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
                                '${(m['model'] as String? ?? '').isNotEmpty ? ' / ${m['model']}' : ''}',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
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
                      Center(child: Icon(Icons.south_rounded, color: t.secondary)),
                      centerNode,
                      Center(child: Icon(Icons.south_rounded, color: t.secondary)),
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
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: 6,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                '${m['provider_name']}'
                                '${(m['model'] as String? ?? '').isNotEmpty ? '  /  ${m['model']}' : ''}',
                                style: Theme.of(context).textTheme.titleSmall,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            _tag(
                              context,
                              '${strings.aiRouteHits} $hits'
                              '${totalHits > 0 ? ' (${(share * 100).toStringAsFixed(0)}%)' : ''}',
                            ),
                            if (avgLat > 0) ...[
                              const SizedBox(width: 6),
                              _tag(context, '$avgLat ms'),
                            ],
                            if (avgFb > 0) ...[
                              const SizedBox(width: 6),
                              _tag(context, '${strings.aiFirstByte} $avgFb ms'),
                            ],
                            if (failed > 0) ...[
                              const SizedBox(width: 6),
                              _tag(context, '${strings.aiFailed} $failed'),
                            ],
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
                              '${d['client']}  →  ${d['selected_provider']} / ${d['selected_model']}',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          Text(
                            '${d['duration_ms'] ?? 0} ms',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                      if ((d['failover_reason'] as String? ?? '').isNotEmpty)
                        Text(
                          '${strings.aiFailoverReason}: ${d['failover_reason']}',
                          style: Theme.of(
                            context,
                          ).textTheme.bodySmall?.copyWith(color: t.warning),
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
  const _ConditionRuleDialog({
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
  String _client = '';
  bool _hasImage = false;
  bool _hasReasoning = false;
  AiModelSelection? _target;

  @override
  void dispose() {
    _name.dispose();
    _minChars.dispose();
    _timeWindow.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(strings.aiCondRuleAdd),
    content: SizedBox(
      width: 500,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 10,
          children: [
            advancedTextField(
              strings.aiName,
              _name,
              key: const ValueKey('ai-cond-name-input'),
              enabled: true,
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
            AckwrapFormColumns(
              columns: 2,
              children: [
                advancedTextField(
                  strings.aiCondMinChars,
                  _minChars,
                  hint: '100000',
                  enabled: true,
                  keyboardType: TextInputType.number,
                ),
                advancedTextField(
                  strings.aiCondTimeWindow,
                  _timeWindow,
                  hint: '00:00-08:00',
                  enabled: true,
                ),
              ],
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
          if (n.isEmpty || target == null) return;
          final src = target.isRoute
              ? target.routeId!
              : (target.providerId ?? '');
          if (src.isEmpty) return;
          final minC = int.tryParse(_minChars.text.trim()) ?? 0;
          Navigator.pop(context, <String, Object?>{
            'name': n,
            'enabled': true,
            'client': _client,
            'has_image': _hasImage,
            'has_reasoning': _hasReasoning,
            'min_context_chars': minC < 0 ? 0 : minC,
            'time_window': _timeWindow.text.trim(),
            'target_source': src,
            'target_model': target.isRoute ? '' : target.modelId,
          });
        },
        child: Text(strings.aiSave),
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
