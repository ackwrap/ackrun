part of 'ssh_session_view.dart';

class _SshTerminalIme with WidgetsBindingObserver {
  _SshTerminalIme(this._view, this._focus, this._scroll, this._terminal) {
    if (!_enabled) return;
    _focus.addListener(_focusChanged);
    _scroll.addListener(schedule);
    _terminal.addListener(schedule);
    WidgetsBinding.instance.addObserver(this);
  }

  final GlobalKey<TerminalViewState> _view;
  final FocusNode _focus;
  final ScrollController _scroll;
  final Terminal _terminal;
  final _enabled = defaultTargetPlatform == TargetPlatform.windows;
  bool _disposed = false;
  bool _scheduled = false;
  ({Rect caret, double scale})? _sent;

  void dispose() {
    _disposed = true;
    if (!_enabled) return;
    WidgetsBinding.instance.removeObserver(this);
    _focus.removeListener(_focusChanged);
    _scroll.removeListener(schedule);
    _terminal.removeListener(schedule);
  }

  void _focusChanged() {
    _sent = null;
    schedule();
  }

  @override
  void didChangeMetrics() => schedule();

  void schedule() {
    if (!_enabled || _disposed || _scheduled || !_focus.hasPrimaryFocus) return;
    final binding = WidgetsBinding.instance;
    _scheduled = true;
    binding.addPostFrameCallback((_) {
      _scheduled = false;
      if (!_disposed && _focus.hasPrimaryFocus) _reportCaret();
    });
    binding.ensureVisualUpdate();
  }

  void _reportCaret() {
    final view = _view.currentState;
    if (view == null || view.widget.readOnly || !view.hasInputConnection) {
      _sent = null;
      return;
    }
    final render = view.renderTerminal;
    final viewport = render.localToGlobal(Offset.zero) & render.size;
    final cursor = view.globalCursorRect;
    if (!viewport.isFinite || viewport.isEmpty || !cursor.isFinite) return;

    // While viewing scrollback, keep the anchor inside the terminal viewport.
    final width = cursor.width.clamp(0.0, viewport.width);
    final height = cursor.height.clamp(0.0, viewport.height);
    final caret = Rect.fromLTWH(
      cursor.left.clamp(viewport.left, viewport.right - width),
      cursor.top.clamp(viewport.top, viewport.bottom - height),
      width,
      height,
    );
    final geometry = (
      caret: caret,
      scale: View.of(view.context).devicePixelRatio,
    );
    if (_sent == geometry) return;
    final newClient = _sent == null;
    _sent = geometry;
    unawaited(_sendGeometry(geometry, viewport.size, newClient: newClient));
  }

  Future<void> _sendGeometry(
    ({Rect caret, double scale}) geometry,
    Size viewport, {
    required bool newClient,
  }) async {
    final caret = geometry.caret;
    try {
      // xterm 4 only sends setCaretRect, which Windows does not consume.
      // Its connection is private; supplement it on the same channel while
      // it is attached. Use the same view-space coordinates as xterm.
      await Future.wait<void>([
        if (newClient)
          SystemChannels.textInput
              .invokeMethod<void>('TextInput.setEditableSizeAndTransform', {
                'width': viewport.width,
                'height': viewport.height,
                'transform': Matrix4.identity().storage,
              }),
        SystemChannels.textInput.invokeMethod<void>(
          'TextInput.setMarkedTextRect',
          {
            'x': caret.left,
            'y': caret.top,
            'width': caret.width,
            'height': caret.height,
          },
        ),
      ]);
    } on PlatformException {
      // The native view may have closed or lost its input client.
      if (_sent == geometry) _sent = null;
    }
  }
}
