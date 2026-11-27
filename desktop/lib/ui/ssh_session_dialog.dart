part of 'ssh_hosts_page.dart';

enum _SshTerminalState { connecting, connected, closed, failed }

class _SshSessionDialog extends StatefulWidget {
  const _SshSessionDialog({
    required this.host,
    required this.hosts,
    required this.sessions,
    required this.workbench,
    required this.active,
  });

  final SshHost host;
  final SshHostsApi hosts;
  final SshSessionsApi sessions;
  final bool workbench;
  final bool Function() active;

  @override
  State<_SshSessionDialog> createState() => _SshSessionDialogState();
}

class _SshSessionDialogState extends State<_SshSessionDialog> {
  final _dialogs = SourceDialogScope();
  final _focus = FocusNode();
  final _layout = GlobalKey();
  late Terminal _terminal;
  StreamController<List<int>>? _output;
  StreamSubscription<Map<String, Object?>>? _events;
  SshTerminalSend? _send;
  SshSession? _session;
  SshSftpApi? _files;
  Timer? _attachDeadline;
  Future<void>? _closing;
  SshHostKeyChallenge? _challenge;
  int _generation = 0;
  bool _ending = false;
  var _state = _SshTerminalState.connecting;
  var _message = '正在建立 SSH 会话…';
  String? _inputError;

  bool get _active => mounted && !_ending && widget.active();
  bool get _connected => _state == _SshTerminalState.connected;
  bool _current(int generation) => _active && _generation == generation;

  @override
  void initState() {
    super.initState();
    unawaited(_connect());
  }

  @override
  void dispose() {
    _ending = true;
    _dialogs.dispose();
    unawaited(_release());
    _focus.dispose();
    super.dispose();
  }

  Future<void> _release() async {
    _attachDeadline?.cancel();
    _send = null;
    final session = _session;
    final events = _events;
    final output = _output;
    _session = null;
    _files = null;
    _events = null;
    _output = null;
    final pending = [
      if (events != null) events.cancel(),
      if (output != null) output.close(),
      if (session != null) widget.sessions.close(session.id),
    ];
    await Future.wait(pending);
  }

  ({int columns, int rows}) get _size => (
    columns: _terminal.viewWidth.clamp(20, 500),
    rows: _terminal.viewHeight.clamp(2, 200),
  );

