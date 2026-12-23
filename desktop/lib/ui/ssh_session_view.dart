import 'dart:async';
import 'dart:convert';

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, ValueListenable;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:xterm/xterm.dart';

import '../ackwrap_api.dart' show SshHostKeyChallenge, SshTerminalSend;
import '../ssh_hosts_api.dart';
import '../ssh_sessions_api.dart';
import 'advanced_tool_widgets.dart';
import 'source_widgets.dart';
import 'ssh_host_keys.dart';
import 'ssh_monitor_bar.dart';
import 'ssh_sftp_pane.dart';
import '../l10n/desktop_language.dart';

part 'ssh_session_layout.dart';
part 'ssh_terminal_buffer.dart';
part 'ssh_terminal_ime.dart';
part 'ssh_terminal_pane.dart';
part 'ssh_terminal_selection.dart';

enum _SshTerminalState { connecting, connected, closed, failed }

class SshSessionView extends StatefulWidget {
  const SshSessionView({
    super.key,
    required this.hostId,
    required this.hostName,
    required this.hosts,
    required this.sessions,
    this.workbench,
    this.onClose,
    this.windowVisible,
  });

  final int hostId;
  final String hostName;
  final SshHostsApi hosts;
  final SshSessionsApi sessions;
  final bool? workbench;
  final VoidCallback? onClose;
  final ValueListenable<bool>? windowVisible;

  @override
  SshSessionViewState createState() => SshSessionViewState();
}

class SshSessionViewState extends State<SshSessionView> {
  final _dialogs = SourceDialogScope();
  late GlobalKey<_SshTerminalPaneState> _view;
  late _SshTerminal _terminal;
  StreamController<List<int>>? _output;
  StreamSubscription<Map<String, Object?>>? _events;
  SshTerminalSend? _send;
  SshSession? _session;
  SshSftpApi? _files;
  Timer? _attachDeadline;
  Future<void>? _opening;
  Future<void>? _closing;
  Future<void>? _shutdown;
  SshHostKeyChallenge? _challenge;
  int _generation = 0;
  bool _ending = false;
  var _state = _SshTerminalState.connecting;
  String Function() _message = () => strings.creatingSshSessions;
  String Function()? _inputError;

  bool get _workbench => widget.workbench ?? widget.onClose == null;
  bool get _active => mounted && !_ending;
  bool get _connected => _state == _SshTerminalState.connected;
  bool _current(int generation) => _active && _generation == generation;

  @override
  void initState() {
    super.initState();
    _connect();
  }

  @override
  void dispose() {
    unawaited(shutdown());
    super.dispose();
  }

