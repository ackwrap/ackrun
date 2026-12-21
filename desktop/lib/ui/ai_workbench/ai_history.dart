part of 'ai_workbench_page.dart';

String _count(num value) => value.toInt().toString().replaceAllMapped(
  RegExp(r'(\d)(?=(\d{3})+$)'),
  (m) => '${m[1]},',
);
String _cost(num value) => 'USD ${value.toStringAsFixed(value < 0.01 ? 5 : 2)}';
String _date(DateTime d) => d.toIso8601String().substring(0, 10);

String _formatQuotaNumber(num v) =>
    v == v.roundToDouble() ? _count(v) : v.toStringAsFixed(2);

String _formatResetCountdown(int resetsAtEpochSec) {
  if (resetsAtEpochSec <= 0) return '';
  final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  final diff = resetsAtEpochSec - nowSec;
  if (diff <= 0) return '';
  final days = diff ~/ 86400;
  final hours = (diff % 86400) ~/ 3600;
  final mins = (diff % 3600) ~/ 60;
  if (days > 0) return '${days}d ${hours}h';
  if (hours > 0) return '${hours}h ${mins}m';
  return '${mins < 1 ? 1 : mins}m';
}

String _quotaWindowSummary(_Row w) {
  final parts = <String>[
    '${(w['used_percent'] as num? ?? 0).toStringAsFixed(1)}%',
  ];
  final amount = w['amount'] as num? ?? 0;
  final limit = w['limit'] as num? ?? 0;
  final unit = (w['unit'] as String? ?? '').trim();
  if (limit > 0) {
    final unitSuffix = unit.isEmpty ? '' : ' $unit';
    parts.add(
      '${_formatQuotaNumber(amount)} / ${_formatQuotaNumber(limit)}$unitSuffix',
    );
  } else if (amount > 0) {
    final unitSuffix = unit.isEmpty ? '' : ' $unit';
    parts.add('${_formatQuotaNumber(amount)}$unitSuffix');
  }
  final resetsAt = (w['resets_at'] as num? ?? 0).toInt();
  final countdown = _formatResetCountdown(resetsAt);
  if (countdown.isNotEmpty) {
    parts.add('↻ $countdown');
  }
  return parts.join('  ·  ');
}

class _AiTrend extends StatefulWidget {
  const _AiTrend({
    required this.days,
    this.recent = const [],
    this.settings = const {},
    this.compact = false,
  });
  final List<_Row> days;
  final List<_Row> recent;
  final _Row settings;
  final bool compact;
  @override
  State<_AiTrend> createState() => _AiTrendState();
}

