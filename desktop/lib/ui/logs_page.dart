import 'package:flutter/material.dart';

import '../ackwrap_api.dart';
import 'desktop_session.dart';
import 'shared.dart';

class LogsPage extends StatefulWidget {
  const LogsPage({super.key, required this.session});

  final DesktopSession session;

  @override
  State<LogsPage> createState() => _LogsPageState();
}

class _LogsPageState extends State<LogsPage> {
  String _query = '';
  _LogFilter _filter = _LogFilter.all;

  Future<void> _confirmClear() async {
    final session = widget.session;
    final owner = session.connectionIdentity;
    final source = session.logSource;
    final label = source == LogSource.core ? '核心' : '应用';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('清空$label日志？'),
        content: const Text('将清空本机后端中这一类的日志记录，不影响另一类。此操作不可撤销。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('确认清空'),
          ),
        ],
      ),
    );
    if (mounted && confirmed == true) session.clearVisibleLogs(owner, source);
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final logs = session.logs;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final query = _query.trim().toLowerCase();
    final matching = logs
        .where((entry) {
          final level = entry.level.toLowerCase();
          final matchesLevel = switch (_filter) {
            _LogFilter.all => true,
            _LogFilter.trace => level == 'trace',
            _LogFilter.debug => level == 'debug',
            _LogFilter.info => level == 'info',
            _LogFilter.warning => const {'warning', 'warn'}.contains(level),
            _LogFilter.error => const {
              'error',
              'fatal',
              'panic',
            }.contains(level),
          };
          return matchesLevel &&
              (query.isEmpty ||
                  entry.message.toLowerCase().contains(query) ||
                  (entry.tag?.toLowerCase().contains(query) ?? false));
        })
        .toList(growable: false);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 4, 18, 8),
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
                '显示 ${matching.length} 条 · 最新在前',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              OutlinedButton.icon(
                onPressed: session.canClearLogs ? _confirmClear : null,
                icon: const Icon(Icons.delete_outline, size: 17),
                label: const Text('清空'),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 0, 18, 9),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  onChanged: (value) => setState(() => _query = value),
                  decoration: const InputDecoration(
                    hintText: '搜索日志内容',
                    prefixIcon: Icon(Icons.search_rounded, size: 20),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              PopupMenuButton<_LogFilter>(
                iconColor: _filter == _LogFilter.all
                    ? colors.onSurfaceVariant
                    : colors.primary,
                icon: const Icon(Icons.filter_list_rounded),
                tooltip: '筛选日志级别',
                initialValue: _filter,
                onSelected: (value) => setState(() => _filter = value),
                itemBuilder: (context) => const [
                  PopupMenuItem(value: _LogFilter.all, child: Text('全部级别')),
                  PopupMenuItem(value: _LogFilter.trace, child: Text('Trace')),
                  PopupMenuItem(value: _LogFilter.debug, child: Text('Debug')),
                  PopupMenuItem(value: _LogFilter.info, child: Text('Info')),
                  PopupMenuItem(value: _LogFilter.warning, child: Text('仅警告')),
                  PopupMenuItem(value: _LogFilter.error, child: Text('仅错误')),
                ],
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
          child: matching.isEmpty
              ? PagePlaceholder(
                  message: !session.isOnline
                      ? '连接本机服务后可查看日志。'
                      : session.logsError != null
                      ? '暂时无法显示日志。'
                      : logs.isNotEmpty
                      ? '没有匹配的日志。'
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
              : Padding(
                  padding: const EdgeInsets.fromLTRB(18, 0, 18, 12),
                  child: Card(
                    margin: EdgeInsets.zero,
                    child: SelectionArea(
                      child: ListView.separated(
                        key: ValueKey(session.logSource),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 4,
                        ),
                        itemCount: matching.length,
                        separatorBuilder: (context, index) =>
                            const Divider(height: 1),
                        itemBuilder: (context, index) =>
                            _LogRow(entry: matching[index]),
                      ),
                    ),
                  ),
                ),
        ),
      ],
    );
  }
}

enum _LogFilter { all, trace, debug, info, warning, error }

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
