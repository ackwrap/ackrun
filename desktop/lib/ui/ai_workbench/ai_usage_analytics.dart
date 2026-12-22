part of 'ai_workbench_page.dart';

enum _UsageDimension { client, model, provider, account, route, key }

String _dimensionLabel(String d) => switch (d) {
  'client' => strings.aiClients,
  'model' => strings.aiModels,
  'provider' => strings.aiProviders,
  'account' => strings.aiAccounts,
  'route' => strings.aiRouting,
  'key' => strings.aiKeysTitle,
  _ => d,
};

class _AiBudgetAndCacheCard extends StatelessWidget {
  const _AiBudgetAndCacheCard({
    required this.days,
    required this.window,
    required this.settings,
    this.budget,
  });

  final List<_Row> days;
  final int window;
  final _Row settings;
  final _Row? budget;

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
    num estimatedSavings = 0, savingsKnown = 0;
    num todayPriced = 0, monthPriced = 0, todayCount = 0, monthCount = 0;

    final start = _date(DateTime(now.year, now.month, now.day - window + 1));
    for (final d in days) {
      final day = d['day'] as String? ?? '';
      final cost = d['cost'] as num? ?? 0;
      if (day == todayKey) {
        todaySpent += cost;
        todayCount += d['count'] as num? ?? 0;
        todayPriced += d['priced'] as num? ?? 0;
      }
      if (day.startsWith(monthPrefix)) {
        monthSpent += cost;
        monthCount += d['count'] as num? ?? 0;
        monthPriced += d['priced'] as num? ?? 0;
      }
      if (day.compareTo(start) < 0) continue;
      totalInput += d['input_tokens'] as num? ?? 0;
      totalCacheRead += d['cache_read_tokens'] as num? ?? 0;
      totalCacheWrite += d['cache_write_tokens'] as num? ?? 0;
      estimatedSavings += d['cache_savings'] as num? ?? 0;
      savingsKnown += d['savings_known'] as num? ?? 0;
    }

    if (budget case final totals?) {
      todaySpent = totals['day'] as num;
      monthSpent = totals['month'] as num;
      todayPriced = totals['day_priced'] as num? ?? todayPriced;
      monthPriced = totals['month_priced'] as num? ?? monthPriced;
      todayCount = todayPriced + (totals['day_unknown'] as num? ?? 0);
      monthCount = monthPriced + (totals['month_unknown'] as num? ?? 0);
    }
    final dailyBudget = (settings['daily_budget_usd'] as num? ?? 0).toDouble();
    final monthlyBudget = (settings['monthly_budget_usd'] as num? ?? 0)
        .toDouble();
    final daysInMonth = DateTime(now.year, now.month + 1, 0).day;
    final projectedMonth = now.day > 0
        ? (monthSpent / now.day) * daysInMonth
        : 0.0;

    final cacheBase = totalInput + totalCacheRead + totalCacheWrite;
    final cacheHitRate = cacheBase > 0 ? (totalCacheRead * 100 / cacheBase) : 0;
    String knownCost(num amount, num priced, num count) {
      if (count == 0) return _cost(0);
      if (priced == 0) return '—';
      return priced < count
          ? '${_cost(amount)} · ${strings.aiPartialCost}'
          : _cost(amount);
    }

    final todayCost = knownCost(todaySpent, todayPriced, todayCount);
    final monthCost = knownCost(monthSpent, monthPriced, monthCount);

