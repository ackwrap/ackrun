part of 'logs_page.dart';

// Default control widths measured at 100% zoom. They are minimums so
// increased text size still determines wrapping rather than clipping.
enum _LogFilter {
  all(48, '全部'),
  trace(50),
  debug(59),
  info(44),
  warn(50),
  error(50),
  fatal(47),
  panic(53);

  const _LogFilter(this.width, [this.caption]);

  final double width;
  final String? caption;
}

const _logChipText = TextStyle(
  fontSize: 13,
  height: 16 / 13,
  fontWeight: FontWeight.w400,
  letterSpacing: 0,
);

class _LogsHeading extends StatelessWidget {
  const _LogsHeading({
    required this.narrow,
    required this.searchOpen,
    required this.searchFocus,
    required this.onSearch,
  });

  final bool narrow, searchOpen;
  final FocusNode searchFocus;
  final VoidCallback onSearch;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Row(
      spacing: 8,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 4,
            children: [
              Semantics(
                header: true,
                child: Text(
                  '日志',
                  style: text.headlineSmall?.copyWith(
                    fontSize: narrow ? 23 : 26,
                  ),
                ),
              ),
              Text(
                '按来源查看 sing-box 核心与 Ackwrap 应用的日志。',
                style: text.bodySmall?.copyWith(
                  height: 4 / 3,
                  letterSpacing: 0,
                  color: AckwrapTokens.of(context).secondary,
                ),
              ),
            ],
          ),
        ),
        AckwrapIconAction(
          key: const ValueKey('logs-search-toggle'),
          label: searchOpen ? '收起日志搜索' : '搜索日志（Ctrl+F）',
          icon: searchOpen ? Icons.close_rounded : Icons.search_rounded,
          size: AckwrapButtonSize.small,
          variant: AckwrapButtonVariant.ghost,
          focusNode: searchFocus,
          onPressed: onSearch,
        ),
      ],
    );
  }
}

class _LogControls extends StatelessWidget {
  const _LogControls({
    required this.source,
    required this.onSelectSource,
    required this.filter,
    required this.onFilter,
    required this.following,
    required this.onFollow,
    required this.onRefresh,
    required this.clearing,
    required this.onClear,
  });

  final LogSource source;
  final ValueChanged<LogSource> onSelectSource;
  final _LogFilter filter;
  final ValueChanged<_LogFilter> onFilter;
  final bool following, clearing;
  final VoidCallback onFollow;
  final VoidCallback? onRefresh, onClear;

