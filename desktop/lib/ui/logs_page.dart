import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;

import '../ackwrap_api.dart';
import 'desktop_session.dart';

class LogsPage extends StatefulWidget {
  const LogsPage({super.key, required this.session});

  final DesktopSession session;

  @override
  State<LogsPage> createState() => _LogsPageState();
}

class _LogsPageState extends State<LogsPage> {
  String _query = '';
  _LogFilter _filter = _LogFilter.all;
  bool _following = true;
  final _scroll = ScrollController(keepScrollOffset: false);

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _toggleFollow() {
    setState(() => _following = !_following);
    if (_following && _scroll.hasClients) _scroll.jumpTo(0);
  }

  Future<void> _confirmClear() async {
    final session = widget.session;
    final owner = session.connectionIdentity;
    final source = session.logSource;
    final label = source == LogSource.core ? '核心' : '应用';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AckwrapDialog(
        size: AckwrapDialogSize.small,
        title: Text('清空$label日志？'),
        content: const Text('将清空本机后端中这一类的日志记录，不影响另一类。此操作不可撤销。'),
        actions: [
          OutlinedButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: ackwrapButtonStyle(
              context,
              variant: AckwrapButtonVariant.danger,
            ),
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
    final t = AckwrapTokens.of(context);
    final query = _query.trim().toLowerCase();
    final matching = logs
        .where((entry) {
          final level = entry.level.toLowerCase();
          final matchesLevel = switch (_filter) {
            _LogFilter.all => true,
            _LogFilter.trace => level == 'trace',
            _LogFilter.debug => level == 'debug',
            _LogFilter.info => level == 'info',
            _LogFilter.warn => level == 'warning' || level == 'warn',
            _ => level == _filter.name,
          };
          return matchesLevel &&
              (query.isEmpty ||
                  entry.message.toLowerCase().contains(query) ||
                  (entry.tag?.toLowerCase().contains(query) ?? false));
        })
        .toList(growable: false);
    final narrow = MediaQuery.sizeOf(context).width < 650;
    final inset = narrow ? 16.0 : 28.0;
    final small = ackwrapButtonStyle(context, size: AckwrapButtonSize.small);
    return Padding(
      padding: EdgeInsets.fromLTRB(inset, 8, inset, 16),
      child: Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 10,
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final (source, label) in const [
                    (LogSource.core, 'sing-box 核心日志'),
                    (LogSource.app, 'Ackwrap 应用日志'),
                  ])
                    AckwrapChoice(
                      label: label,
                      tab: true,
                      selected: session.logSource == source,
                      onPressed: () {
                        if (session.logSource == source) return;
                        setState(() => _filter = _LogFilter.all);
                        session.showLogs(source);
                        if (_scroll.hasClients) _scroll.jumpTo(0);
                      },
                    ),
                ],
              ),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final item in _LogFilter.values)
                    AckwrapChoice(
                      label: item == _LogFilter.all ? '全部' : item.name,
                      selected: _filter == item,
                      onPressed: () => setState(() => _filter = item),
                    ),
                  AckwrapChoice(
                    label: _following ? '跟随中' : '跟随',
                    selected: _following,
                    onPressed: _toggleFollow,
                  ),
                  FilledButton(
                    style: ackwrapButtonStyle(
                      context,
                      variant: AckwrapButtonVariant.danger,
                      size: AckwrapButtonSize.small,
                    ),
                    onPressed: session.canClearLogs ? _confirmClear : null,
                    child: const Text('清空'),
                  ),
                ],
              ),
              TextField(
                onChanged: (value) => setState(() => _query = value),
                decoration: const InputDecoration(
                  hintText: '搜索日志内容',
                  prefixIcon: Icon(Icons.search_rounded, size: 15),
                ),
              ),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    '已缓存 ${logs.length} 行 · 当前显示 ${matching.length} 行',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: t.tertiary,
                    ),
                  ),
                  if (session.isOnline)
                    Text(
                      session.realtimeLive ? '实时更新' : '定时刷新',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: session.realtimeLive ? t.success : t.tertiary,
                      ),
                    ),
                  if (session.logsError != null)
                    OutlinedButton(
                      style: small,
                      onPressed: session.refresh,
                      child: const Text('重试'),
                    ),
                ],
              ),
              if (session.logsError case final error?)
                AckwrapNotice(message: error, isError: true),
              Expanded(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(t.radiusLarge),
                    border: Border.all(color: t.border),
                  ),
                  child: matching.isEmpty
                      ? AckwrapEmptyState(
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
                      : SelectionArea(
                          child: NotificationListener<UserScrollNotification>(
                            onNotification: (event) {
                              if (_following &&
                                  event.direction == ScrollDirection.reverse) {
                                setState(() => _following = false);
                              }
                              return false;
                            },
                            child: ListView.builder(
                              controller: _scroll,
                              key: ValueKey(session.logSource),
                              padding: const EdgeInsets.all(12),
                              itemCount: matching.length,
                              itemBuilder: (context, index) =>
                                  _LogRow(entry: matching[index]),
                            ),
                          ),
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

enum _LogFilter { all, trace, debug, info, warn, error, fatal, panic }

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
        '${pad(time.hour)}:${pad(time.minute)}:${pad(time.second)}';
    final tag = entry.tag;
    final type = theme.textTheme.bodySmall?.copyWith(
      fontFamily: 'Consolas',
      fontFamilyFallback: const ['Microsoft YaHei'],
      color: colors.onSurfaceVariant,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final time = Text(
            timeLabel,
            style: type?.copyWith(color: colors.outline),
          );
          final severity = Text(
            level,
            style: type?.copyWith(color: levelColor),
          );
          final message = tag == null || tag.isEmpty
              ? Text(entry.message, style: type)
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(tag, style: type?.copyWith(color: colors.outline)),
                    Text(entry.message, style: type),
                  ],
                );
          return constraints.maxWidth <
                  MediaQuery.textScalerOf(context).scale(310)
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(spacing: 8, children: [time, severity]),
                    message,
                  ],
                )
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 8,
                  children: [
                    SizedBox(
                      width: MediaQuery.textScalerOf(context).scale(82),
                      child: time,
                    ),
                    SizedBox(
                      width: MediaQuery.textScalerOf(context).scale(58),
                      child: severity,
                    ),
                    Expanded(child: message),
                  ],
                );
        },
      ),
    );
  }
}
