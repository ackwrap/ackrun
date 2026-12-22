part of 'ai_workbench_page.dart';

String _count(num value) => value.toInt().toString().replaceAllMapped(
  RegExp(r'(\d)(?=(\d{3})+$)'),
  (m) => '${m[1]},',
);
String _cost(num value) {
  if (value != 0 && value.abs() < 0.00001) {
    return 'USD ${value.toStringAsPrecision(4)}';
  }
  return 'USD ${value.toStringAsFixed(value.abs() < 0.01 ? 5 : 2)}';
}

String _billStatus(_Row r) {
  if (r['metered'] != true) return strings.aiUsageMissing;
  if (r['priced'] != true) return strings.aiRateMissing;
  final cost = r['cost'] as num? ?? 0;
  return cost == 0 ? strings.aiFree : _cost(cost);
}

String _date(DateTime d) => d.toIso8601String().substring(0, 10);

String _formatQuotaNumber(num v) =>
    v == v.roundToDouble() ? _count(v) : v.toStringAsFixed(2);

String _localStamp(num ms) =>
    DateTime.fromMillisecondsSinceEpoch(ms.toInt())
        .toIso8601String()
        .substring(0, 19)
        .replaceFirst('T', ' ');

int _quotaResetMs(_Row w) {
  final n = (w['resets_at'] as num? ?? 0).toInt();
  return n > 0 && n < 100000000000 ? n * 1000 : n;
}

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
    if (w['used_percent'] case final num percent)
      '${percent.toStringAsFixed(1)}%'
    else
      strings.aiQuotaUnknown,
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
  final resetsAt = _quotaResetMs(w) ~/ 1000;
  final countdown = _formatResetCountdown(resetsAt);
  if (countdown.isNotEmpty) {
    parts.add('↻ $countdown');
  }
  return parts.join('  ·  ');
}

List<Widget> _windowActions(int window, ValueChanged<int> onWindow) => [
  for (final n in [1, 7, 30, 90])
    AckwrapChoice(
      label: switch (n) {
        1 => strings.aiToday,
        7 => strings.aiLast7,
        30 => strings.aiLast30,
        _ => strings.aiLast90,
      },
      selected: n == window,
      onPressed: () => onWindow(n),
    ),
];

class _AiTrend extends StatefulWidget {
  const _AiTrend({
    required this.days,
    required this.window,
    required this.onWindow,
    this.recent = const [],
    this.settings = const {},
    this.compact = false,
    this.budget,
  });
  final List<_Row> days;
  final int window;
  final ValueChanged<int> onWindow;
  final List<_Row> recent;
  final _Row settings;
  final bool compact;
  final _Row? budget;
  @override
  State<_AiTrend> createState() => _AiTrendState();
}

class _AiTrendState extends State<_AiTrend> {
  int get window => widget.window;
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
    final todaySpent =
        widget.budget?['day'] as num? ?? value(_date(today), 'cost');
    final monthPrefix = _date(today).substring(0, 7);
    final monthSpent =
        widget.budget?['month'] as num? ??
        widget.days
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
    final retention = widget.settings['retention_days'] as int? ?? 0;
    final costDelta =
        prevCost > 0 &&
            total('priced') > 0 &&
            total('metered') == total('priced') &&
            prevTotal('metered') == prevTotal('priced') &&
            (retention == 0 || retention >= window * 2)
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
            : '${_cost(curCost)}${total('priced') < total('metered') ? ' · ${strings.aiPartialCost}' : ''}${costDelta.isNotEmpty ? ' ($costDelta)' : ''}',
      ),
      if (!widget.compact) (strings.aiAvgFirstByte, avgFirst),
      if (!widget.compact) (strings.aiAvgSpeed, avgSpeed),
    ];
    return AdvancedToolSection(
      title: strings.aiTrend,
      description: strings.aiPriceNote,
      actions: [..._windowActions(window, widget.onWindow)],
      child: Column(
        spacing: 12,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (retention > 0 &&
              (retention < window ||
                  (retention < today.day && monthlyBudget > 0)))
            AckwrapNotice(message: strings.aiRetentionPartial),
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
    this.failed = false,
    this.loading = false,
    this.page = 1,
    this.previous,
    this.next,
    this.onToggleFailed,
    this.filter = '',
    this.onClearFilter,
    this.window = 7,
    this.onWindow,
    this.onOpenSession,
  });
  final List<_Row> rows;
  final VoidCallback? onAll;
  final String initialQuery;
  final ValueChanged<String>? onQueryChanged;
  final bool failed, loading;
  final int page, window;
  final String filter;
  final VoidCallback? previous, next, onToggleFailed, onClearFilter;
  final ValueChanged<int>? onWindow;
  final ValueChanged<String>? onOpenSession;
  @override
  State<_AiRequests> createState() => _AiRequestsState();
}

