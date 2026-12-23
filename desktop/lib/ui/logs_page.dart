import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/semantics.dart' show SemanticsRole;
import 'package:flutter/services.dart';

import '../ackwrap_api.dart' show LogEntry, LogSource;
import 'desktop_session.dart';
import 'source_widgets.dart' show SourceDialogScope;
import 'workspace_page_insets.dart';
import '../l10n/desktop_language.dart';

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
              ? strings.readingLogHistory
              : strings.youCanViewLogAfterConnecting)
        : session.logsError != null && logs.isEmpty
        ? strings.logsUnavailable
        : matching.isNotEmpty
        ? null
        : logs.isNotEmpty
        ? (query.isEmpty
              ? strings.noLogMatchingCurrentLevel
              : strings.noLogMatching)
        : session.logsLoaded
        ? strings.notYet(source.title.toString())
        : strings.readingLogHistory;
    final t = AckwrapTokens.of(context);
    final mobile = SystemVpnScope.maybeOf(context) != null;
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
                    spacing: mobile ? 10 : 16,
                    children: [
                      _LogsCard(
                        key: const ValueKey('logs-card'),
                        mobile: mobile,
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
                              SizedBox(height: mobile ? 8 : 12),
                              CallbackShortcuts(
                                bindings: {
                                  const SingleActivator(
                                    LogicalKeyboardKey.escape,
                                  ): _closeSearch,
                                },
                                child: AckwrapField(
                                  label: strings.searchLogContents,
                                  showLabel: false,
                                  child: TextField(
                                    key: const ValueKey('logs-search-field'),
                                    controller: _search,
                                    focusNode: _searchFocus,
                                    onChanged: (_) => setState(() {}),
                                    autocorrect: false,
                                    enableSuggestions: false,
                                    decoration: InputDecoration(
                                      hintText: strings.searchLogContents,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                            SizedBox(height: mobile ? 10 : 16),
                            _LogDetails(
                              session: session,
                              cached: logs.length,
                              shown: matching.length,
                            ),
                            SizedBox(height: mobile ? 8 : 12),
                            _LogViewport(
                              key: ValueKey(source),
                              label: source.title,
                              entries: matching,
                              empty: empty,
                              following: _following,
                              onPause: _pause,
                              // The WebUI's list uses viewport height minus 260 px.
                              // This space already excludes the 62 px runtime bar.
                              maxHeight:
                                  (constraints.maxHeight - (mobile ? 156 : 198))
                                      .clamp(128.0, double.infinity),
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

class _LogsCard extends StatelessWidget {
  const _LogsCard({super.key, required this.mobile, required this.child});

  final bool mobile;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final content = Padding(
      padding: EdgeInsets.all(mobile ? 11 : 20),
      child: child,
    );
    if (t.glass) return AckwrapCard(child: content);
    return Container(
      decoration: BoxDecoration(
        color: t.card,
        border: Border.all(color: t.cardBorder),
        borderRadius: BorderRadius.circular(t.radiusCard),
        boxShadow: t.cardShadows,
      ),
      child: content,
    );
  }
}

String _logLevel(String level) => switch (level.toLowerCase()) {
  'warning' => 'warn',
  final value => value,
};

extension _LogSourcePresentation on LogSource {
  String get title => switch (this) {
    LogSource.core => strings.coreLogs,
    LogSource.app => strings.applicationLogs,
  };

  String get description => switch (this) {
    LogSource.core => strings.embeddedCoreLogDescription,
    LogSource.app =>
      strings.ackwrapConfigurationManagementSubscriptionSynchronizationTime,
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
    title: Text(
      strings.clearLogs(
        (source == LogSource.core ? strings.core : strings.apply).toString(),
      ),
    ),
    content: Text(
      strings.emptysBackendWithoutAffectingAnotherType(source.title.toString()),
    ),
    actions: [
      AckwrapActionButton(
        key: const ValueKey('logs-clear-cancel'),
        label: strings.cancel,
        onPressed: () => Navigator.of(context).pop(false),
      ),
      AckwrapActionButton(
        key: const ValueKey('logs-clear-submit'),
        label: strings.makeSureItSEmpty,
        variant: AckwrapButtonVariant.danger,
        onPressed: () => Navigator.of(context).pop(true),
      ),
    ],
  );
}
