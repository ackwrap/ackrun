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
      actions: const [],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final d in _UsageDimension.values)
                AckwrapChoice(
                  key: ValueKey('ai-usage-dim-${d.name}'),
                  label: _dimensionLabel(d.name),
                  selected: _dim == d,
                  onPressed: () => setState(() => _dim = d),
                ),
            ],
          ),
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
                          ClipRRect(
                            borderRadius: BorderRadius.circular(999),
                            child: LinearProgressIndicator(
                              minHeight: 5,
                              value: share.clamp(0.0, 1.0),
                              backgroundColor: t.panelInset(context),
                            ),
                          ),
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

enum _LocalUsageDimension { client, project, branch, model, date }

class _AiLocalAgentsUsageCard extends StatefulWidget {
  const _AiLocalAgentsUsageCard({
    required this.enabled,
    required this.summary,
    required this.window,
    required this.onPeriod,
    required this.onEnable,
    required this.onRefresh,
    required this.onDrillDown,
  });

  final bool enabled;
  final AiLocalUsageSummary summary;
  final int window;
  final ValueChanged<int> onPeriod;
  final VoidCallback onEnable;
  final VoidCallback? onRefresh;
  final ValueChanged<AiLocalUsageBucket> onDrillDown;

  @override
  State<_AiLocalAgentsUsageCard> createState() =>
      _AiLocalAgentsUsageCardState();
}

class _AiLocalAgentsUsageCardState extends State<_AiLocalAgentsUsageCard> {
  _LocalUsageDimension? _selectedDimension;
  _LocalUsageDimension get _dim =>
      _selectedDimension ??
      (widget.summary.byBranch.isNotEmpty
          ? _LocalUsageDimension.branch
          : _LocalUsageDimension.client);
  int _limit = 12;

