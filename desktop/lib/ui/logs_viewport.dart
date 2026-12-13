part of 'logs_page.dart';

/// Keeps a chronological, lazily built list. Following moves the list rather
/// than the enclosing page; when paused, appending rows doesn't jump to them.
class _LogViewport extends StatefulWidget {
  const _LogViewport({
    super.key,
    required this.label,
    required this.entries,
    required this.empty,
    required this.following,
    required this.maxHeight,
    required this.onPause,
  });

  final String label;
  final List<LogEntry> entries;
  final String? empty;
  final bool following;
  final double maxHeight;
  final VoidCallback onPause;

  @override
  State<_LogViewport> createState() => _LogViewportState();
}

class _LogViewportState extends State<_LogViewport> {
  final _scroll = ScrollController(keepScrollOffset: false);
  final _focus = FocusNode(debugLabel: 'log rows');
  bool _tailScheduled = false;
  bool _jumping = false;
  bool _pauseRequested = false;
  bool _overflow = false;

  @override
  void initState() {
    super.initState();
    _followTail();
  }

  @override
  void didUpdateWidget(_LogViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.following && widget.following) _pauseRequested = false;
    _followTail();
  }

  @override
  void dispose() {
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _followTail() {
    if (_tailScheduled || _pauseRequested || !widget.following) return;
    _tailScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _tailScheduled = false;
      if (!mounted ||
          _pauseRequested ||
          !widget.following ||
          !_scroll.hasClients) {
        return;
      }
      final position = _scroll.position;
      if (!position.hasContentDimensions || position.extentAfter <= .5) return;
      _jumping = true;
      try {
        position.jumpTo(position.maxScrollExtent);
      } finally {
        _jumping = false;
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _pause() {
    if (!widget.following || _pauseRequested) return;
    _pauseRequested = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.following) widget.onPause();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  KeyEventResult _scrollByKey(FocusNode _, KeyEvent event) {
    if (!_scroll.hasClients ||
        !_focus.hasFocus ||
        (event is! KeyDownEvent && event is! KeyRepeatEvent)) {
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isAltPressed ||
        keyboard.isControlPressed ||
        keyboard.isShiftPressed ||
        keyboard.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    final position = _scroll.position;
    final next = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowDown => position.pixels + 20,
      LogicalKeyboardKey.arrowUp => position.pixels - 20,
      LogicalKeyboardKey.pageDown =>
        position.pixels + position.viewportDimension,
      LogicalKeyboardKey.pageUp => position.pixels - position.viewportDimension,
      LogicalKeyboardKey.home => position.minScrollExtent,
      LogicalKeyboardKey.end => position.maxScrollExtent,
      _ => null,
    };
    if (next == null) return KeyEventResult.ignored;
    position.jumpTo(
      next.clamp(position.minScrollExtent, position.maxScrollExtent),
    );
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context);
    final style = theme.textTheme.bodySmall!.copyWith(
      fontFamily: theme.platform == TargetPlatform.windows
          ? 'Consolas'
          : 'monospace',
      fontFamilyFallback: const ['Microsoft YaHei'],
      height: 4 / 3,
      letterSpacing: 0,
      color: t.secondary,
    );
    // Keep Latin and CJK entries on the same 16 px line grid.
    final strut = StrutStyle.fromTextStyle(
      style,
      leading: 0,
      forceStrutHeight: true,
    );
    final entries = widget.entries;
    final rows = {for (final (i, entry) in entries.indexed) entry.id: i};
    final empty = widget.empty;
    final list = NotificationListener<ScrollMetricsNotification>(
      onNotification: (note) {
        if (note.depth != 0 || note.metrics.axis != Axis.vertical) return false;
        final overflow = note.metrics.maxScrollExtent > .5;
        if (overflow != _overflow) setState(() => _overflow = overflow);
        // The estimated extent of a variable-height list may change when the
        // last rows are laid out. Re-anchor only while following.
        if (note.metrics.extentAfter > .5) _followTail();
        return false;
      },
      child: NotificationListener<ScrollNotification>(
        onNotification: (note) {
          if (note.depth == 0 &&
              !_jumping &&
              note.metrics.extentAfter > 24 &&
              note is ScrollUpdateNotification) {
            _pause();
          }
          return false;
        },
        child: AckwrapScrollbar(
          controller: _scroll,
          thumbColor: t.insetScrollThumb,
          child: ListView.builder(
            key: const ValueKey('logs-rows'),
            primary: false,
            shrinkWrap: true,
            controller: _scroll,
            padding: EdgeInsets.fromLTRB(12, 12, _overflow ? 27 : 12, 12),
            itemCount: empty == null ? entries.length : 1,
            findChildIndexCallback: (key) =>
                key is ValueKey<int> ? rows[key.value] : null,
            itemBuilder: (context, index) {
              if (empty != null) {
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 32),
                  child: Text(
                    empty,
                    textAlign: TextAlign.center,
                    strutStyle: strut,
                    style: TextStyle(color: t.tertiary),
                  ),
                );
              }
              final entry = entries[index];
              return _LogRow(
                key: ValueKey(entry.id),
                entry: entry,
                strut: strut,
              );
            },
          ),
        ),
      ),
    );
    return Semantics(
      role: SemanticsRole.tabPanel,
      label: widget.label,
      container: true,
      explicitChildNodes: true,
      child: Focus(
        canRequestFocus: false,
        includeSemantics: false,
        onKeyEvent: _scrollByKey,
        child: ListenableBuilder(
          listenable: _focus,
          child: DefaultTextStyle(
            style: style,
            child: SelectionArea(
              focusNode: _focus,
              onSelectionChanged: (selected) {
                if (selected?.plainText.isNotEmpty == true) _pause();
              },
              child: list,
            ),
          ),
          builder: (context, child) => Container(
            key: const ValueKey('logs-viewport'),
            constraints: BoxConstraints(maxHeight: widget.maxHeight),
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: t.glass ? t.panelInset(context) : null,
              borderRadius: BorderRadius.circular(t.radiusLarge),
              border: Border.all(color: _focus.hasFocus ? t.accent : t.border),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

class _LogRow extends StatefulWidget {
  const _LogRow({super.key, required this.entry, required this.strut});

  final LogEntry entry;
  final StrutStyle strut;

  @override
  State<_LogRow> createState() => _LogRowState();
}

class _LogRowState extends State<_LogRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    final t = AckwrapTokens.of(context);
    final scale = MediaQuery.textScalerOf(context);
    final level = _logLevel(entry.level);
    final time = Text(
      _timeLabel(entry.time),
      strutStyle: widget.strut,
      maxLines: 1,
      softWrap: false,
      style: TextStyle(color: t.tertiary),
    );
    final severity = Text(
      level,
      strutStyle: widget.strut,
      style: TextStyle(
        color: switch (level) {
          'error' || 'fatal' || 'panic' => t.error,
          'warn' => t.warning,
          _ => t.accent,
        },
      ),
    );
    final tag = entry.tag;
    final message = Text(
      tag == null || tag.isEmpty ? entry.message : '[$tag] ${entry.message}',
      strutStyle: widget.strut,
    );
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: _hovered ? t.rowHover : Colors.transparent,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final timeWidth = scale.scale(82);
              final levelWidth = scale.scale(58);
              if (constraints.maxWidth - timeWidth - levelWidth - 16 <
                  scale.scale(56)) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(spacing: 8, children: [time, severity]),
                    message,
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 8,
                children: [
                  SizedBox(width: timeWidth, child: time),
                  SizedBox(width: levelWidth, child: severity),
                  Expanded(child: message),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

String _timeLabel(DateTime timestamp) {
  if (timestamp.millisecondsSinceEpoch == 0) return '--:--:--';
  final local = timestamp.toLocal();
  String pad(int value) => '$value'.padLeft(2, '0');
  return '${pad(local.hour)}:${pad(local.minute)}:${pad(local.second)}';
}