  @override
  Widget build(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context);
    final levels = source == LogSource.core
        ? _LogFilter.values
        : const [_LogFilter.all, _LogFilter.info, _LogFilter.error];
    Widget action({
      required String id,
      required String label,
      required double width,
      required VoidCallback? onPressed,
      AckwrapButtonVariant variant = AckwrapButtonVariant.secondary,
    }) => ConstrainedBox(
      constraints: BoxConstraints(minWidth: scale.scale(width)),
      child: AckwrapActionButton(
        key: ValueKey('logs-$id'),
        label: label,
        size: AckwrapButtonSize.toolbar,
        variant: variant,
        onPressed: onPressed,
      ),
    );
    return OverflowBar(
      key: const ValueKey('logs-toolbar'),
      alignment: MainAxisAlignment.spaceBetween,
      overflowAlignment: OverflowBarAlignment.start,
      overflowSpacing: 12,
      spacing: 12,
      children: [
        _LogSourceTabs(source: source, onSelect: onSelectSource),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Semantics(
              label: '日志级别',
              container: true,
              explicitChildNodes: true,
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final level in levels)
                    AckwrapChoice(
                      key: ValueKey('logs-level-${level.name}'),
                      label: level.caption ?? level.name,
                      selected: filter == level,
                      textStyle: _logChipText,
                      minimumWidth: scale.scale(level.width),
                      onPressed: () => onFilter(level),
                    ),
                ],
              ),
            ),
            Semantics(
              selected: following,
              child: action(
                id: 'follow',
                label: following ? '跟随中' : '跟随',
                width: following ? 65 : 52,
                variant: following
                    ? AckwrapButtonVariant.primary
                    : AckwrapButtonVariant.secondary,
                onPressed: onFollow,
              ),
            ),
            action(id: 'refresh', label: '刷新', width: 52, onPressed: onRefresh),
            Semantics(
              label: '清空 ${source.title}',
              child: action(
                id: 'clear',
                label: clearing ? '清空中…' : '清空',
                width: 50,
                variant: AckwrapButtonVariant.danger,
                onPressed: onClear,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _LogSourceTabs extends StatefulWidget {
  const _LogSourceTabs({required this.source, required this.onSelect});

  final LogSource source;
  final ValueChanged<LogSource> onSelect;

  @override
  State<_LogSourceTabs> createState() => _LogSourceTabsState();
}

class _LogSourceTabsState extends State<_LogSourceTabs> {
  final _nodes = {
    for (final source in LogSource.values)
      source: FocusNode(debugLabel: 'logs-${source.name}'),
  };

  @override
  void initState() {
    super.initState();
    _tabStop(widget.source);
  }

  @override
  void didUpdateWidget(_LogSourceTabs oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source != widget.source) _tabStop(widget.source);
  }

  @override
  void dispose() {
    for (final node in _nodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  void _tabStop(LogSource next) {
    for (final entry in _nodes.entries) {
      entry.value.skipTraversal = entry.key != next;
    }
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final focused = _nodes[LogSource.app]!.hasFocus
        ? LogSource.app
        : LogSource.core;
    final next = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowLeft || LogicalKeyboardKey.arrowRight =>
        focused == LogSource.core ? LogSource.app : LogSource.core,
      LogicalKeyboardKey.home => LogSource.core,
      LogicalKeyboardKey.end => LogSource.app,
      _ => null,
    };
    if (next == null) return KeyEventResult.ignored;
    _tabStop(next);
    final focus = _nodes[next]!;
    focus.requestFocus();
    if (focus.context case final context?) {
      Scrollable.ensureVisible(
        context,
        alignmentPolicy: next == LogSource.app
            ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd
            : ScrollPositionAlignmentPolicy.keepVisibleAtStart,
      );
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context);
    return Focus(
      canRequestFocus: false,
      includeSemantics: false,
      onFocusChange: (inside) {
        if (!inside) _tabStop(widget.source);
      },
      onKeyEvent: _onKey,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        primary: false,
        padding: const EdgeInsets.only(bottom: 8),
        child: Semantics(
          role: SemanticsRole.tabBar,
          label: '日志来源',
          container: true,
          explicitChildNodes: true,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 6,
            children: [
              for (final source in LogSource.values)
                MergeSemantics(
                  child: Semantics(
                    role: SemanticsRole.tab,
                    child: AckwrapChoice(
                      key: ValueKey('logs-source-${source.name}'),
                      label: source.title,
                      focusNode: _nodes[source],
                      tab: true,
                      selected: source == widget.source,
                      textStyle: _logChipText,
                      minimumWidth: scale.scale(
                        source == LogSource.core ? 128 : 127,
                      ),
                      onPressed: () {
                        _tabStop(source);
                        _nodes[source]!.requestFocus();
                        widget.onSelect(source);
                      },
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

class _LogDetails extends StatelessWidget {
  const _LogDetails({
    required this.session,
    required this.cached,
    required this.shown,
  });

  final DesktopSession session;
  final int cached, shown;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final caption = Theme.of(context).textTheme.bodySmall?.copyWith(
      height: 4 / 3,
      letterSpacing: 0,
      color: t.tertiary,
    );
    final (connection, color) = switch ((
      session.realtimeLive,
      session.isOnline,
      session.hasSeenRealtime,
    )) {
      (true, _, _) => ('实时连接正常', t.success),
      (_, true, true) => ('实时连接已断开，正在重连…', t.error),
      (_, true, false) => ('正在建立实时连接…', t.tertiary),
      _ => ('未连接本机服务', t.tertiary),
    };
    return Column(
      key: const ValueKey('logs-details'),
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 8,
      children: [
        Text(session.logSource.description, style: caption),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            Text('已缓存 $cached 行', style: caption),
            Text('当前显示 $shown 行', style: caption),
            Semantics(
              liveRegion: true,
              child: Text(connection, style: caption?.copyWith(color: color)),
            ),
            if (session.logsError case final error?)
              Semantics(
                liveRegion: true,
                child: Text(error, style: caption?.copyWith(color: t.error)),
              ),
          ],
        ),
      ],
    );
  }
}
