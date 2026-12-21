part of 'ai_workbench_page.dart';

enum _UsageDimension { client, model, provider, route }

class _AiBudgetAndCacheCard extends StatelessWidget {
  const _AiBudgetAndCacheCard({
    required this.days,
    required this.settings,
  });

  final List<_Row> days;
  final _Row settings;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final now = DateTime.now();
    final todayKey = _date(now);
    final monthPrefix = todayKey.substring(0, 7);

    num todaySpent = 0;
    num monthSpent = 0;
    num totalInput = 0;
    num totalCacheRead = 0;
    num totalCacheWrite = 0;
    num totalCost = 0;

    for (final d in days) {
      final day = d['day'] as String? ?? '';
      final cost = d['cost'] as num? ?? 0;
      if (day == todayKey) todaySpent += cost;
      if (day.startsWith(monthPrefix)) monthSpent += cost;
      totalInput += d['input_tokens'] as num? ?? 0;
      totalCacheRead += d['cache_read_tokens'] as num? ?? 0;
      totalCacheWrite += d['cache_write_tokens'] as num? ?? 0;
      totalCost += cost;
    }

    final dailyBudget = (settings['daily_budget_usd'] as num? ?? 0).toDouble();
    final monthlyBudget = (settings['monthly_budget_usd'] as num? ?? 0)
        .toDouble();
    final daysInMonth = DateTime(now.year, now.month + 1, 0).day;
    final projectedMonth = now.day > 0
        ? (monthSpent / now.day) * daysInMonth
        : 0.0;

    final cacheBase = totalInput + totalCacheRead;
    final cacheHitRate = cacheBase > 0 ? (totalCacheRead * 100 / cacheBase) : 0;
    // Rough savings estimate when cache hits avoid full input cost.
    final avgPerToken = totalInput > 0 && totalCost > 0
        ? (totalCost / (totalInput + totalCacheRead))
        : 0.0;
    final estimatedSavings = totalCacheRead * avgPerToken * 0.75;