  String _dimLabel(_LocalUsageDimension d) => switch (d) {
    _LocalUsageDimension.client => strings.aiLocalUsageByClient,
    _LocalUsageDimension.project => strings.aiLocalUsageByProject,
    _LocalUsageDimension.branch => strings.aiLocalUsageByBranch,
    _LocalUsageDimension.model => strings.aiLocalUsageByModel,
    _LocalUsageDimension.date => strings.aiLocalByDate,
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

    final summary = widget.summary;
    final buckets = switch (_dim) {
      _LocalUsageDimension.client => summary.byClient,
      _LocalUsageDimension.project => summary.byProject,
      _LocalUsageDimension.branch => summary.byBranch,
      _LocalUsageDimension.model => summary.byModel,
      _LocalUsageDimension.date => summary.byDate,
    };
    final totalTokens = summary.totalTokens;
    final missingUsage = totalTokens == 0 && summary.sessions > 0;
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
        _aiAction(
          key: const ValueKey('ai-local-usage-refresh'),
          label: strings.aiLocalSessionsScan,
          icon: Icons.refresh_rounded,
          onPressed: widget.onRefresh,
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 14,
        children: [
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final entry in {
                1: strings.aiToday,
                7: strings.aiLast7,
                30: strings.aiLast30,
                90: strings.aiLast90,
                0: strings.aiLocalAll,
              }.entries)
                AckwrapChoice(
                  key: ValueKey('ai-local-days-${entry.key}'),
                  label: entry.value,
                  selected: widget.window == entry.key,
                  onPressed: () {
                    _limit = 12;
                    widget.onPeriod(entry.key);
                  },
                ),
            ],
          ),
          if (summary.undatedTokens > 0)
            Text(
              '${strings.aiLocalUndated} · ${_count(summary.undatedTokens)}',
            ),
          LayoutBuilder(
            builder: (context, box) {
              final cols = box.maxWidth >= 760
                  ? 4
                  : box.maxWidth >= 420
                  ? 2
                  : 1;
              final tiles = <Widget>[
                _localKpiTile(
                  context,
                  t,
                  label: strings.aiSessions,
                  value: _count(summary.sessions),
                  sub:
                      '${strings.aiLocalUsageActiveProjects} ${_count(summary.activeProjects)} · ${strings.aiLocalUsageActiveBranches} ${_count(summary.activeBranches)}',
                ),
                _localKpiTile(
                  context,
                  t,
                  label: strings.aiLocalUsageTotalTokens,
                  value: missingUsage ? '—' : _count(totalTokens),
                  sub: missingUsage
                      ? strings.aiUsageMissing
                      : cacheRate != null
                      ? '${strings.aiCacheHitRate} $cacheRate%'
                      : 'In ${_count(summary.inputTokens)} / Out ${_count(summary.outputTokens)}',
                  accentValue: totalTokens > 0,
                ),
                _localKpiTile(
                  context,
                  t,
                  label: strings.aiLocalUsageEstimatedCost,
                  value: summary.pricedSessions > 0
                      ? _cost(summary.estimatedCostUsd)
                      : '—',
                  sub: summary.pricedSessions > 0
                      ? '${_count(summary.pricedSessions)} / ${_count(summary.sessions)} ${strings.aiSessions}'
                      : missingUsage
                      ? strings.aiUsageMissing
                      : strings.aiRateMissing,
                ),
                _localKpiTile(
                  context,
                  t,
                  label: strings.aiClients,
                  value: _count(summary.byClient.length),
                  sub:
                      '${strings.aiLocalSessionTurns(summary.turns)} · ${strings.aiLocalSessionTools(summary.toolCalls)}',
                ),
              ];
              if (cols == 1) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 8,
                  children: tiles,
                );
              }
              final rows = <Widget>[];
              for (var i = 0; i < tiles.length; i += cols) {
                final slice = tiles.sublist(
                  i,
                  (i + cols).clamp(0, tiles.length),
                );
                rows.add(
                  IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: 10,
                      children: [
                        for (final tile in slice) Expanded(child: tile),
                        for (var k = slice.length; k < cols; k++)
                          const Expanded(child: SizedBox.shrink()),
                      ],
                    ),
                  ),
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 10,
                children: rows,
              );
            },
          ),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final d in _LocalUsageDimension.values)
                AckwrapChoice(
                  key: ValueKey('ai-local-dim-${d.name}'),
                  label: _dimLabel(d),
                  selected: _dim == d,
                  onPressed: () => setState(() {
                    _selectedDimension = d;
                    _limit = 12;
                  }),
                ),
            ],
          ),
          if (buckets.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(
                strings.aiLocalUsageEmpty,
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: t.tertiary),
              ),
            )
          else
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 8,
              children: [
                for (final b in buckets.take(_limit))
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
                      final metaParts = <String>[
                        '${strings.aiSessions} ${_count(b.sessions)}',
                        if (b.totalTokens > 0)
                          '${_count(b.totalTokens)} Token'
                        else
                          strings.aiUsageMissing,
                        if (b.totalTokens > 0)
                          'In ${_count(b.inputTokens)} / Out ${_count(b.outputTokens)}',
                        if (b.cacheReadTokens + b.cacheWriteTokens > 0)
                          '${strings.aiCacheReadWrite} ${_count(b.cacheReadTokens)} / ${_count(b.cacheWriteTokens)}',
                        if (b.reasoningTokens > 0)
                          '${strings.aiLocalReasoning} ${_count(b.reasoningTokens)}',
                        if (b.turns > 0) strings.aiLocalSessionTurns(b.turns),
                        if (b.toolCalls > 0)
                          strings.aiLocalSessionTools(b.toolCalls),
                      ];
                      return Material(
                        color: t.panelInset(context),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(t.radiusSmall),
                          side: BorderSide(color: t.line),
                        ),
                        child: InkWell(
                          key: ValueKey(
                            'ai-local-bucket-${_dim.name}-${b.key}',
                          ),
                          borderRadius: BorderRadius.circular(t.radiusSmall),
                          onTap: () => widget.onDrillDown(b),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              vertical: 10,
                              horizontal: 12,
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              spacing: 7,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: RichText(
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        text: TextSpan(
                                          style: Theme.of(context)
                                              .textTheme
                                              .titleSmall,
                                          children: [
                                            if (b.secondary.isNotEmpty &&
                                                _dim ==
                                                    _LocalUsageDimension
                                                        .branch) ...[
                                              TextSpan(
                                                text: '${b.secondary}  /  ',
                                                style: TextStyle(
                                                  color: t.tertiary,
                                                  fontWeight: FontWeight.w500,
                                                ),
                                              ),
                                            ],
                                            TextSpan(text: title),
                                          ],
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 12),
                                    Text(
                                      '${(share * 100).toStringAsFixed(1)}%',
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodySmall
                                          ?.copyWith(
                                            color: t.tertiary,
                                            fontFeatures: const [
                                              FontFeature.tabularFigures(),
                                            ],
                                          ),
                                    ),
                                    const SizedBox(width: 12),
                                    Text(
                                      b.costUsd > 0 ? _cost(b.costUsd) : '—',
                                      style: Theme.of(context)
                                          .textTheme
                                          .titleSmall
                                          ?.copyWith(
                                            fontFeatures: const [
                                              FontFeature.tabularFigures(),
                                            ],
                                          ),
                                    ),
                                    const SizedBox(width: 4),
                                    Icon(
                                      Icons.chevron_right_rounded,
                                      size: 16,
                                      color: t.tertiary,
                                    ),
                                  ],
                                ),
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(999),
                                  child: LinearProgressIndicator(
                                    minHeight: 5,
                                    value: share.clamp(0.0, 1.0),
                                    backgroundColor: t.card,
                                  ),
                                ),
                                Text(
                                  metaParts.join('  ·  '),
                                  style: Theme.of(context).textTheme.bodySmall
                                      ?.copyWith(color: t.tertiary),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                if (buckets.length > _limit)
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: _aiAction(
                      label: strings.aiLocalMore,
                      onPressed: () => setState(() => _limit += 12),
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _localKpiTile(
    BuildContext context,
    AckwrapTokens t, {
    required String label,
    required String value,
    required String sub,
    bool accentValue = false,
  }) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    decoration: BoxDecoration(
      color: t.panelInset(context),
      border: Border.all(color: t.line),
      borderRadius: BorderRadius.circular(t.radiusSmall),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 4,
      children: [
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(color: t.tertiary),
        ),
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w700,
            color: accentValue ? t.accent : t.text,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        Text(
          sub,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(color: t.tertiary, fontSize: 11.5),
        ),
      ],
    ),
  );
}
