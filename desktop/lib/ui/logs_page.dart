import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show SemanticsRole;
import 'package:flutter/services.dart';

import '../ackwrap_api.dart' show LogEntry, LogSource;
import 'desktop_session.dart';
import 'source_widgets.dart' show SourceDialogScope;
import 'workspace_page_insets.dart';

part 'logs_controls.dart';
part 'logs_viewport.dart';

class LogsPage extends StatefulWidget {
  const LogsPage({super.key, required this.session});

  final DesktopSession session;

  @override
  State<LogsPage> createState() => _LogsPageState();
}

class _LogsPageState extends State<LogsPage> {
  final _dialogs = SourceDialogScope();
  final _pageScroll = ScrollController();
  final _search = TextEditingController();
  final _searchOpener = FocusNode();
  final _searchFocus = FocusNode();
  _LogFilter _filter = _LogFilter.all;
  bool _following = true;
  bool _searchOpen = false;
  bool _pageOverflow = false;

  @override
  void dispose() {
    _dialogs.dispose();
    _pageScroll.dispose();
    _search.dispose();
    _searchOpener.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _openSearch() {
    if (_dialogs.isOpen) return;
    if (!_searchOpen) setState(() => _searchOpen = true);
    _searchFocus.requestFocus();
  }

  void _closeSearch() {
    if (!_searchOpen) return;
    setState(() {
      _search.clear();
      _searchOpen = false;
    });
    _searchOpener.requestFocus();
  }

  void _selectSource(LogSource source) {
    if (widget.session.logSource == source) return;
    setState(() => _filter = _LogFilter.all);
    widget.session.showLogs(source);
  }

  void _pause() {
    if (_following) setState(() => _following = false);
  }

  Future<void> _confirmClear() async {
    final session = widget.session;
    if (!session.canClearLogs || _dialogs.isOpen) return;
    final owner = session.connectionIdentity;
    final source = session.logSource;
    final confirmed = await _dialogs.show<bool>(
      context,
      (context) => _ClearLogsDialog(source: source),
      dismissible: true,
    );
    if (mounted && confirmed == true) session.clearVisibleLogs(owner, source);
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final source = session.logSource;
    final logs = session.logs;
    final query = _search.text.trim().toLowerCase();
    final matching =
        logs.where((entry) {
          final level = _logLevel(entry.level);
          return (_filter == _LogFilter.all || level == _filter.name) &&
              (query.isEmpty ||
                  entry.message.toLowerCase().contains(query) ||
                  (entry.tag?.toLowerCase().contains(query) ?? false));
        }).toList()..sort((a, b) {
          final order = a.time.compareTo(b.time);
          return order == 0 ? a.id.compareTo(b.id) : order;
        });
    final empty = !session.isOnline
        ? (session.status == ConnectionStatus.checking
              ? '正在读取日志历史…'
              : '连接本机服务后可查看日志。')
        : session.logsError != null && logs.isEmpty
        ? '暂时无法显示日志。'
        : matching.isNotEmpty
        ? null
        : logs.isNotEmpty
        ? (query.isEmpty ? '没有符合当前级别的日志' : '没有匹配的日志。')
        : session.logsLoaded
        ? '暂无${source.title}'
        : '正在读取日志历史…';
    final t = AckwrapTokens.of(context);
    final width = MediaQuery.sizeOf(context).width;
    final narrow = width < 640;
    final inset = width >= 1024 ? 28.0 : (narrow ? 16.0 : 24.0);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyF, control: true):
            _openSearch,
      },
      child: LayoutBuilder(
        builder: (context, constraints) =>
            NotificationListener<ScrollMetricsNotification>(
              onNotification: (notification) {
                if (notification.depth != 0 ||
                    notification.metrics.axis != Axis.vertical) {
                  return false;
                }
                final overflow = notification.metrics.maxScrollExtent > .5;
                if (_pageOverflow != overflow) {
                  setState(() => _pageOverflow = overflow);
                }
                return false;
              },
              child: AckwrapScrollbar(
                controller: _pageScroll,
                thumbColor: t.pageScrollThumb,
                child: SingleChildScrollView(
                  key: const ValueKey('logs-page-scroll'),
                  controller: _pageScroll,
                  primary: false,
                  padding:
                      WorkspacePageInsets.maybeOf(context) ??
                      EdgeInsets.fromLTRB(
                        inset,
                        narrow ? 16 : 20,
                        inset + (_pageOverflow ? 15 : 0),
                        28,
                      ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 16,
                    children: [
                      Container(
                        key: const ValueKey('logs-card'),
                        decoration: BoxDecoration(
                          color: t.card,
                          border: Border.all(color: t.cardBorder),
                          borderRadius: BorderRadius.circular(t.radiusCard),
                          boxShadow: t.cardShadows,
                        ),
                        padding: const EdgeInsets.all(20),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _LogControls(
                              source: source,
                              onSelectSource: _selectSource,
                              filter: _filter,
                              onFilter: (filter) =>
                                  setState(() => _filter = filter),
                              following: _following,
                              onFollow: () =>
                                  setState(() => _following = !_following),
                              searchOpen: _searchOpen,
                              searchOpener: _searchOpener,
                              onSearch: _searchOpen
                                  ? _closeSearch
                                  : _openSearch,
                              onRefresh: session.endpoint == null
                                  ? null
                                  : session.refresh,
                              clearing: session.clearingVisibleLogs,
                              onClear: session.canClearLogs
                                  ? _confirmClear
                                  : null,
                            ),
                            if (_searchOpen) ...[
                              const SizedBox(height: 12),
                              CallbackShortcuts(
                                bindings: {
                                  const SingleActivator(
                                    LogicalKeyboardKey.escape,
                                  ): _closeSearch,
                                },
                                child: AckwrapField(
                                  label: '搜索日志内容',
                                  showLabel: false,
                                  child: TextField(
                                    key: const ValueKey('logs-search-field'),
                                    controller: _search,
                                    focusNode: _searchFocus,
                                    onChanged: (_) => setState(() {}),
                                    autocorrect: false,
                                    enableSuggestions: false,
                                    decoration: const InputDecoration(
                                      hintText: '搜索日志内容',
                                    ),
                                  ),
                                ),
                              ),
                            ],
                            const SizedBox(height: 16),
                            _LogDetails(
                              session: session,
                              cached: logs.length,
                              shown: matching.length,
                            ),
                            const SizedBox(height: 12),
                            _LogViewport(
                              key: ValueKey(source),
                              label: source.title,
                              entries: matching,
                              empty: empty,
                              following: _following,
                              onPause: _pause,
                              // The WebUI's list uses viewport height minus 260 px.
                              // This space already excludes the 62 px runtime bar.
                              maxHeight: (constraints.maxHeight - 198).clamp(
                                128.0,
                                double.infinity,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
      ),
    );
  }
}

String _logLevel(String level) => switch (level.toLowerCase()) {
  'warning' => 'warn',
  final value => value,
};

extension _LogSourcePresentation on LogSource {
  String get title => switch (this) {
    LogSource.core => '核心日志',
    LogSource.app => '应用日志',
  };

  String get description => switch (this) {
    LogSource.core => '内嵌核心的入站、出站、路由与 DNS 日志。',
    LogSource.app => 'Ackwrap 的配置管理、订阅同步、定时任务与核心启停日志。',
  };
}

class _ClearLogsDialog extends StatelessWidget {
  const _ClearLogsDialog({required this.source});

  final LogSource source;

  @override
  Widget build(BuildContext context) => AckwrapDialog(
    panelKey: const ValueKey('logs-clear-panel'),
    size: AckwrapDialogSize.small,
    focusClose: true,
    title: Text('清空${source == LogSource.core ? '核心' : '应用'}日志？'),
    content: Text('将清空本机后端的「${source.title}」，不会影响另一类日志。此操作不可撤销。'),
    actions: [
      AckwrapActionButton(
        key: const ValueKey('logs-clear-cancel'),
        label: '取消',
        onPressed: () => Navigator.of(context).pop(false),
      ),
      AckwrapActionButton(
        key: const ValueKey('logs-clear-submit'),
        label: '确认清空',
        variant: AckwrapButtonVariant.danger,
        onPressed: () => Navigator.of(context).pop(true),
      ),
    ],
  );
}