    return AdvancedToolSection(
      key: const ValueKey('ai-budget-cache-card'),
      title: strings.aiBudgetCacheTitle,
      description: strings.aiBudgetCacheHint,
      actions: const [],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          if (budget?['incomplete'] == true)
            AckwrapNotice(message: strings.aiBudgetPartial),
          Wrap(
            spacing: 24,
            runSpacing: 10,
            children: [
              _metricCol(context, t, strings.aiTodaySpent, todayCost),
              _metricCol(context, t, strings.aiMonthSpent, monthCost),
              _metricCol(
                context,
                t,
                strings.aiProjectedMonth,
                monthPriced == monthCount && budget?['incomplete'] != true
                    ? _cost(projectedMonth)
                    : '—',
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
              if (totalCacheRead > 0)
                _metricCol(
                  context,
                  t,
                  strings.aiCacheSavings,
                  savingsKnown > 0 ? _cost(estimatedSavings) : '—',
                ),
            ],
          ),
          if (dailyBudget > 0 && (todayPriced > 0 || todayCount == 0)) ...[
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              spacing: 8,
              runSpacing: 4,
              children: [
                Text(strings.aiDailyBudgetProgress),
                Text(
                  '$todayCost / ${_cost(dailyBudget)} (${(todaySpent * 100 / dailyBudget).toStringAsFixed(0)}%)',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
            LinearProgressIndicator(
              value: (todaySpent / dailyBudget).clamp(0.0, 1.0).toDouble(),
              color: todaySpent >= dailyBudget ? t.error : t.accent,
            ),
          ],
          if (monthlyBudget > 0 && (monthPriced > 0 || monthCount == 0)) ...[
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              spacing: 8,
              runSpacing: 4,
              children: [
                Text(strings.aiMonthlyBudgetProgress),
                Text(
                  '$monthCost / ${_cost(monthlyBudget)} (${(monthSpent * 100 / monthlyBudget).toStringAsFixed(0)}%)',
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
        style: Theme.of(context).textTheme.bodySmall
            ?.copyWith(color: t.secondary),
      ),
      Text(
        value,
        style: Theme.of(context).textTheme.titleSmall
            ?.copyWith(fontWeight: FontWeight.w600),
      ),
    ],
  );
}

class _AiDimensionBreakdown extends StatefulWidget {
  const _AiDimensionBreakdown({
    required this.history,
    required this.onDrillDown,
    required this.keyName,
    required this.accountName,
  });

  final _Row history;
  final void Function(String, String) onDrillDown;
  final String Function(String) keyName, accountName;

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
      _UsageDimension.key => 'by_key',
      _UsageDimension.account => 'by_account',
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
      _UsageDimension.key => 'key_id',
      _UsageDimension.account => 'account_id',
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
        'priced': list.where((r) => r['priced'] == true).length,
        'metered': list.where((r) => r['metered'] == true).length,
        'cache_write_tokens': list.fold<num>(
          0,
          (s, r) => s + (r['cache_write_tokens'] as num? ?? 0),
        ),
        'failed': list.where((r) => (r['status'] as num? ?? 0) >= 400).length,
        'failovers': list.where((r) => (r['attempts'] as num? ?? 0) > 1).length,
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
            label: _dimensionLabel(d.name),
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
                final priced = r['priced'] as num? ?? (cost > 0 ? count : 0);
                final metered = r['metered'] as num? ?? priced;
                final tokens =
                    (r['input_tokens'] as num? ?? 0) +
                    (r['output_tokens'] as num? ?? 0) +
                    (r['cache_read_tokens'] as num? ?? 0) +
                    (r['cache_write_tokens'] as num? ?? 0);
                final avgDur = (r['avg_duration_ms'] as num? ?? 0).toInt();
                final avgSpd = (r['avg_speed'] as num? ?? 0).toDouble();
                final hasShare = totalCost <= 0 || priced > 0;
                final share = totalCost > 0
                    ? cost / totalCost
                    : (totalReqs > 0 ? count / totalReqs : 0.0);
                final successRate = count > 0
                    ? ((count - failed) * 100 / count).toStringAsFixed(0)
                    : '—';
                return InkWell(
                  key: ValueKey('ai-breakdown-row-${_dim.name}-$key'),
                  borderRadius: BorderRadius.circular(t.radiusSmall),
                  onTap: () => widget.onDrillDown(_dim.name, key),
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
                                _dim == _UsageDimension.key
                                    ? widget.keyName(key)
                                    : _dim == _UsageDimension.account
                                    ? widget.accountName(key)
                                    : _dim == _UsageDimension.client
                                    ? _sessionClientLabel(key)
                                    : key,
                                style: Theme.of(context).textTheme.titleSmall,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            Text(
                              hasShare
                                  ? '${(share * 100).toStringAsFixed(1)}%'
                                  : '—',
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                            const SizedBox(width: 10),
                            Text(
                              priced > 0 ? _cost(cost) : '—',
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
                        if (hasShare)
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
                            if (priced < metered || metered < count)
                              Text(
                                priced > 0
                                    ? strings.aiPartialCost
                                    : metered > 0
                                    ? strings.aiRateMissing
                                    : strings.aiUsageMissing,
                                style: Theme.of(context).textTheme.bodySmall
                                    ?.copyWith(color: t.warning),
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

enum _LocalUsageDimension { client, project, branch, model }

class _AiLocalAgentsUsageCard extends StatefulWidget {
  const _AiLocalAgentsUsageCard({
    required this.enabled,
    required this.items,
    required this.window,
    required this.onEnable,
    required this.onRefresh,
    required this.onDrillDown,
  });

  final bool enabled;
  final List<AiLocalSessionEntry> items;
  final int window;
  final VoidCallback onEnable;
  final VoidCallback onRefresh;
  final ValueChanged<String> onDrillDown;

  @override
  State<_AiLocalAgentsUsageCard> createState() =>
      _AiLocalAgentsUsageCardState();
}

class _AiLocalAgentsUsageCardState extends State<_AiLocalAgentsUsageCard> {
  _LocalUsageDimension _dim = _LocalUsageDimension.branch;

  String _dimLabel(_LocalUsageDimension d) => switch (d) {
    _LocalUsageDimension.client => strings.aiLocalUsageByClient,
    _LocalUsageDimension.project => strings.aiLocalUsageByProject,
    _LocalUsageDimension.branch => strings.aiLocalUsageByBranch,
    _LocalUsageDimension.model => strings.aiLocalUsageByModel,
  };

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    if (!widget.enabled) {
      return AdvancedToolSection(
        key: const ValueKey('ai-local-usage-card'),
        title: strings.aiLocalUsageTitle,
        description: strings.aiLocalUsageHint,
        actions: [
          _aiAction(
            key: const ValueKey('ai-local-usage-enable'),
            label: strings.aiLocalUsageEnable,
            icon: Icons.analytics_outlined,
            variant: AckwrapButtonVariant.primary,
            onPressed: widget.onEnable,
          ),
        ],
        child: Text(
          strings.aiLocalOverviewHint,
          style: Theme.of(context).textTheme.bodySmall,
        ),
      );
    }

    final summary = summarizeLocalSessions(widget.items, days: widget.window);
    final buckets = switch (_dim) {
      _LocalUsageDimension.client => summary.byClient,
      _LocalUsageDimension.project => summary.byProject,
      _LocalUsageDimension.branch => summary.byBranch,
      _LocalUsageDimension.model => summary.byModel,
    };
    final totalTokens = summary.totalTokens;
    final cacheBase =
        summary.inputTokens +
        summary.cacheReadTokens +
        summary.cacheWriteTokens;
    final cacheRate = cacheBase > 0
        ? (summary.cacheReadTokens * 100 / cacheBase).toStringAsFixed(1)
        : null;

    return AdvancedToolSection(
      key: const ValueKey('ai-local-usage-card'),
      title: strings.aiLocalUsageTitle,
      description: strings.aiLocalUsageHint,
      actions: [
        for (final d in _LocalUsageDimension.values)
          AckwrapChoice(
            key: ValueKey('ai-local-dim-${d.name}'),
            label: _dimLabel(d),
            selected: _dim == d,
            onPressed: () => setState(() => _dim = d),
          ),
        _aiAction(
          key: const ValueKey('ai-local-usage-refresh'),
          label: strings.aiLocalSessionsScan,
          icon: Icons.refresh_rounded,
          onPressed: widget.onRefresh,
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          Wrap(
            spacing: 24,
            runSpacing: 10,
            children: [
              _localMetric(
                context,
                t,
                strings.aiSessions,
                _count(summary.sessions),
              ),
              _localMetric(
                context,
                t,
                strings.aiLocalUsageActiveProjects,
                _count(summary.activeProjects),
              ),
              _localMetric(
                context,
                t,
                strings.aiLocalUsageActiveBranches,
                _count(summary.activeBranches),
              ),
              _localMetric(
                context,
                t,
                strings.aiLocalUsageTotalTokens,
                _count(totalTokens),
              ),
              if (cacheRate != null)
                _localMetric(context, t, strings.aiCacheHitRate, '$cacheRate%'),
              _localMetric(
                context,
                t,
                strings.aiLocalUsageEstimatedCost,
                summary.pricedSessions > 0
                    ? _cost(summary.estimatedCostUsd)
                    : '—',
              ),
            ],
          ),
          if (summary.pricedSessions > 0)
            Text(
              strings.aiLocalUsageEstimateNote,
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: t.secondary),
            ),
          if (buckets.isEmpty)
            Text(strings.aiLocalUsageEmpty)
          else
            for (final b in buckets.take(12))
              Builder(
                builder: (context) {
                  final share = totalTokens > 0
                      ? b.totalTokens / totalTokens
                      : (summary.sessions > 0
                            ? b.sessions / summary.sessions
                            : 0.0);
                  final title = _dim == _LocalUsageDimension.client
                      ? _sessionClientLabel(b.label)
                      : b.label;
                  final drillQuery = b.key;
                  return InkWell(
                    key: ValueKey('ai-local-bucket-${_dim.name}-${b.key}'),
                    borderRadius: BorderRadius.circular(t.radiusSmall),
                    onTap: () => widget.onDrillDown(drillQuery),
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
                                  b.secondary.isNotEmpty &&
                                          _dim == _LocalUsageDimension.branch
                                      ? '${b.secondary}  ·  $title'
                                      : title,
                                  style: Theme.of(context).textTheme.titleSmall,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              Text(
                                '${(share * 100).toStringAsFixed(1)}%',
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                              const SizedBox(width: 10),
                              Text(
                                b.costUsd > 0 ? _cost(b.costUsd) : '—',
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
                          LinearProgressIndicator(
                            value: share.clamp(0.0, 1.0),
                          ),
                          Wrap(
                            spacing: 14,
                            runSpacing: 4,
                            children: [
                              Text(
                                '${strings.aiSessions} ${_count(b.sessions)}',
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                              if (b.totalTokens > 0)
                                Text(
                                  '${_count(b.totalTokens)} Token',
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              if (b.turns > 0)
                                Text(
                                  strings.aiLocalSessionTurns(b.turns),
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              if (b.toolCalls > 0)
                                Text(
                                  strings.aiLocalSessionTools(b.toolCalls),
                                  style: Theme.of(context).textTheme.bodySmall,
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

  Widget _localMetric(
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
        style: Theme.of(context).textTheme.bodySmall
            ?.copyWith(color: t.secondary),
      ),
      Text(
        value,
        style: Theme.of(context).textTheme.titleSmall
            ?.copyWith(fontWeight: FontWeight.w600),
      ),
    ],
  );
}