class _AiRequestsState extends State<_AiRequests> {
  late final TextEditingController _searchCtrl = TextEditingController(
    text: widget.initialQuery,
  );
  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(_AiRequests oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialQuery != widget.initialQuery &&
        _searchCtrl.text != widget.initialQuery) {
      _searchCtrl.text = widget.initialQuery;
    }
  }

  String _tokenValue(_Row r, String field) {
    final ctx = r['context'];
    if (ctx is Map && ctx['${field}_known'] != true) {
      return strings.aiSessionUnknown;
    }
    return _count(r['${field}_tokens'] as num? ?? 0);
  }

  Future<void> _showRequestDetail(BuildContext context, _Row r) {
    final t = AckwrapTokens.of(context);
    final time = DateTime.fromMillisecondsSinceEpoch(r['time'])
        .toIso8601String()
        .substring(0, 19)
        .replaceAll('T', ' ');
    final steps = List<String>.from(r['decision_steps'] ?? []);
    return _showAiDialog<void>(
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
                  _detailRow(
                    strings.aiClients,
                    r['client'] == 'intent-classifier'
                        ? strings.aiClassifierCharge
                        : r['client'] as String,
                  ),
                if ((r['key_name'] as String? ?? '').isNotEmpty)
                  _detailRow(strings.aiCredentials, r['key_name'] as String),
                if ((r['protocol'] as String? ?? '').isNotEmpty)
                  _detailRow(strings.aiProtocol, r['protocol'] as String),
                _detailRow(strings.aiRequestPath, '${r['path'] ?? ''}'),
                if ((r['route'] as String? ?? '').isNotEmpty)
                  _detailRow(strings.aiRouting, r['route'] as String),
                _detailRow(strings.aiProviders, '${r['provider'] ?? ''}'),
                if (r['network'] case final Map trace) ...[
                  _detailRow(strings.aiExitTitle, _exitLabel(_Row.from(trace))),
                  _detailRow(strings.aiExitActual, _actualExit(trace)),
                  if (trace['connect_ms'] != null)
                    _detailRow(
                      strings.aiExitConnection,
                      _connectionLabel(trace),
                    ),
                  if (_networkError(trace['error']) case final message?)
                    _detailRow(strings.aiExitFailure, message),
                ],
                _detailRow(
                  strings.aiAccounts,
                  r['account_name'] as String? ?? strings.aiAccountUnassigned,
                ),
                if ((r['requested_model'] as String? ?? '').isNotEmpty)
                  _detailRow(
                    strings.aiRequestedModel,
                    r['requested_model'] as String,
                  ),
                _detailRow(strings.aiModel, '${r['model'] ?? ''}'),
                _detailRow(strings.aiDuration, '${r['duration_ms'] ?? 0} ms'),
                _detailRow(
                  strings.aiFirstByte,
                  '${r['first_byte_ms'] ?? 0} ms',
                ),
                if ((r['tokens_per_sec'] as num? ?? 0) > 0)
                  _detailRow(
                    strings.aiAvgSpeed,
                    '${(r['tokens_per_sec'] as num).toStringAsFixed(1)} tok/s',
                  ),
                if (r['metered'] == true) ...[
                  if (r['billing'] case final Map billing)
                    ..._billingRows(r, _Row.from(billing))
                  else ...[
                    _detailRow(strings.aiInput, _tokenValue(r, 'input')),
                    _detailRow(strings.aiOutput, _tokenValue(r, 'output')),
                    _detailRow(
                      strings.aiCacheTokens,
                      "R ${_tokenValue(r, 'cache_read')} / W ${_tokenValue(r, 'cache_write')}",
                    ),
                    Text(
                      strings.aiLegacyBilling,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ],
                _detailRow(strings.aiSpent, _billStatus(r)),
                if (r['session_key'] case final String id)
                  _detailRow(strings.aiSessions, _shortSession(id)),
                if (r['context'] != null) _ContextBreakdown(request: r),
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
                      style: Theme.of(context).textTheme.bodySmall
                          ?.copyWith(color: t.secondary),
                    ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          if (r['session_key'] case final String sessionId
              when sessionId.isNotEmpty && widget.onOpenSession != null)
            TextButton(
              key: const ValueKey('ai-request-open-session'),
              onPressed: () {
                Navigator.pop(d);
                widget.onOpenSession!(sessionId);
              },
              child: Text(strings.aiViewSessionRequests),
            ),
          TextButton(
            onPressed: () => Navigator.pop(d),
            child: Text(strings.aiClose),
          ),
        ],
      ),
    );
  }

  List<Widget> _billingRows(_Row r, _Row b) {
    final rates = _Row.from(b['rates'] as Map? ?? const {});
    final fields = {
      'input': strings.aiUncachedInput,
      'output': strings.aiOutput,
      'cache_read': strings.aiCacheRead,
      'cache_write': strings.aiCacheWrite,
    };
    return [
      const Divider(height: 12),
      _detailRow(
        strings.aiReportedInput,
        r['context'] != null && r['context']['input_known'] != true
            ? strings.aiSessionUnknown
            : _count(b['reported_input'] as num? ?? 0),
      ),
      _detailRow(
        strings.aiIncludedCache,
        r['context'] != null &&
                r['context']['cache_read_known'] != true &&
                r['context']['cache_write_known'] != true
            ? strings.aiSessionUnknown
            : _count(b['included_cache'] as num? ?? 0),
      ),
      if (b['effective_at'] case final num time)
        _detailRow(strings.aiPriceSince, _localStamp(time)),
      Text(
        strings.aiRateSnapshot,
        style: Theme.of(context).textTheme.bodySmall,
      ),
      for (final e in fields.entries)
        Builder(
          builder: (_) {
            if (r['context'] case final Map ctx) {
              if (ctx['${e.key}_known'] != true) {
                return _detailRow(e.value, strings.aiSessionUnknown);
              }
            }
            final tokens = r['${e.key}_tokens'] as num? ?? 0;
            final rate = rates[e.key] as num?;
            final amount = rate == null ? '—' : _cost(tokens * rate / 1000000);
            return _detailRow(
              e.value,
              "${_count(tokens)} × ${rate ?? '—'}  ·  $amount",
            );
          },
        ),
      if (b['cache_savings'] case final num saved)
        _detailRow(strings.aiCacheSavings, _cost(saved)),
    ];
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
    final rows = compact ? widget.rows.take(4) : widget.rows;
    return AdvancedToolSection(
      title: compact ? strings.aiLastRequests : strings.aiHistory,
      description: strings.aiRequestHint,
      actions: [
        if (compact)
          _aiAction(
            label: strings.aiDetails,
            icon: Icons.arrow_forward,
            onPressed: widget.onAll,
          )
        else ...[
          ..._windowActions(widget.window, widget.onWindow!),
          AckwrapChoice(
            label: strings.aiFailures,
            selected: widget.failed,
            onPressed: widget.onToggleFailed!,
          ),
        ],
      ],
      child: Column(
        spacing: 10,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!compact && widget.filter.isNotEmpty)
            Align(
              alignment: Alignment.centerLeft,
              child: InputChip(
                key: const ValueKey('ai-history-filter'),
                label: Text(widget.filter),
                onDeleted: widget.onClearFilter,
              ),
            ),
          if (!compact)
            TextField(
              key: const ValueKey('ai-history-search'),
              controller: _searchCtrl,
              onChanged: widget.onQueryChanged,
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search),
                hintText: strings.aiFilterRequests,
                suffixIcon: widget.initialQuery.isEmpty
                    ? null
                    : IconButton(
                        onPressed: () {
                          _searchCtrl.clear();
                          widget.onQueryChanged?.call('');
                        },
                        icon: const Icon(Icons.close_rounded, size: 18),
                      ),
              ),
            ),
          if (widget.loading)
            const LinearProgressIndicator()
          else if (rows.isEmpty)
            Text(
              widget.initialQuery.isEmpty &&
                      !widget.failed &&
                      widget.filter.isEmpty
                  ? strings.aiNothing
                  : strings.aiNoMatching,
            ),
          for (final (i, r) in rows.indexed) ...[
            if (i > 0) const Divider(height: 1),
            _request(context, r, t, compact),
          ],
          if (!compact && (widget.previous != null || widget.next != null))
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                IconButton(
                  tooltip: strings.aiPrev,
                  onPressed: widget.previous,
                  icon: const Icon(Icons.chevron_left),
                ),
                Text('${widget.page}'),
                IconButton(
                  tooltip: strings.aiNext,
                  onPressed: widget.next,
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
      key: ValueKey(
        r['row_id'] != null
            ? 'ai-request-row-${r['row_id']}'
            : 'ai-request-row-${r['time']}-${r['model']}',
      ),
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
                  Text(
                    r['client'] == 'intent-classifier'
                        ? strings.aiClassifierCharge
                        : r['client'] as String,
                    style: secondary,
                  ),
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
                    "↓ ${_tokenValue(r, 'input')}   ↑ ${_tokenValue(r, 'output')}",
                    style: secondary,
                  ),
                if ((r['cache_read_tokens'] as num? ?? 0) > 0 ||
                    (r['cache_write_tokens'] as num? ?? 0) > 0)
                  Text(
                    "${strings.aiCacheTokens} R ${_tokenValue(r, 'cache_read')} / W ${_tokenValue(r, 'cache_write')}",
                    style: secondary,
                  ),
                if (r['account_name'] case final String name)
                  Text(name, style: secondary),
                Text(_billStatus(r), style: secondary),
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

