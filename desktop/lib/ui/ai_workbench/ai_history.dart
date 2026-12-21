part of 'ai_workbench_page.dart';

String _count(num value) => value.toInt().toString().replaceAllMapped(
  RegExp(r'(\d)(?=(\d{3})+$)'),
  (m) => '${m[1]},',
);
String _cost(num value) => 'USD ${value.toStringAsFixed(value < 0.01 ? 5 : 2)}';
String _date(DateTime d) => d.toIso8601String().substring(0, 10);

class _AiTrend extends StatefulWidget {
  const _AiTrend({required this.days, this.compact = false});
  final List<_Row> days;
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
    final totals = [
      (strings.aiRequests, _count(total('count'))),
      (
        strings.aiInput,
        total('metered') == 0 ? '—' : _count(total('input_tokens')),
      ),
      (
        strings.aiOutput,
        total('metered') == 0 ? '—' : _count(total('output_tokens')),
      ),
      (strings.aiSpent, total('priced') == 0 ? '—' : _cost(total('cost'))),
    ];
    return AdvancedToolSection(
      title: strings.aiTrend,
      description: strings.aiPriceNote,
      actions: [
        for (final n in [1, 7, 30])
          AckwrapChoice(
            label: n == 1
                ? strings.aiToday
                : n == 7
                ? strings.aiLast7
                : strings.aiLast30,
            selected: n == window,
            onPressed: () => setState(() => window = n),
          ),
      ],
      child: Column(
        spacing: 12,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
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
  const _AiRequests({required this.rows, this.onAll});
  final List<_Row> rows;
  final VoidCallback? onAll;
  @override
  State<_AiRequests> createState() => _AiRequestsState();
}

class _AiRequestsState extends State<_AiRequests> {
  String query = '';
  bool failed = false;
  int page = 0;
  @override
  void didUpdateWidget(_AiRequests oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.rows.length != widget.rows.length) page = 0;
  }

  @override
  Widget build(BuildContext context) {
    final compact = widget.onAll != null;
    final t = AckwrapTokens.of(context);
    final matches = widget.rows
        .where(
          (r) =>
              (!failed || r['status'] >= 400) &&
              [
                'provider',
                'route',
                'status',
                'model',
              ].any((key) => r[key].toString().toLowerCase().contains(query)),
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
              onChanged: (v) => setState(() {
                query = v.trim().toLowerCase();
                page = 0;
              }),
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search),
                hintText: strings.aiFilterRequests,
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
    return Column(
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
              child: Text(target, maxLines: 2, overflow: TextOverflow.ellipsis),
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
            if (!compact) Text(r['path'], style: secondary),
            if (!compact)
              Text(
                "${strings.aiFirstByte} ${r['first_byte_ms']} ms",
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
            if (r['priced'] == true) Text(_cost(r['cost']), style: secondary),
            if (r['attempts'] > 1)
              Text(
                "${strings.aiAttempts} ${r['attempts']}",
                style: TextStyle(color: t.warning),
              ),
          ],
        ),
      ],
    );
  }
}

class _ProviderTotals extends StatelessWidget {
  const _ProviderTotals({required this.rows});
  final List<_Row> rows;
  @override
  Widget build(BuildContext context) {
    final groups = <String, List<_Row>>{};
    for (final r in rows) {
      (groups[r['provider']] ??= []).add(r);
    }
    return AdvancedToolSection(
      title: strings.aiByProvider,
      description: strings.aiLast200,
      actions: const [],
      child: Column(
        spacing: 12,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (rows.isEmpty) Text(strings.aiNothing),
          for (final entry in groups.entries)
            Wrap(
              spacing: 22,
              runSpacing: 6,
              children: [
                Text(entry.key, style: Theme.of(context).textTheme.titleSmall),
                Text('${strings.aiRequests}  ${entry.value.length}'),
                Text(
                  '${strings.aiFailed}  ${entry.value.where((r) => r['status'] >= 400).length}',
                ),
                if (entry.value.any((r) => r['metered'] == true))
                  Text(
                    "${_count(entry.value.fold<num>(0, (v, r) => v + r['input_tokens'] + r['output_tokens']))} Token",
                  ),
                if (entry.value.any((r) => r['priced'] == true))
                  Text(
                    _cost(entry.value.fold<num>(0, (v, r) => v + r['cost'])),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}
