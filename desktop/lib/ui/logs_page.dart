import 'package:flutter/material.dart';

import '../ackwrap_api.dart';
import 'desktop_session.dart';
import 'shared.dart';

class LogsPage extends StatelessWidget {
  const LogsPage({super.key, required this.session});

  final DesktopSession session;

  @override
  Widget build(BuildContext context) {
    final logs = session.logs;
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 10),
          child: Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            runSpacing: 6,
            children: [
              SegmentedButton<LogSource>(
                segments: const [
                  ButtonSegment(value: LogSource.core, label: Text('核心')),
                  ButtonSegment(value: LogSource.app, label: Text('应用')),
                ],
                selected: {session.logSource},
                onSelectionChanged: (sources) =>
                    session.showLogs(sources.single),
              ),
              if (session.isOnline)
                StatusPill(
                  label: session.realtimeLive ? '实时更新' : '定时刷新',
                  icon: session.realtimeLive ? Icons.bolt_outlined : Icons.sync,
                  highlight: session.realtimeLive,
                ),
              Text(
                '最近 ${DesktopSession.logLimit} 条 · 最新在前',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        if (session.logsError case final error?)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: InlineNotice(message: error, isError: true),
          ),
        Expanded(
          child: logs.isEmpty
              ? PagePlaceholder(
                  message: !session.isOnline
                      ? '连接本机服务后可查看日志。'
                      : session.logsError != null
                      ? '暂时无法显示日志。'
                      : session.logsLoaded
                      ? '没有日志记录。'
                      : '正在读取日志历史…',
                  icon: Icons.receipt_long_outlined,
                  loading:
                      session.status == ConnectionStatus.checking ||
                      (session.isOnline &&
                          !session.logsLoaded &&
                          session.logsError == null),
                )
              : SelectionArea(
                  child: ListView.separated(
                    key: ValueKey(session.logSource),
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                    itemCount: logs.length,
                    separatorBuilder: (context, index) =>
                        const Divider(height: 1),
                    itemBuilder: (context, index) =>
                        _LogRow(entry: logs[index]),
                  ),
                ),
        ),
      ],
    );
  }
}

class _LogRow extends StatelessWidget {
  const _LogRow({required this.entry});

  final LogEntry entry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final level = entry.level.toLowerCase();
    final levelColor = switch (level) {
      'error' || 'fatal' || 'panic' => colors.error,
      'warn' || 'warning' => colors.tertiary,
      _ => colors.primary,
    };
    final time = entry.time.toLocal();
    String pad(int value) => '$value'.padLeft(2, '0');
    final timeLabel =
        '${pad(time.month)}-${pad(time.day)} '
        '${pad(time.hour)}:${pad(time.minute)}:${pad(time.second)}';
    final tag = entry.tag;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 9),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 2,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(timeLabel, style: theme.textTheme.labelSmall),
              if (level.isNotEmpty)
                Text(
                  level.toUpperCase(),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: levelColor,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              if (tag != null && tag.isNotEmpty)
                Text(
                  tag,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Text(entry.message, style: theme.textTheme.bodyMedium),
        ],
      ),
    );
  }
}