  Future<void> _connect() async {
    if (!_active || _dialogs.isOpen) return;
    final generation = ++_generation;
    if (_session != null) _closing = _release();
    final terminal = Terminal(maxLines: 5000)
      ..onResize = (_, _, _, _) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_current(generation) && _connected) _sendSize();
        });
      }
      ..onOutput = (input) {
        if (_current(generation) && _connected) _sendInput(input);
      };
    setState(() {
      _terminal = terminal;
      _challenge = null;
      _inputError = null;
      _state = _SshTerminalState.connecting;
      _message = '正在建立 SSH 会话…';
    });
    try {
      await _closing;
      if (!_current(generation)) return;
      final size = _size;
      final session = await widget.sessions.create(
        widget.host.id,
        size.columns,
        size.rows,
      );
      if (!_current(generation)) {
        unawaited(widget.sessions.close(session.id));
        return;
      }
      _session = session;
      final remaining = session.expiresAt.difference(DateTime.now());
      if (remaining <= Duration.zero) {
        _finish('SSH 会话已过期，请重连。');
        return;
      }
      final output = StreamController<List<int>>(sync: true);
      output.stream
          .transform(const Utf8Decoder(allowMalformed: true))
          .listen(terminal.write);
      _output = output;
      const timeout = Duration(seconds: 20);
      _attachDeadline = Timer(remaining < timeout ? remaining : timeout, () {
        if (_current(generation)) _finish('连接远端终端超时，请重连。');
      });
      _events = widget.sessions
          .events((send) {
            if (!_current(generation)) return;
            _send = send;
            final size = _size;
            _command('ssh.session.attach', {
              'attach_token': session.attachToken,
              'columns': size.columns,
              'rows': size.rows,
            });
          })
          .listen(
            (event) {
              if (_current(generation)) _event(event);
            },
            onError: (Object _) {
              if (_current(generation)) _finish('无法连接终端通道，请重连。');
            },
            onDone: () {
              if (_current(generation)) _finish('终端通道已断开，请重连。');
            },
          );
    } on SshHostKeyChallenge catch (challenge) {
      if (!_current(generation)) return;
      setState(() => _challenge = challenge);
      _finish('需先核对主机指纹。');
    } catch (error) {
      if (_current(generation)) _finish(advancedToolError(error));
    }
  }

  void _sendInput(String input) {
    if (input.isEmpty) return;
    const maxInput = 64 << 10;
    final bytes = input.length <= maxInput ? utf8.encode(input) : null;
    if (bytes == null || bytes.length > maxInput) {
      setState(() => _inputError = '单次终端输入不能超过 64 KiB。');
      return;
    }
    if (_inputError != null) setState(() => _inputError = null);
    _command('ssh.session.input', {'content': base64Encode(bytes)});
  }

  void _sendSize() {
    final size = _size;
    _command('ssh.session.resize', {
      'columns': size.columns,
      'rows': size.rows,
    });
  }

  void _command(String type, Map<String, Object?> fields) {
    final session = _session;
    if (session == null) return;
    try {
      _send?.call(type, {'session_id': session.id, ...fields});
    } catch (_) {
      _finish('终端通道已断开，请重连。');
    }
  }

  void _event(Map<String, Object?> event) {
    final session = _session;
    if (session == null || event['data'] is! Map<String, Object?>) return;
    final data = event['data']! as Map<String, Object?>;
    if (data['session_id'] != session.id) return;
    switch (event['type']) {
      case 'ssh.session.status'
          when data['status'] == 'attached' && !_connected:
        _attachDeadline?.cancel();
        setState(() {
          _state = _SshTerminalState.connected;
          _message = '终端已连接';
          if (widget.workbench) _files = widget.sessions.files(session);
        });
        _focus.requestFocus();
        _sendSize();
      case 'ssh.session.output':
        final content = data['content'];
        if (content is! String || content.length > 44 * 1024) return;
        try {
          _output?.add(base64Decode(content));
        } on FormatException {
          _finish('终端输出格式无效，请重连。');
        }
      case 'ssh.session.closed':
        final message = switch (data['error_code']) {
          'SSH_SESSION_IDLE_TIMEOUT' => 'SSH 会话空闲超时。',
          'SSH_SESSION_MAX_AGE' => 'SSH 会话已达到最长时限。',
          _ => 'SSH 会话已关闭。',
        };
        _finish(message, closed: data['result'] != 'error');
      case 'ssh.session.error':
        if (!_connected) {
          _finish('无法启动远端终端，请重连。');
        } else {
          setState(() => _inputError = '远端未接受终端操作。');
        }
    }
  }

  void _finish(String message, {bool closed = false}) {
    if (!_active) return;
    _generation++;
    _closing = _release();
    setState(() {
      _state = closed ? _SshTerminalState.closed : _SshTerminalState.failed;
      _message = message;
      _inputError = null;
    });
  }

  Future<void> _confirmKey() async {
    final challenge = _challenge;
    if (!_active || challenge == null) return;
    final accepted = await _dialogs.show<bool>(
      context,
      (_) => _SshTrustDialog(
        hostName: widget.host.name,
        challenge: challenge,
        active: () => _active,
        submit: () => widget.hosts.trustHostKey(widget.host.id, challenge),
      ),
    );
    if (!_active || accepted != true) return;
    setState(() {
      _challenge = null;
      _message = '主机指纹已确认，可重连。';
      _state = _SshTerminalState.closed;
    });
  }

  void _closeDialog() {
    if (!_active) return;
    _ending = true;
    unawaited(_release());
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SshSessionHeader(
          name: widget.host.name,
          workbench: widget.workbench,
          message: _message,
          state: _state,
          onReconnect: _state == _SshTerminalState.connecting ? null : _connect,
          onClose: _closeDialog,
        ),
        if (_challenge != null || _inputError != null)
          AckwrapNotice(
            message: _challenge != null ? _message : _inputError!,
            isError: true,
            actionLabel: _challenge != null ? '核对主机指纹' : null,
            onAction: _challenge != null ? _confirmKey : null,
          ),
        Expanded(
          child: _SshSessionLayout(
            key: _layout,
            workbench: widget.workbench,
            files: _files,
            active: () => _active && _connected,
            terminal: TerminalView(
              _terminal,
              key: ObjectKey(_terminal),
              focusNode: _focus,
              readOnly: !_connected,
              theme: TerminalThemes.defaultTheme,
              textStyle: const TerminalStyle(
                fontFamily: 'Cascadia Mono',
                fontFamilyFallback: [
                  'Consolas',
                  'Microsoft YaHei',
                  'monospace',
                ],
                fontSize: 13,
              ),
              padding: const EdgeInsets.all(10),
            ),
          ),
        ),
      ],
    );
    return PopScope<void>(
      canPop: false,
      child: widget.workbench
          ? Dialog.fullscreen(child: content)
          : Dialog(
              insetPadding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 24,
              ),
              clipBehavior: Clip.antiAlias,
              child: SizedBox(width: 1024, height: 650, child: content),
            ),
    );
  }
}
