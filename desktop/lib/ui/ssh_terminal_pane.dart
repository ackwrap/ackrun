part of 'ssh_session_view.dart';

class _SshTerminalPane extends StatefulWidget {
  const _SshTerminalPane({
    super.key,
    required this.terminal,
    required this.connected,
  });

  final _SshTerminal terminal;
  final bool connected;

  @override
  State<_SshTerminalPane> createState() => _SshTerminalPaneState();
}

class _SshTerminalPaneState extends State<_SshTerminalPane> {
  final _view = GlobalKey<TerminalViewState>();
  final _focus = FocusNode(debugLabel: strings.sshTerminal);
  final _scroll = ScrollController();
  late final _SshTerminalIme _ime;
  late final _selection = _SshTerminalSelection(widget.terminal);
  final _menu = MenuController();
  final _copyFocus = FocusNode();
  final _pasteFocus = FocusNode();
  final _selectAllFocus = FocusNode();

  @override
  void initState() {
    super.initState();
    _ime = _SshTerminalIme(_view, _focus, _scroll, widget.terminal);
  }

  @override
  void didUpdateWidget(_SshTerminalPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.connected == widget.connected) return;
    if (widget.connected) {
      _ime.schedule();
    } else {
      _ime.close();
    }
  }

  @override
  void dispose() {
    _ime.dispose();
    _focus.dispose();
    _scroll.dispose();
    _selection.dispose();
    _copyFocus.dispose();
    _pasteFocus.dispose();
    _selectAllFocus.dispose();
    super.dispose();
  }

  void requestKeyboard() {
    if (!_focus.canRequestFocus) return;
    if (_ime.enabled) {
      _focus.requestFocus();
      _ime.schedule();
    } else {
      _view.currentState?.requestKeyboard();
    }
  }

  void _showMenu(TapUpDetails details) {
    final box = context.findRenderObject() as RenderBox;
    _menu.open(position: box.globalToLocal(details.globalPosition));
  }

  void _focusMenu() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_menu.isOpen) return;
      final item = _selection.selection != null
          ? _copyFocus
          : widget.connected
          ? _pasteFocus
          : _selectAllFocus;
      item.requestFocus();
    });
  }

  Future<void> _invoke(Intent intent) async {
    final target = _focus.context;
    if (target == null) return;
    try {
      final result = Actions.maybeInvoke(target, intent);
      if (result is Future<void>) await result;
    } on PlatformException {
      if (mounted) {
        AckwrapToastHost.show(
          context,
          strings.clipboardUnavailable,
          kind: AckwrapToastKind.error,
        );
      }
    }
  }

  void _clearScreen() {
    if (!widget.terminal.canClearScreen) return;
    _selection.clearSelection();
    widget.terminal.clearScreen();
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  KeyEventResult _onKeyEvent(FocusNode _, KeyEvent event) {
    if (_ime.composing) return KeyEventResult.skipRemainingHandlers;
    if (_menu.isOpen) {
      // A key can reach the terminal before the menu draws its first frame.
      if (event is KeyDownEvent &&
          event.logicalKey == LogicalKeyboardKey.escape) {
        _menu.close();
      }
      return KeyEventResult.handled;
    }
    final keyboard = HardwareKeyboard.instance;
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.keyA &&
        keyboard.isControlPressed &&
        !keyboard.isShiftPressed &&
        !keyboard.isAltPressed &&
        !keyboard.isMetaPressed) {
      _selection.selectAll();
      return KeyEventResult.handled;
    }
    if (event is KeyDownEvent &&
        (event.logicalKey == LogicalKeyboardKey.contextMenu ||
            (keyboard.isShiftPressed &&
                event.logicalKey == LogicalKeyboardKey.f10))) {
      _menu.open(position: const Offset(12, 12));
      return KeyEventResult.handled;
    }

    final character = event.character;
    if (!widget.connected ||
        !(event is KeyDownEvent || event is KeyRepeatEvent) ||
        keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed ||
        character == null ||
        character.isEmpty ||
        character.runes.any((rune) => rune < 0x20 || rune == 0x7f)) {
      return KeyEventResult.ignored;
    }
    // The first phonetic key can arrive before the IME reports composition.
    // Bypass xterm's raw-character fallback and let Windows deliver text.
    if (_ime.enabled) return KeyEventResult.skipRemainingHandlers;

    widget.terminal.textInput(character);
    if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AckwrapTokens.of(context);
    final menu = MenuAnchor(
      controller: _menu,
      childFocusNode: _focus,
      useRootOverlay: true,
      consumeOutsideTap: true,
      onOpen: _focusMenu,
      onClose: requestKeyboard,
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(tokens.elevated),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        padding: const WidgetStatePropertyAll(EdgeInsets.all(5)),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(tokens.radiusMedium),
            side: BorderSide(color: tokens.border),
          ),
        ),
      ),
      menuChildren: [
        ListenableBuilder(
          listenable: _selection,
          builder: (_, _) => MenuItemButton(
            focusNode: _copyFocus,
            leadingIcon: const Icon(Icons.content_copy_outlined, size: 16),
            shortcut: const SingleActivator(
              LogicalKeyboardKey.keyC,
              control: true,
              shift: true,
            ),
            onPressed: _selection.selection == null
                ? null
                : () => _invoke(CopySelectionTextIntent.copy),
            child: Text(strings.copy),
          ),
        ),
        MenuItemButton(
          focusNode: _pasteFocus,
          leadingIcon: const Icon(Icons.content_paste_rounded, size: 16),
          shortcut: const SingleActivator(
            LogicalKeyboardKey.keyV,
            control: true,
          ),
          onPressed: widget.connected
              ? () => _invoke(
                  const PasteTextIntent(SelectionChangedCause.toolbar),
                )
              : null,
          child: Text(strings.paste),
        ),
        MenuItemButton(
          focusNode: _selectAllFocus,
          leadingIcon: const Icon(Icons.select_all_rounded, size: 16),
          shortcut: const SingleActivator(
            LogicalKeyboardKey.keyA,
            control: true,
          ),
          onPressed: _selection.selectAll,
          child: Text(strings.selectAll),
        ),
        Divider(height: 9, color: tokens.line),
        Builder(
          builder: (_) => MenuItemButton(
            leadingIcon: const Icon(Icons.cleaning_services_outlined, size: 16),
            onPressed: widget.terminal.canClearScreen ? _clearScreen : null,
            child: Text(strings.clearScreen),
          ),
        ),
      ],
      child: const SizedBox.shrink(),
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        NotificationListener<SizeChangedLayoutNotification>(
          onNotification: (_) {
            _ime.schedule();
            return false;
          },
          child: SizeChangedLayoutNotifier(
            child: TerminalView(
              widget.terminal,
              key: _view,
              controller: _selection,
              focusNode: _focus,
              scrollController: _scroll,
              onKeyEvent: _onKeyEvent,
              onSecondaryTapUp: (details, _) => _showMenu(details),
              readOnly: !widget.connected,
              hardwareKeyboardOnly: _ime.enabled,
              theme: _sshTerminalTheme(tokens),
              textStyle: const TerminalStyle(
                fontFamily: 'Cascadia Mono',
                fontFamilyFallback: [
                  'Consolas',
                  'Microsoft YaHei',
                  'monospace',
                ],
                fontSize: 13,
              ),
              padding: const EdgeInsets.fromLTRB(10, 8, 8, 8),
            ),
          ),
        ),
        // Position relative to the terminal, but only count the popup as
        // inside the menu when deciding whether an outside press dismisses it.
        Positioned(top: 0, left: 0, child: menu),
      ],
    );
  }
}