class _AiTrendState extends State<_AiTrend> {
  int window = 7;
  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final today = DateTime.now();
    final data = {for (final d in widget.days) d['day']: d};
    final days = [
      for (int i = window - 1; i >= 0; i--)
        _date(DateTime(today.year, today.month, today.day - i)),
    ];
    num value(String day, String field) => data[day]?[field] ?? 0;
    num total(String field) =>
        days.fold<num>(0, (sum, day) => sum + value(day, field));
    final peak = days.fold<num>(1, (n, day) {
      final sum = value(day, 'input_tokens') + value(day, 'output_tokens');
      return sum > n ? sum : n;
    });
    final totalReq = total('count');
    final totalFailed = total('failed');
    final successRate = totalReq > 0
        ? '${((totalReq - totalFailed) * 100 / totalReq).toStringAsFixed(1)}%'
        : '—';
    final fbSum = total('first_byte_sum_ms');
    final fbCount = total('first_byte_count');
    final spdSum = total('speed_sum');
    final spdCount = total('speed_count');
    final sinceMs = DateTime(
      today.year,
      today.month,
      today.day - (window - 1),
    ).millisecondsSinceEpoch;
    final windowedRecent = [
      for (final r in widget.recent)
        if ((r['time'] as num? ?? 0) >= sinceMs) r,
    ];
    final firstBytes = [
      for (final r in windowedRecent)
        if ((r['first_byte_ms'] as num? ?? 0) > 0)
          (r['first_byte_ms'] as num).toDouble(),
    ];
    final speeds = [
      for (final r in windowedRecent)
        if ((r['tokens_per_sec'] as num? ?? 0) > 0)
          (r['tokens_per_sec'] as num).toDouble(),
    ];
    final avgFirst = fbCount > 0
        ? '${(fbSum / fbCount).round()} ms'
        : firstBytes.isEmpty
        ? '—'
        : '${(firstBytes.reduce((a, b) => a + b) / firstBytes.length).round()} ms';
    final avgSpeed = spdCount > 0
        ? '${(spdSum / spdCount).toStringAsFixed(1)} tok/s'
        : speeds.isEmpty
        ? '—'
        : '${(speeds.reduce((a, b) => a + b) / speeds.length).toStringAsFixed(1)} tok/s';
    final todaySpent = value(_date(today), 'cost');
    final monthPrefix = _date(today).substring(0, 7);
    final monthSpent = widget.days
        .where((d) => (d['day'] as String? ?? '').startsWith(monthPrefix))
        .fold<num>(0, (sum, d) => sum + (d['cost'] as num? ?? 0));
    final dailyBudget = (widget.settings['daily_budget_usd'] as num? ?? 0)
        .toDouble();
    final monthlyBudget = (widget.settings['monthly_budget_usd'] as num? ?? 0)
        .toDouble();
    final budgetExceeded =
        (dailyBudget > 0 && todaySpent >= dailyBudget) ||
        (monthlyBudget > 0 && monthSpent >= monthlyBudget);
    final prevDays = [
      for (int i = window * 2 - 1; i >= window; i--)
        _date(DateTime(today.year, today.month, today.day - i)),
    ];
    num prevTotal(String field) =>
        prevDays.fold<num>(0, (sum, day) => sum + value(day, field));
    final prevCost = prevTotal('cost');
    final curCost = total('cost');
    final costDelta = prevCost > 0
        ? '${curCost >= prevCost ? '+' : ''}${((curCost - prevCost) * 100 / prevCost).toStringAsFixed(1)}%'
        : '';
    final totals = [
      (strings.aiRequests, _count(totalReq)),
      (strings.aiSuccessRate, successRate),
      (
        strings.aiInput,
        total('metered') == 0 ? '—' : _count(total('input_tokens')),
      ),
      (
        strings.aiOutput,
        total('metered') == 0 ? '—' : _count(total('output_tokens')),
      ),
      (
        strings.aiSpent,
        total('priced') == 0
            ? '—'
            : '${_cost(curCost)}${costDelta.isNotEmpty ? ' ($costDelta)' : ''}',
      ),
      if (!widget.compact) (strings.aiAvgFirstByte, avgFirst),
      if (!widget.compact) (strings.aiAvgSpeed, avgSpeed),
    ];
    return AdvancedToolSection(
      title: strings.aiTrend,
      description: strings.aiPriceNote,
      actions: [
        for (final n in [1, 7, 30, 90])
          AckwrapChoice(
            label: switch (n) {
              1 => strings.aiToday,
              7 => strings.aiLast7,
              30 => strings.aiLast30,
              _ => strings.aiLast90,
            },
            selected: n == window,
            onPressed: () => setState(() => window = n),
          ),
      ],
      child: Column(
        spacing: 12,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (budgetExceeded)
            AckwrapNotice(message: strings.aiBudgetExceeded, isError: true),
          Wrap(
            spacing: 26,
            runSpacing: 10,
            children: [
              for (final item in totals)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 3,
                  children: [
                    Text(
                      item.$1,
                      style: Theme.of(context).textTheme.bodySmall
                          ?.copyWith(color: t.secondary),
                    ),
                    Text(
                      item.$2,
                      style: Theme.of(context).textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
            ],
          ),
          if (total('count') == 0)
            Text(strings.aiNothing)
          else if (window > 1 && total('metered') > 0)
            LayoutBuilder(
              builder: (context, box) {
                final h = widget.compact ? 86.0 : 142.0;
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    for (final (i, d) in days.indexed)
                      Expanded(
                        child: Tooltip(
                          message:
                              '$d\n${strings.aiInput}  ${_count(value(d, 'input_tokens'))}\n${strings.aiOutput}  ${_count(value(d, 'output_tokens'))}',
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.end,
                            spacing: 6,
                            children: [
                              Container(
                                width: (box.maxWidth / window * .54)
                                    .clamp(4.0, 52.0)
                                    .toDouble(),
                                height: h,
                                clipBehavior: Clip.antiAlias,
                                decoration: BoxDecoration(
                                  color: t.panelInset(context),
                                  borderRadius: BorderRadius.circular(5),
                                ),
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.end,
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    SizedBox(
                                      height:
                                          h * value(d, 'output_tokens') / peak,
                                      child: ColoredBox(color: t.accent),
                                    ),
                                    SizedBox(
                                      height:
                                          h * value(d, 'input_tokens') / peak,
                                      child: ColoredBox(color: t.download),
                                    ),
                                  ],
                                ),
                              ),
                              Text(
                                window == 7
                                    ? d.substring(5).replaceAll('-', '/')
                                    : i % 5 == 0
                                    ? d.substring(8)
                                    : '',
                                maxLines: 1,
                                overflow: TextOverflow.clip,
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          Wrap(
            spacing: 14,
            runSpacing: 6,
            children: [
              for (final item in [
                (strings.aiInput, t.download),
                (strings.aiOutput, t.accent),
              ])
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.circle, size: 8, color: item.$2),
                    const SizedBox(width: 5),
                    Text(item.$1, style: Theme.of(context).textTheme.bodySmall),
                  ],
                ),
              Text(
                '${strings.aiMetered}  ${total('metered')}  ·  ${strings.aiMeasured}  ${total('priced')}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _AiRequests extends StatefulWidget {
  const _AiRequests({
    required this.rows,
    this.onAll,
    this.initialQuery = '',
    this.onQueryChanged,
  });
  final List<_Row> rows;
  final VoidCallback? onAll;
  final String initialQuery;
  final ValueChanged<String>? onQueryChanged;
  @override
  State<_AiRequests> createState() => _AiRequestsState();
}

class _AiRequestsState extends State<_AiRequests> {
  late final TextEditingController _searchCtrl = TextEditingController(
    text: widget.initialQuery,
  );
  late String query = widget.initialQuery.trim().toLowerCase();
  bool failed = false;
  int page = 0;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(_AiRequests oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.rows.length != widget.rows.length) page = 0;
    if (oldWidget.initialQuery != widget.initialQuery &&
        _searchCtrl.text != widget.initialQuery) {
      _searchCtrl.text = widget.initialQuery;
      query = widget.initialQuery.trim().toLowerCase();
      page = 0;
    }
  }

  Future<void> _showRequestDetail(BuildContext context, _Row r) {
    final t = AckwrapTokens.of(context);
    final time = DateTime.fromMillisecondsSinceEpoch(r['time'])
        .toIso8601String()
        .substring(0, 19)
        .replaceAll('T', ' ');
    final steps = List<String>.from(r['decision_steps'] ?? []);
    return showDialog<void>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(strings.aiRequestDetailTitle),
        content: SizedBox(
          width: 560,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 8,
              children: [
                _detailRow(strings.aiTime, time),
                _detailRow(strings.aiStatus, '${r['status']}'),
                if ((r['client'] as String? ?? '').isNotEmpty)
                  _detailRow(strings.aiClients, r['client'] as String),
                if ((r['key_name'] as String? ?? '').isNotEmpty)
                  _detailRow(strings.aiCredentials, r['key_name'] as String),
                if ((r['protocol'] as String? ?? '').isNotEmpty)
                  _detailRow(strings.aiProtocol, r['protocol'] as String),
                _detailRow('Path', '${r['path'] ?? ''}'),
                if ((r['route'] as String? ?? '').isNotEmpty)
                  _detailRow(strings.aiRouting, r['route'] as String),
                _detailRow(strings.aiProviders, '${r['provider'] ?? ''}'),
                if ((r['requested_model'] as String? ?? '').isNotEmpty)
                  _detailRow(
                    strings.aiRequestedModel,
                    r['requested_model'] as String,
                  ),
                _detailRow(strings.aiModel, '${r['model'] ?? ''}'),
                _detailRow(strings.aiDuration, '${r['duration_ms'] ?? 0} ms'),
                _detailRow(strings.aiFirstByte, '${r['first_byte_ms'] ?? 0} ms'),
                if ((r['tokens_per_sec'] as num? ?? 0) > 0)
                  _detailRow(
                    strings.aiAvgSpeed,
                    '${(r['tokens_per_sec'] as num).toStringAsFixed(1)} tok/s',
                  ),
                _detailRow(
                  strings.aiInput,
                  _count(r['input_tokens'] as num? ?? 0),
                ),
                _detailRow(
                  strings.aiOutput,
                  _count(r['output_tokens'] as num? ?? 0),
                ),
                if ((r['cache_read_tokens'] as num? ?? 0) > 0 ||
                    (r['cache_write_tokens'] as num? ?? 0) > 0)
                  _detailRow(
                    strings.aiCacheTokens,
                    'R ${_count(r['cache_read_tokens'] ?? 0)} / W ${_count(r['cache_write_tokens'] ?? 0)}',
                  ),
                if (r['priced'] == true)
                  _detailRow(strings.aiSpent, _cost(r['cost'] as num? ?? 0)),
                _detailRow(strings.aiAttempts, '${r['attempts'] ?? 1}'),
                if ((r['failover_reason'] as String? ?? '').isNotEmpty)
                  _detailRow(
                    strings.aiFailoverReason,
                    r['failover_reason'] as String,
                  ),
                if (steps.isNotEmpty) ...[
                  const Divider(height: 12),
                  Text(
                    strings.aiRouteDecisionsTitle,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  for (final step in steps)
                    Text(
                      '  • $step',
                      style: Theme.of(
                        context,
                      ).textTheme.bodySmall?.copyWith(color: t.secondary),
                    ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d),
            child: Text(strings.aiClose),
          ),
        ],
      ),
    );
  }

  Widget _detailRow(String label, String value) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      SizedBox(
        width: 130,
        child: Text(label, style: const TextStyle(fontWeight: FontWeight.w500)),
      ),
      Expanded(child: SelectableText(value)),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final compact = widget.onAll != null;
    final t = AckwrapTokens.of(context);
    final matches = widget.rows
        .where(
          (r) =>
              (!failed || (r['status'] as num? ?? 0) >= 400) &&
              [
                'provider',
                'route',
                'status',
                'model',
                'requested_model',
                'client',
                'protocol',
                'path',
                'failover_reason',
                'key_name',
              ].any(
                (key) => (r[key] ?? '').toString().toLowerCase().contains(
                  query,
                ),
              ),
        )
        .toList();
    final pages = (matches.length / 12).ceil();
    final current = page >= pages ? 0 : page;
    final rows = compact
        ? matches.take(4)
        : matches.skip(current * 12).take(12);
    return AdvancedToolSection(
      title: compact ? strings.aiLastRequests : strings.aiHistory,
      description: strings.aiRequestHint,
      actions: [
        if (compact)
          AckwrapActionButton(
            label: strings.aiDetails,
            icon: Icons.arrow_forward,
            onPressed: widget.onAll,
          )
        else
          AckwrapChoice(
            label: strings.aiFailures,
            selected: failed,
            onPressed: () => setState(() {
              failed = !failed;
              page = 0;
            }),
          ),
      ],
      child: Column(
        spacing: 10,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!compact)
            TextField(
              key: const ValueKey('ai-history-search'),
              controller: _searchCtrl,
              onChanged: (v) {
                setState(() {
                  query = v.trim().toLowerCase();
                  page = 0;
                });
                widget.onQueryChanged?.call(v);
              },
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search),
                hintText: strings.aiFilterRequests,
                suffixIcon: query.isEmpty
                    ? null
                    : IconButton(
                        onPressed: () {
                          _searchCtrl.clear();
                          setState(() {
                            query = '';
                            page = 0;
                          });
                          widget.onQueryChanged?.call('');
                        },
                        icon: const Icon(Icons.close_rounded, size: 18),
                      ),
              ),
            ),
          if (rows.isEmpty)
            Text(
              widget.rows.isEmpty ? strings.aiNothing : strings.aiNoMatching,
            ),
          for (final (i, r) in rows.indexed) ...[
            if (i > 0) const Divider(height: 1),
            _request(context, r, t, compact),
          ],
          if (!compact && pages > 1)
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                IconButton(
                  tooltip: strings.aiPrev,
                  onPressed: current > 0
                      ? () => setState(() => page = current - 1)
                      : null,
                  icon: const Icon(Icons.chevron_left),
                ),
                Text('${current + 1} / $pages'),
                IconButton(
                  tooltip: strings.aiNext,
                  onPressed: current + 1 < pages
                      ? () => setState(() => page = current + 1)
                      : null,
                  icon: const Icon(Icons.chevron_right),
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _request(BuildContext context, _Row r, AckwrapTokens t, bool compact) {
    final time = DateTime.fromMillisecondsSinceEpoch(r['time'])
        .toIso8601String()
        .substring(5, 19)
        .replaceAll('T', ' ');
    final secondary = Theme.of(context).textTheme.bodySmall
        ?.copyWith(color: t.secondary);
    final status = r['status'] as int;
    final target = [
      r['route'],
      r['provider'],
      r['model'],
    ].whereType<String>().where((e) => e.isNotEmpty).join('  /  ');
    return InkWell(
      key: ValueKey('ai-request-row-${r['time']}-${r['model']}'),
      borderRadius: BorderRadius.circular(t.radiusSmall),
      onTap: () => _showRequestDetail(context, r),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 5,
          children: [
            Row(
              children: [
                Text(
                  '$status',
                  style: TextStyle(
                    color: status >= 400 ? t.error : t.success,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    target,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 8),
                Text("${r['duration_ms']} ms", style: secondary),
              ],
            ),
            Wrap(
              spacing: 16,
              runSpacing: 4,
              children: [
                Text(time, style: secondary),
                if ((r['client'] as String? ?? '').isNotEmpty)
                  Text(r['client'] as String, style: secondary),
                if ((r['key_name'] as String? ?? '').isNotEmpty)
                  Text(r['key_name'] as String, style: secondary),
                if (!compact) Text(r['path'], style: secondary),
                if (!compact &&
                    (r['requested_model'] as String? ?? '').isNotEmpty &&
                    r['requested_model'] != r['model'])
                  Text(
                    "${r['requested_model']} → ${r['model']}",
                    style: secondary,
                  ),
                if (!compact)
                  Text(
                    "${strings.aiFirstByte} ${r['first_byte_ms']} ms",
                    style: secondary,
                  ),
                if ((r['tokens_per_sec'] as num? ?? 0) > 0)
                  Text(
                    "${(r['tokens_per_sec'] as num).toStringAsFixed(1)} tok/s",
                    style: secondary,
                  ),
                if (r['metered'] == true)
                  Text(
                    "↓ ${_count(r['input_tokens'])}   ↑ ${_count(r['output_tokens'])}",
                    style: secondary,
                  ),
                if ((r['cache_read_tokens'] as num? ?? 0) > 0 ||
                    (r['cache_write_tokens'] as num? ?? 0) > 0)
                  Text(
                    "${strings.aiCacheTokens} R ${_count(r['cache_read_tokens'] ?? 0)} / W ${_count(r['cache_write_tokens'] ?? 0)}",
                    style: secondary,
                  ),
                if (r['priced'] == true)
                  Text(_cost(r['cost']), style: secondary),
                if (r['attempts'] > 1)
                  Text(
                    "${strings.aiAttempts} ${r['attempts']}"
                    "${(r['failover_reason'] as String? ?? '').isNotEmpty ? ' · ${r['failover_reason']}' : ''}",
                    style: TextStyle(color: t.warning),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _AiQuotasCard extends StatefulWidget {
  const _AiQuotasCard({required this.load});
  final Future<Object?> Function() load;

  @override
  State<_AiQuotasCard> createState() => _AiQuotasCardState();
}

class _AiQuotasCardState extends State<_AiQuotasCard> {
  List<_Row>? _providers;
  String? _error;
  bool _busy = false;

  Future<void> _check() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final res = _Row.from(await widget.load() as Map);
      if (mounted) setState(() => _providers = _rows(res['providers']));
    } catch (e) {
      if (mounted) setState(() => _error = advancedToolError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    return AdvancedToolSection(
      title: strings.aiQuotasTitle,
      description: strings.aiQuotasHint,
      actions: [
        AckwrapActionButton(
          key: const ValueKey('ai-quotas-check'),
          label: strings.aiQuotasCheck,
          icon: Icons.data_usage_rounded,
          onPressed: _busy ? null : _check,
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          if (_busy) const LinearProgressIndicator(),
          if (_error != null) AckwrapNotice(message: _error!, isError: true),
          if (_providers != null)
            for (final p in _providers!)
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  border: Border.all(color: t.line),
                  borderRadius: BorderRadius.circular(t.radiusSmall),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 6,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            p['provider_name'] as String? ?? '',
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                        ),
                        _tag(
                          context,
                          p['supported'] == true
                              ? ((p['plan'] as String? ?? '').isNotEmpty
                                    ? p['plan'] as String
                                    : strings.aiActive)
                              : strings.aiQuotasUnsupported,
                          active:
                              p['supported'] == true &&
                              (p['error'] as String? ?? '').isEmpty,
                        ),
                      ],
                    ),
                    if ((p['error'] as String? ?? '').isNotEmpty)
                      Text(
                        p['error'] as String,
                        style: Theme.of(
                          context,
                        ).textTheme.bodySmall?.copyWith(color: t.error),
                      ),
                    for (final w in _rows(p['windows'])) ...[
                      Row(
                        children: [
                          Expanded(child: Text(w['name'] as String? ?? '')),
                          Text(
                            _quotaWindowSummary(w),
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                      LinearProgressIndicator(
                        value: ((w['used_percent'] as num? ?? 0) / 100)
                            .clamp(0.0, 1.0)
                            .toDouble(),
                      ),
                    ],
                  ],
                ),
              ),
        ],
      ),
    );
  }
}

class _AiBudgetSettingsCard extends StatefulWidget {
  const _AiBudgetSettingsCard({
    required this.settings,
    required this.save,
    required this.busy,
  });
  final _Row settings;
  final Future<void> Function(_Row) save;
  final bool busy;

  @override
  State<_AiBudgetSettingsCard> createState() => _AiBudgetSettingsCardState();
}

class _AiBudgetSettingsCardState extends State<_AiBudgetSettingsCard> {
  late final _retention = TextEditingController(
    text: '${(widget.settings['retention_days'] as num? ?? 30).toInt()}',
  );
  late final _daily = TextEditingController(
    text: '${widget.settings['daily_budget_usd'] ?? 0}',
  );
  late final _monthly = TextEditingController(
    text: '${widget.settings['monthly_budget_usd'] ?? 0}',
  );
  String? _error;

  @override
  void dispose() {
    _retention.dispose();
    _daily.dispose();
    _monthly.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final days = int.tryParse(_retention.text.trim()) ?? 0;
    final daily = double.tryParse(_daily.text.trim());
    final monthly = double.tryParse(_monthly.text.trim());
    if (days < 1 ||
        days > 365 ||
        daily == null ||
        monthly == null ||
        daily < 0 ||
        monthly < 0) {
      setState(() => _error = strings.aiRequired);
      return;
    }
    setState(() => _error = null);
    try {
      await widget.save({
        'retention_days': days,
        'daily_budget_usd': daily,
        'monthly_budget_usd': monthly,
      });
    } catch (e) {
      if (mounted) setState(() => _error = advancedToolError(e));
    }
  }

  @override
  Widget build(BuildContext context) => AdvancedToolSection(
    title: strings.aiBudgetSettings,
    description: strings.aiPriceNote,
    actions: [
      AckwrapActionButton(
        label: strings.aiSaveSettings,
        icon: Icons.save_outlined,
        onPressed: widget.busy ? null : _submit,
      ),
    ],
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        if (_error != null) AckwrapNotice(message: _error!, isError: true),
        AckwrapFormColumns(
          columns: 3,
          children: [
            advancedTextField(
              strings.aiRetentionDays,
              _retention,
              enabled: !widget.busy,
              keyboardType: TextInputType.number,
            ),
            advancedTextField(
              strings.aiDailyBudget,
              _daily,
              enabled: !widget.busy,
            ),
            advancedTextField(
              strings.aiMonthlyBudget,
              _monthly,
              enabled: !widget.busy,
            ),
          ],
        ),
      ],
    ),
  );
}
