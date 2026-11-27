part of 'ssh_session_view.dart';

class _SshTerminalIme with WidgetsBindingObserver, TextInputClient {
  _SshTerminalIme(this._view, this._focus, this._scroll, this._terminal) {
    if (!enabled) return;
    _focus.addListener(_focusChanged);
    _scroll.addListener(schedule);
    _terminal.addListener(schedule);
    WidgetsBinding.instance.addObserver(this);
  }

  final GlobalKey<TerminalViewState> _view;
  final FocusNode _focus;
  final ScrollController _scroll;
  final Terminal _terminal;
  final enabled = defaultTargetPlatform == TargetPlatform.windows;
  bool _disposed = false;
  bool _scheduled = false;
  TextInputConnection? _connection;
  static const _empty = TextEditingValue(
    selection: TextSelection.collapsed(offset: 0),
  );
  TextEditingValue _editing = _empty;

  bool get composing =>
      _editing.isComposingRangeValid && !_editing.composing.isCollapsed;

  void dispose() {
    _disposed = true;
    if (!enabled) return;
    WidgetsBinding.instance.removeObserver(this);
    _focus.removeListener(_focusChanged);
    _scroll.removeListener(schedule);
    _terminal.removeListener(schedule);
    close();
  }

  void close() {
    final connection = _connection;
    _connection = null;
    _editing = _empty;
    if (connection?.attached == true) connection!.close();
  }

  void _focusChanged() {
    if (_focus.hasPrimaryFocus) {
      schedule();
    } else {
      close();
    }
  }

  @override
  void didChangeMetrics() => schedule();

  void schedule() {
    if (!enabled || _disposed || _scheduled || !_focus.hasPrimaryFocus) return;
    final binding = WidgetsBinding.instance;
    _scheduled = true;
    binding.addPostFrameCallback((_) {
      _scheduled = false;
      if (!_disposed && _focus.hasPrimaryFocus) _updateConnection();
    });
    binding.ensureVisualUpdate();
  }

  void _updateConnection() {
    final view = _view.currentState;
    if (view == null || view.widget.readOnly) return;
    var connection = _connection;
    if (connection == null || !connection.attached) {
      // xterm 4 omits the view ID, so current Flutter Windows engines reject
      // its text client and never deliver the IME's committed characters.
      _editing = _empty;
      connection = TextInput.attach(
        this,
        TextInputConfiguration(
          viewId: View.of(view.context).viewId,
          inputAction: TextInputAction.newline,
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
        ),
      );
      _connection = connection;
      connection
        ..setEditingState(_empty)
        ..show();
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
    connection
      ..setEditableSizeAndTransform(viewport.size, Matrix4.identity())
      ..setComposingRect(caret);
  }

  @override
  TextEditingValue get currentTextEditingValue => _editing;

  @override
  AutofillScope? get currentAutofillScope => null;

  @override
  void updateEditingValue(TextEditingValue value) {
    final connection = _connection;
    if (connection == null || !connection.attached || !_focus.hasPrimaryFocus) {
      return;
    }
    _editing = value;
    if (composing || value.text.isEmpty) return;
    // The platform stores transient input, not the remote shell's edit line.
    _editing = _empty;
    connection.setEditingState(_empty);
    _terminal.textInput(value.text);
    if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
  }

  @override
  void connectionClosed() {
    _connection?.connectionClosedReceived();
    _connection = null;
    _editing = _empty;
  }

  @override
  void performAction(TextInputAction action) {} // Enter is a terminal key.

  @override
  void performPrivateCommand(String action, Map<String, dynamic> data) {}

  @override
  void updateFloatingCursor(RawFloatingCursorPoint point) {}

  @override
  void showAutocorrectionPromptRect(int start, int end) {}
}