class _SshTerminalMouseHandler extends TerminalMouseHandler {
  const _SshTerminalMouseHandler();

  @override
  String? call(TerminalMouseEvent event) {
    if (event.button == TerminalMouseButton.right &&
        HardwareKeyboard.instance.isShiftPressed) {
      return null;
    }
    return defaultMouseHandler(event);
  }
}

TerminalTheme _sshTerminalTheme(AckwrapTokens tokens) {
  Color color(int night, int day) => Color(tokens.dark ? night : day);
  return TerminalTheme(
    background: color(0xff141519, 0xfff9f6ee),
    foreground: color(0xffe4e6eb, 0xff292923),
    cursor: tokens.accent,
    selection: color(0x46f5a367, 0x50b37940),
    black: color(0xff17181c, 0xff292923),
    red: color(0xffeb8790, 0xffa43138),
    green: color(0xffa9d28e, 0xff376339),
    yellow: color(0xffe8ba79, 0xff795719),
    blue: color(0xff88b4ec, 0xff305b91),
    magenta: color(0xffc6a1df, 0xff784c88),
    cyan: color(0xff87cac6, 0xff28656c),
    white: color(0xffd6d9e0, 0xff514d45),
    brightBlack: color(0xff8b919d, 0xff6d675c),
    brightRed: color(0xffffa3a9, 0xffa32943),
    brightGreen: color(0xffc2eb9f, 0xff24683f),
    brightYellow: color(0xffffd39a, 0xff865314),
    brightBlue: color(0xffacd0fc, 0xff2258a0),
    brightMagenta: color(0xffe3b8f5, 0xff88428e),
    brightCyan: color(0xffa8e8e0, 0xff146775),
    brightWhite: color(0xfff7f8fb, 0xff252628),
    searchHitBackground: color(0xffb49a6b, 0xffebd39d),
    searchHitBackgroundCurrent: color(0xffeaba76, 0xfff2bd6e),
    searchHitForeground: const Color(0xff211e18),
  );
}