String _quotaTitle(_Row p) => [
  p['provider_name'],
  p['account_name'],
].whereType<String>().where((s) => s.isNotEmpty).join(' · ');

String? _resetNotice(_Row w) {
  final ms = _quotaResetMs(w);
  if (ms <= 0) return null;
  final left = ms - DateTime.now().millisecondsSinceEpoch;
  if (left <= 0) return strings.aiResetPassed;
  if (left <= const Duration(minutes: 15).inMilliseconds) {
    return strings.aiResetSoon;
  }
  return null;
}

String _quotaState(_Row p) {
  if (p['error'] == 'AI_ACCOUNT_UNAVAILABLE') {
    return strings.aiAccountUnavailable;
  }
  if (p['error'] == 'AI_ACCOUNT_DISABLED') return strings.aiDisabled;
  if (_expiredAccount(p) || p['error'] == 'AI_ACCOUNT_EXPIRED') {
    return strings.aiAccountExpired;
  }
  if (_networkError(p['error']) case final message?) return message;
  if (p['error'] == 'AI_QUOTA_AUTH') return strings.aiQuotaDenied;
  if (p['error'] == 'AI_QUOTA_LIMIT') return strings.aiQuotaLimited;
  if (p['error'] == 'AI_ACCOUNT_CHANGED') return strings.aiAccountChanged;
  if ((p['error'] as String? ?? '').isNotEmpty) return strings.aiQuotaFailed;
  if (p['supported'] != true) return strings.aiQuotasUnsupported;
  if (_rows(p['windows']).isEmpty) return strings.aiQuotaUnknown;
  return (p['plan'] as String? ?? '').isNotEmpty
      ? p['plan'] as String
      : strings.aiQuotaReported;
}