    return AdvancedToolSection(
      key: const ValueKey('ai-budget-cache-card'),
      title: strings.aiBudgetCacheTitle,
      description: strings.aiBudgetCacheHint,
      actions: const [],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          Wrap(
            spacing: 24,
            runSpacing: 10,
            children: [
              _metricCol(context, t, strings.aiTodaySpent, _cost(todaySpent)),
              _metricCol(context, t, strings.aiMonthSpent, _cost(monthSpent)),
              _metricCol(
                context,
                t,
                strings.aiProjectedMonth,
                _cost(projectedMonth),
              ),
              _metricCol(
                context,
                t,
                strings.aiCacheHitRate,
                cacheBase > 0 ? '${cacheHitRate.toStringAsFixed(1)}%' : '—',
              ),
              _metricCol(
                context,
                t,
                strings.aiCacheReadWrite,
                'R ${_count(totalCacheRead)} / W ${_count(totalCacheWrite)}',
              ),
              if (estimatedSavings > 0.0001)
                _metricCol(
                  context,
                  t,
                  strings.aiCacheSavings,
                  _cost(estimatedSavings),
                ),
            ],
          ),
          if (dailyBudget > 0) ...[
            Row(
              children: [
                Expanded(child: Text(strings.aiDailyBudgetProgress)),
                Text(
                  '${_cost(todaySpent)} / ${_cost(dailyBudget)} (${(todaySpent * 100 / dailyBudget).toStringAsFixed(0)}%)',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
            LinearProgressIndicator(
              value: (todaySpent / dailyBudget).clamp(0.0, 1.0).toDouble(),
              color: todaySpent >= dailyBudget ? t.error : t.accent,
            ),
          ],
          if (monthlyBudget > 0) ...[
            Row(
              children: [
                Expanded(child: Text(strings.aiMonthlyBudgetProgress)),
                Text(
                  '${_cost(monthSpent)} / ${_cost(monthlyBudget)} (${(monthSpent * 100 / monthlyBudget).toStringAsFixed(0)}%)',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
            LinearProgressIndicator(
              value: (monthSpent / monthlyBudget).clamp(0.0, 1.0).toDouble(),
              color: monthSpent >= monthlyBudget ? t.error : t.accent,
            ),
          ],
        ],
      ),
    );
  }

  Widget _metricCol(
    BuildContext context,
    AckwrapTokens t,
    String label,
    String value,
  ) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: 3,
    children: [
      Text(
        label,
        style: Theme.of(
          context,
        ).textTheme.bodySmall?.copyWith(color: t.secondary),
      ),
      Text(
        value,
        style: Theme.of(
          context,
        ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
      ),
    ],
  );
}

class _AiDimensionBreakdown extends StatefulWidget {
  const _AiDimensionBreakdown({
    required this.history,
    required this.onDrillDown,
  });

  final _Row history;
  final ValueChanged<String> onDrillDown;

  @override
  State<_AiDimensionBreakdown> createState() => _AiDimensionBreakdownState();
}

class _AiDimensionBreakdownState extends State<_AiDimensionBreakdown> {
  _UsageDimension _dim = _UsageDimension.model;

  List<_Row> _rowsFor(_UsageDimension d) {
    final key = switch (d) {
      _UsageDimension.client => 'by_client',
      _UsageDimension.model => 'by_model',
      _UsageDimension.provider => 'by_provider',
      _UsageDimension.route => 'by_route',
    };
    final serverRows = _rows(widget.history[key]);
    if (serverRows.isNotEmpty) return serverRows;

    // Fallback aggregation from recent requests if backend is older.
    final recent = _rows(widget.history['recent']);
    final field = switch (d) {
      _UsageDimension.client => 'client',
      _UsageDimension.model => 'model',
      _UsageDimension.provider => 'provider',
      _UsageDimension.route => 'route',
    };
    final grouped = <String, List<_Row>>{};
    for (final r in recent) {
      final k = (r[field] ?? '').toString().trim();
      if (k.isEmpty) continue;
      (grouped[k] ??= []).add(r);
    }
    final out = <_Row>[];
    for (final e in grouped.entries) {
      final list = e.value;
      final durs = [
        for (final r in list)
          if ((r['duration_ms'] as num? ?? 0) > 0)
            (r['duration_ms'] as num).toDouble(),
      ];
      final spds = [
        for (final r in list)
          if ((r['tokens_per_sec'] as num? ?? 0) > 0)
            (r['tokens_per_sec'] as num).toDouble(),
      ];
      out.add({
        'key': e.key,
        'count': list.length,
        'failed': list.where((r) => (r['status'] as num? ?? 0) >= 400).length,
        'failovers': list
            .where((r) => (r['attempts'] as num? ?? 0) > 1)
            .length,
        'input_tokens': list.fold<num>(
          0,
          (s, r) => s + (r['input_tokens'] as num? ?? 0),
        ),
        'output_tokens': list.fold<num>(
          0,
          (s, r) => s + (r['output_tokens'] as num? ?? 0),
        ),
        'cache_read_tokens': list.fold<num>(
          0,
          (s, r) => s + (r['cache_read_tokens'] as num? ?? 0),
        ),
        'cost': list.fold<num>(0, (s, r) => s + (r['cost'] as num? ?? 0)),
        'avg_duration_ms': durs.isEmpty
            ? 0
            : (durs.reduce((a, b) => a + b) / durs.length).round(),
        'avg_speed': spds.isEmpty
            ? 0.0
            : spds.reduce((a, b) => a + b) / spds.length,
      });
    }
    out.sort(
      (a, b) => (b['cost'] as num).compareTo(a['cost'] as num) != 0
          ? (b['cost'] as num).compareTo(a['cost'] as num)
          : (b['count'] as num).compareTo(a['count'] as num),
    );
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final rows = _rowsFor(_dim);
    final totalCost = rows.fold<double>(
      0,
      (s, r) => s + (r['cost'] as num? ?? 0).toDouble(),
    );
    final totalReqs = rows.fold<int>(
      0,
      (s, r) => s + (r['count'] as num? ?? 0).toInt(),
    );

    return AdvancedToolSection(
      key: const ValueKey('ai-usage-breakdown-card'),
      title: strings.aiBreakdownTitle,
      description: strings.aiBreakdownHint,
      actions: [
        for (final d in _UsageDimension.values)
          AckwrapChoice(
            key: ValueKey('ai-usage-dim-${d.name}'),
            label: switch (d) {
              _UsageDimension.client => strings.aiClients,
              _UsageDimension.model => strings.aiModels,
              _UsageDimension.provider => strings.aiProviders,
              _UsageDimension.route => strings.aiRouting,
            },
            selected: _dim == d,
            onPressed: () => setState(() => _dim = d),
          ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          if (rows.isEmpty) Text(strings.aiNothing),
          for (final r in rows)
            Builder(
              builder: (context) {
                final key = r['key'] as String? ?? '';
                final count = (r['count'] as num? ?? 0).toInt();
                final failed = (r['failed'] as num? ?? 0).toInt();
                final failovers = (r['failovers'] as num? ?? 0).toInt();
                final cost = (r['cost'] as num? ?? 0).toDouble();
                final tokens =
                    (r['input_tokens'] as num? ?? 0) +
                    (r['output_tokens'] as num? ?? 0);
                final avgDur = (r['avg_duration_ms'] as num? ?? 0).toInt();
                final avgSpd = (r['avg_speed'] as num? ?? 0).toDouble();
                final share = totalCost > 0
                    ? cost / totalCost
                    : (totalReqs > 0 ? count / totalReqs : 0.0);
                final successRate = count > 0
                    ? ((count - failed) * 100 / count).toStringAsFixed(0)
                    : '—';
                return InkWell(
                  key: ValueKey('ai-breakdown-row-${_dim.name}-$key'),
                  borderRadius: BorderRadius.circular(t.radiusSmall),
                  onTap: () => widget.onDrillDown(key),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: 6,
                      horizontal: 4,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: 6,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                key,
                                style: Theme.of(context).textTheme.titleSmall,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            Text(
                              '${(share * 100).toStringAsFixed(1)}%',
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                            const SizedBox(width: 10),
                            if (cost > 0)
                              Text(
                                _cost(cost),
                                style: Theme.of(context).textTheme.titleSmall,
                              ),
                            const SizedBox(width: 6),
                            Icon(
                              Icons.chevron_right_rounded,
                              size: 18,
                              color: t.secondary,
                            ),
                          ],
                        ),
                        LinearProgressIndicator(value: share.clamp(0.0, 1.0)),
                        Wrap(
                          spacing: 14,
                          runSpacing: 4,
                          children: [
                            Text(
                              '${strings.aiRequests} ${_count(count)}',
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                            Text(
                              '${strings.aiSuccessRate} $successRate%',
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                            if (tokens > 0)
                              Text(
                                '${_count(tokens)} Token',
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            if (avgDur > 0)
                              Text(
                                '$avgDur ms',
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            if (avgSpd > 0)
                              Text(
                                '${avgSpd.toStringAsFixed(1)} tok/s',
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            if (failovers > 0)
                              Text(
                                '${strings.aiFailoverCount} $failovers',
                                style: Theme.of(context).textTheme.bodySmall
                                    ?.copyWith(color: t.warning),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
        ],
      ),
    );
  }
}
