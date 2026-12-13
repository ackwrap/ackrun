part of 'logs_page.dart';

// Default control widths measured at 100% zoom. They are minimums so
// increased text size still determines wrapping rather than clipping.
enum _LogFilter {
  all(48),
  trace(50),
  debug(59),
  info(44),
  warn(50),
  error(50),
  fatal(47),
  panic(53);

  const _LogFilter(this.width);

  final double width;

  String? get caption => switch (this) {
    all => strings.all,
    trace => null,
    debug => null,
    info => null,
    warn => null,
    error => null,
    fatal => null,
    panic => null,
  };
}

const _logChipText = TextStyle(
  fontSize: 13,
  height: 16 / 13,
  fontWeight: FontWeight.w400,
  letterSpacing: 0,
);

class _LogControls extends StatelessWidget {
  const _LogControls({
    required this.source,
    required this.onSelectSource,
    required this.filter,
    required this.onFilter,
    required this.following,
    required this.onFollow,
    required this.searchOpen,
    required this.searchOpener,
    required this.onSearch,
    required this.onRefresh,
    required this.clearing,
    required this.onClear,
  });

  final LogSource source;
  final ValueChanged<LogSource> onSelectSource;
  final _LogFilter filter;
  final ValueChanged<_LogFilter> onFilter;
  final bool following, clearing, searchOpen;
  final FocusNode searchOpener;
  final VoidCallback onFollow, onSearch;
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
              label: strings.logLevel,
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
                label: following ? strings.following : strings.follow,
                width: following ? 65 : 52,
                variant: following
                    ? AckwrapButtonVariant.primary
                    : AckwrapButtonVariant.secondary,
                onPressed: onFollow,
              ),
            ),
            AckwrapIconAction(
              key: const ValueKey('logs-search-toggle'),
              label: searchOpen
                  ? strings.closeLogSearch
                  : strings.searchLogCtrlF,
              icon: searchOpen ? Icons.close_rounded : Icons.search_rounded,
              size: AckwrapButtonSize.toolbar,
              focusNode: searchOpener,
              onPressed: onSearch,
            ),
            action(
              id: 'refresh',
              label: strings.refresh,
              width: 52,
              onPressed: onRefresh,
            ),
            Semantics(
              label: strings.clear(source.title.toString()),
              child: action(
                id: 'clear',
                label: clearing ? strings.clearAir : strings.clear2,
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
          label: strings.logSource,
          container: true,
          explicitChildNodes: true,
          child: AckwrapTabStrip(
            selected: widget.source.index,
            wrap: false,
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
      (true, _, _) => (strings.realTimeConnectionNormal, t.success),
      (_, true, true) => (
        strings.realTimeConnectionDisconnectedAndReconnecting,
        t.error,
      ),
      (_, true, false) => (strings.creatingRealTimeConnection, t.tertiary),
      _ => (strings.noLocalServiceConnected, t.tertiary),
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
            Text(strings.cachedLines(cached.toString()), style: caption),
            Text(strings.currentDisplayLines(shown.toString()), style: caption),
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