extension _AccountQuotas on _AiWorkbenchPageState {
  List<_Row>? get _visibleQuotas {
    final snapshot = _quotaSnapshot;
    if (snapshot == null) return null;
    final all = {
      for (final p in providers)
        if (p['enabled'] == true) p['id']: p,
    };
    return snapshot.where((q) {
      final p = all[q['provider_id']];
      if (p == null) return false;
      final accounts = _rows(p['accounts']);
      if (q['account_id'] == null) return accounts.isEmpty;
      return accounts.any(
        (a) =>
            a['id'] == q['account_id'] &&
            a['revision'] == q['account_revision'],
      );
    }).toList();
  }

  Future<void> _checkQuotas() async {
    final call = widget.call;
    if (call == null || _quotaBusy) return;
    final generation = ++_quotaGeneration;
    _updateState(() {
      _quotaBusy = true;
      _quotaError = null;
      _quotaSnapshot = null;
    });
    _quotaTicker?.cancel();
    try {
      final res = _Row.from(await call(ManagementRoute.getAiQuotas) as Map);
      if (!mounted || generation != _quotaGeneration) return;
      final snapshot = _rows(res['providers']);
      _quotaSnapshot = snapshot;
      if (snapshot.any(
        (p) => p['expires_at'] != null || p['error'] == 'AI_ACCOUNT_CHANGED',
      )) {
        _queueLiveRefresh();
      }
      if (snapshot.any(
        (p) =>
            p['expires_at'] != null ||
            _rows(p['windows']).any((w) => _quotaResetMs(w) > 0),
      )) {
        _quotaTicker = Timer.periodic(const Duration(minutes: 1), (_) {
          if (mounted) _updateState(() {});
        });
      }
    } catch (e) {
      if (mounted && generation == _quotaGeneration) {
        _quotaError = advancedToolError(e);
      }
    } finally {
      if (mounted && generation == _quotaGeneration) {
        _updateState(() => _quotaBusy = false);
      }
    }
  }