  Future<void> shutdown() {
    if (_shutdown case final pending?) return pending;
    _ending = true;
    _dialogs.dispose();
    return _shutdown = Future.wait<void>([
      _release(),
      ?_closing,
      ?_opening,
    ]).then((_) {});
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

  void _connect() {
    if (!_active || _dialogs.isOpen) return;
    _opening = _open();
  }

  Future<void> _open() async {
    final generation = ++_generation;
    if (_session != null) _closing = _release();
    final terminal = _SshTerminal()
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
      _view = GlobalKey<_SshTerminalPaneState>();
      _challenge = null;
      _inputError = null;
      _state = _SshTerminalState.connecting;
      _message = () => strings.creatingSshSessions;
    });
    try {
      await _closing;
      if (!_current(generation)) return;
      final size = _size;
      final session = await widget.sessions.create(
        widget.hostId,
        size.columns,
        size.rows,
      );
      if (!_current(generation)) {
        await widget.sessions.close(session.id);
        return;
      }
      _session = session;
      final remaining = session.expiresAt.difference(DateTime.now());
      if (remaining <= Duration.zero) {
        _finish(() => strings.sshSessionExpiredReconnect);
        return;
      }
      final output = StreamController<List<int>>(sync: true);
      output.stream
          .transform(const Utf8Decoder(allowMalformed: true))
          .listen(terminal.write);
      _output = output;
      const timeout = Duration(seconds: 20);
      _attachDeadline = Timer(remaining < timeout ? remaining : timeout, () {
        if (_current(generation)) {
          _finish(() => strings.connectionToRemoteTerminalTimedOut);
        }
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
              if (_current(generation)) {
                _finish(() => strings.terminalChannelConnectionFailed);
              }
            },
            onDone: () {
              if (_current(generation)) {
                _finish(() => strings.terminalAccessDisconnectedReconnect);
              }
            },
          );
    } on SshHostKeyChallenge catch (challenge) {
      if (!_current(generation)) return;
      setState(() => _challenge = challenge);
      _finish(() => strings.checkMainframeFingerprintsFirst);
    } catch (error) {
      if (_current(generation)) _finish(() => advancedToolError(error));
    }
  }

  void _sendInput(String input) {
    if (input.isEmpty) return;
    const maxInput = 64 << 10;
    final bytes = input.length <= maxInput ? utf8.encode(input) : null;
    if (bytes == null || bytes.length > maxInput) {
      setState(
        () => _inputError = () => strings.singleTerminalInputCannotExceed64,
      );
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
      _finish(() => strings.terminalAccessDisconnectedReconnect);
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
          _message = () => strings.terminalConnected;
          if (_workbench) _files = widget.sessions.files(session);
        });
        _focusTerminal();
        _sendSize();
      case 'ssh.session.output':
        final content = data['content'];
        if (content is! String || content.length > 44 * 1024) return;
        try {
          _output?.add(base64Decode(content));
        } on FormatException {
          _finish(() => strings.terminalOutputFormatNotValidReconnect);
        }
      case 'ssh.session.closed':
        final message = switch (data['error_code']) {
          'SSH_SESSION_IDLE_TIMEOUT' => () => strings.sshChatTimedOut,
          'SSH_SESSION_MAX_AGE' => () => strings.sshSessionHasReachedItsMaximum,
          _ => () => strings.sshSessionClosed,
        };
        _finish(message, closed: data['result'] != 'error');
      case 'ssh.session.error':
        if (!_connected) {
          _finish(() => strings.unableToStartRemoteTerminalReconnect);
        } else {
          setState(
            () =>
                _inputError = () =>
                    strings.remoteDidNotAcceptTerminalOperations,
          );
        }
    }
  }

  void _finish(String Function() message, {bool closed = false}) {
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
      (_) => SshTrustDialog(
        hostName: widget.hostName,
        challenge: challenge,
        active: () => _active,
        submit: () => widget.hosts.trustHostKey(widget.hostId, challenge),
      ),
    );
    if (!_active || accepted != true) return;
    setState(() {
      _challenge = null;
      _message = () => strings.hostFingerprintConfirmedAndReconnectable;
      _state = _SshTerminalState.closed;
    });
  }

  void _focusTerminal() {
    final generation = _generation;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_current(generation) && _connected) {
        _view.currentState?.requestKeyboard();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final reconnect = _state == _SshTerminalState.connecting ? null : _connect;
    final message = _message();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!_workbench && widget.onClose != null)
          _SshSessionHeader(
            name: widget.hostName,
            onReconnect: reconnect,
            onClose: () {
              unawaited(shutdown());
              widget.onClose!();
            },
          ),
        if (_challenge != null || _inputError != null)
          AckwrapNotice(
            message: _challenge != null ? message : _inputError!(),
            isError: true,
            actionLabel: _challenge != null
                ? strings.checkHostSFingerprints2
                : null,
            onAction: _challenge != null ? _confirmKey : null,
          ),
        Expanded(
          child: _SshSessionLayout(
            workbench: _workbench,
            files: _files,
            active: () => _active && _connected,
            focusTerminal: _focusTerminal,
            terminal: _SshTerminalPane(
              key: _view,
              terminal: _terminal,
              connected: _connected,
            ),
          ),
        ),
        SshMonitorBar(
          hostName: widget.hostName,
          status: message,
          statusColor: switch (_state) {
            _SshTerminalState.failed => AckwrapTokens.of(context).error,
            _SshTerminalState.connected => AckwrapTokens.of(context).success,
            _ => AckwrapTokens.of(context).secondary,
          },
          sessions: widget.sessions,
          session: _connected ? _session : null,
          onReconnect: _workbench ? reconnect : null,
          showReconnect: _workbench,
          windowVisible: widget.windowVisible,
        ),
      ],
    );
  }
}
