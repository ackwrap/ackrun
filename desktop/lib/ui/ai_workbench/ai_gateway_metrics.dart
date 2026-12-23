part of 'ai_workbench_page.dart';

class _GatewayMetrics extends StatelessWidget {
  const _GatewayMetrics({required this.status});
  final Map<String, dynamic> status;

  String _number(Object? raw) {
    if (raw is! int) return '—';
    return raw.toString().replaceAllMapped(
      RegExp(r'(\d)(?=(\d{3})+$)'),
      (m) => '${m[1]},',
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context).textTheme;
    final measured = (status['metered'] as int? ?? 0) > 0;
    final items = [
      (
        strings.aiRequests,
        _number(status['requests']),
        Icons.swap_vert_rounded,
        t.accent,
      ),
      (
        strings.aiFailed,
        _number(status['failed']),
        Icons.error_outline_rounded,
        (status['failed'] ?? 0) == 0 ? t.secondary : t.error,
      ),
      (
        strings.aiInput,
        measured ? _number(status['input_tokens']) : '—',
        Icons.south_west_rounded,
        t.download,
      ),
      (
        strings.aiOutput,
        measured ? _number(status['output_tokens']) : '—',
        Icons.north_east_rounded,
        t.success,
      ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        Wrap(
          spacing: 12,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                color: t.successWash,
                borderRadius: BorderRadius.circular(20),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.circle, size: 8, color: t.success),
                    const SizedBox(width: 7),
                    Text(
                      switch (status['protocol']) {
                        'openai' => strings.aiOpen,
                        'anthropic' => 'Anthropic',
                        _ => strings.aiGemini,
                      },
                      style: theme.bodySmall?.copyWith(color: t.success),
                    ),
                  ],
                ),
              ),
            ),
            Text(
              '${strings.aiMetered}  ${_number(status['metered'])}',
              style: theme.bodySmall?.copyWith(color: t.secondary),
            ),
            if ((status['cache_read_tokens'] as int? ?? 0) > 0 ||
                (status['cache_write_tokens'] as int? ?? 0) > 0)
              Text(
                '${strings.aiCacheTokens}  R ${_number(status['cache_read_tokens'] ?? 0)} / W ${_number(status['cache_write_tokens'] ?? 0)}',
                style: theme.bodySmall?.copyWith(color: t.secondary),
              ),
          ],
        ),
        LayoutBuilder(
          builder: (context, box) {
            final cols = box.maxWidth >= 680
                ? 4
                : box.maxWidth >= 280
                ? 2
                : 1;
            return Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                for (final item in items)
                  Container(
                    width: (box.maxWidth - (cols - 1) * 10) / cols,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      color: t.panelInset(context),
                      borderRadius: BorderRadius.circular(t.radiusMedium),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 6,
                      children: [
                        Row(
                          children: [
                            Icon(item.$3, size: 16, color: item.$4),
                            const SizedBox(width: 7),
                            Flexible(
                              child: Text(
                                item.$1,
                                style: theme.bodySmall?.copyWith(
                                  color: t.secondary,
                                ),
                              ),
                            ),
                          ],
                        ),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            item.$2,
                            style: theme.titleLarge?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}