  List<Widget> _quotaReminders() {
    final due = <String>{};
    for (final p in _visibleQuotas ?? const <_Row>[]) {
      if (_expiredAccount(p)) continue;
      for (final w in _rows(p['windows'])) {
        final ms = _quotaResetMs(w);
        if (ms > DateTime.now().millisecondsSinceEpoch &&
            _resetNotice(w) != null) {
          due.add(_quotaTitle(p));
        }
      }
    }
    return [
      if (due.isNotEmpty)
        AckwrapNotice(message: "${strings.aiResetSoon} · ${due.join(', ')}"),
    ];
  }
}

class _AiQuotasCard extends StatelessWidget {
  const _AiQuotasCard({
    required this.rows,
    required this.check,
    required this.error,
    required this.busy,
  });
  final List<_Row>? rows;
  final VoidCallback check;
  final String? error;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    return AdvancedToolSection(
      title: strings.aiQuotasTitle,
      description: strings.aiQuotasHint,
      actions: [
        _aiAction(
          key: const ValueKey('ai-quotas-check'),
          label: strings.aiQuotasCheck,
          icon: Icons.data_usage_rounded,
          onPressed: busy ? null : check,
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          if (busy) const LinearProgressIndicator(),
          if (error != null) AckwrapNotice(message: error!, isError: true),
          if (rows != null && rows!.isEmpty) Text(strings.aiQuotaEmpty),
          for (final p in rows ?? const <_Row>[])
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
                  Wrap(
                    spacing: 12,
                    runSpacing: 4,
                    children: [
                      Text(
                        _quotaTitle(p),
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      Text(
                        _quotaState(p),
                        style: TextStyle(
                          color: p['error'] != null || _expiredAccount(p)
                              ? t.warning
                              : t.secondary,
                        ),
                      ),
                    ],
                  ),
                  if (p['checked_at'] != null || p['expires_at'] != null)
                    Text(
                      [
                        if (p['checked_at'] case final num time)
                          "${strings.aiQuotaChecked} ${_localStamp(time)}",
                        if (p['expires_at'] case final num time)
                          "${strings.aiAccountExpiry} ${_localStamp(time)}",
                      ].join(' · '),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  for (final w in _rows(p['windows'])) ...[
                    Wrap(
                      spacing: 12,
                      runSpacing: 4,
                      children: [
                        Text(w['name'] as String? ?? ''),
                        Text(
                          _quotaWindowSummary(w),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        if ((w['used_percent'] as num? ?? -1) >= 100 &&
                            (_quotaResetMs(w) == 0 ||
                                _quotaResetMs(w) >
                                    DateTime.now().millisecondsSinceEpoch))
                          Text(
                            strings.aiQuotaExhausted,
                            style: TextStyle(color: t.error),
                          ),
                        if (_resetNotice(w) case final message?)
                          Text(message, style: TextStyle(color: t.warning)),
                      ],
                    ),
                    if (w['used_percent'] case final num used)
                      LinearProgressIndicator(
                        value: (used / 100).clamp(0.0, 1.0).toDouble(),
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
      _aiAction(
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
