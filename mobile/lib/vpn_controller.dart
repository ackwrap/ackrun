import 'dart:async';

import 'package:ackwrap_desktop/ackwrap_api.dart';
import 'package:ackwrap_desktop/l10n/desktop_language.dart';
import 'package:ackwrap_desktop/ui/desktop_session.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Android owns the tunnel. Only a native snapshot can change its displayed state.
class VpnController extends ChangeNotifier {
  VpnController({this.apiFactory, this.onOperation});

  static const channel = MethodChannel('org.ackwrap.mobile/vpn');
  final DesktopApiFactory? apiFactory;
  final ValueChanged<OperationResult>? onOperation;
  DesktopSession? _session;
  DesktopSession? get session => _session;
  String? _filesDir;
  String? get filesDir => _filesDir;
  String? _token;
  bool connected = false;
  bool pending = false;
  bool unavailable = false;
  String _errorEn = '';
  String _errorZh = '';
  String get error => desktopLocale.languageCode == 'zh' ? _errorZh : _errorEn;
  bool _visible = true;
  int _revision = 0;
  Timer? _startup;

  void attach() {
    channel.setMethodCallHandler((call) async {
      if (call.method == 'changed') {
        _revision++;
        _apply(call.arguments as Map);
      }
    });
    unawaited(_request('state'));
  }

  void setVisible(bool visible) {
    _visible = visible;
    _session?.setWindowVisible(visible);
    if (visible) {
      unawaited(_request('state'));
      _session?.refresh();
    }
  }

  void toggle() {
    if (pending || _session == null) return;
    pending = true;
    _errorEn = _errorZh = '';
    notifyListeners();
    unawaited(_request(connected ? 'disconnect' : 'connect'));
  }

  void retry() {
    if (_session != null && !unavailable && error.isNotEmpty && !connected) {
      toggle();
      return;
    }
    unavailable = false;
    _errorEn = _errorZh = '';
    notifyListeners();
    _session?.refresh();
    unawaited(_request('retry'));
  }

  Future<void> _request(String method) async {
    final revision = ++_revision;
    try {
      final state = await channel
          .invokeMapMethod<String, dynamic>(method)
          .timeout(const Duration(seconds: 8));
      if (revision != _revision) return;
      if (state == null) throw const FormatException();
      _apply(state);
    } catch (_) {
      if (revision != _revision) return;
      _failed();
    }
  }

  void _failed() {
    _startup?.cancel();
    _startup = null;
    pending = false;
    unavailable = true;
    notifyListeners();
  }

  void _apply(Map state) {
    if (state['filesDir'] case final String dir when dir.isNotEmpty) {
      _filesDir = dir;
    }
    final address = state['endpoint'];
    final token = state['token'];
    final uri = address is String ? Uri.tryParse(address) : null;
    final previous = connected;
    connected = state['connected'] == true;
    pending = state['pending'] == true;
    final fallback = state['error'] as String? ?? '';
    _errorEn = state['errorEn'] as String? ?? fallback;
    _errorZh = state['errorZh'] as String? ?? fallback;
    unavailable = false;

    // Only accept the ephemeral loopback listener created by mobilehost.
    if (uri == null ||
        uri.scheme != 'http' ||
        uri.host != '127.0.0.1' ||
        !uri.hasPort ||
        uri.port < 1 ||
        uri.port > 65535 ||
        uri.userInfo.isNotEmpty ||
        uri.path.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        token is! String ||
        token.isEmpty) {
      unavailable = address != null;
      _detach();
    } else if (_session?.endpoint != uri || token != _token) {
      _detach();
      _token = token;
      _session =
          DesktopSession(
              apiFactory ??
                  (uri, token) => AckwrapApi(baseUri: uri, token: token),
              onOperation: onOperation,
            )
            ..setWindowVisible(_visible)
            ..connect(uri, token);
    } else if (previous != connected) {
      _session?.refresh();
    }
    if (_session == null && !unavailable && error.isEmpty) {
      // The channel can respond before the asynchronous Go startup finishes.
      _startup ??= Timer(const Duration(seconds: 20), _failed);
    } else {
      _startup?.cancel();
      _startup = null;
    }
    notifyListeners();
  }

  void _detach() {
    _session?.dispose();
    _session = null;
    _token = null;
  }

  @override
  void dispose() {
    _revision++;
    _startup?.cancel();
    channel.setMethodCallHandler(null);
    _detach();
    super.dispose();
  }
}
