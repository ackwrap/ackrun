import 'dart:async';

import 'package:ackwrap_desktop/ackwrap_api.dart';
import 'package:ackwrap_desktop/l10n/desktop_language.dart';
import 'package:ackwrap_desktop/ui/desktop_session.dart';
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// The native VPN service owns the tunnel and publishes its current state.
class VpnController extends ChangeNotifier {
  VpnController({this.apiFactory, this.onOperation});

  static const channel = MethodChannel('org.ackwrap.mobile/vpn');
  final DesktopApiFactory? apiFactory;
  final ValueChanged<OperationResult>? onOperation;
  DesktopSession? _session;
  DesktopSession? get session => _session;
  String? _filesDir;
  String? get filesDir => _filesDir;
  ManagedServiceDetails? _service;
  bool get _ios => defaultTargetPlatform == TargetPlatform.iOS;
  bool connected = false;
  bool pending = false;
  bool unavailable = false;
  String _errorEn = '';
  String _errorZh = '';
  String get error => desktopLocale.languageCode == 'zh' ? _errorZh : _errorEn;
  bool _visible = true;
  int _revision = 0;
  Timer? _startup;
  StreamSubscription<RealtimeEvent>? _widgetUpdates;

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
    // On iOS the offline backend releases the app group while suspended.
    // Wait for a current native snapshot before issuing foreground requests.
    if (!_ios || !visible) _session?.setWindowVisible(visible);
    if (_ios && !visible) {
      _startup?.cancel();
      _startup = null;
    }
    if (visible) {
      unawaited(_request('state'));
      if (!_ios) _session?.refresh();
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
    if (_service != null) _session?.refresh();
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
      if (_ios && _filesDir != null && _filesDir != dir) _detach();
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

    if (_ios &&
        _session != null &&
        pending &&
        address == null &&
        token == null &&
        error.isEmpty) {
      // A pending snapshot with no listener is the normal iOS handoff. Keep
      // the widget tree mounted but do not send requests to the old port.
      _service = null;
      _session!.setWindowVisible(false);
    } else if (uri == null ||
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
    } else {
      final next = (port: uri.port, token: token);
      final session = _session;
      final suspended = _ios && session != null && !session.windowVisible;
      if (session == null || (!suspended && _service != next)) {
        _detach();
        _service = next;
        _session =
            DesktopSession(apiFactory ?? _createApi, onOperation: onOperation)
              ..setWindowVisible(_visible)
              ..connect(uri, token);
        if (_ios) {
          _widgetUpdates = _session!.workspaceUpdates.listen((event) {
            if (connected && event.type == 'local.proxy.changed') {
              unawaited(_refreshWidgets());
            }
          });
        }
      } else {
        _service = next;
        if (suspended && _visible) {
          session.setWindowVisible(true);
          session.refresh();
        } else if (previous != connected) {
          session.refresh();
        }
      }
    }
    if (_service == null &&
        !unavailable &&
        error.isEmpty &&
        (!_ios || _visible)) {
      // The channel can respond before the asynchronous Go startup finishes.
      _startup ??= Timer(const Duration(seconds: 20), _failed);
    } else {
      _startup?.cancel();
      _startup = null;
    }
    notifyListeners();
  }

  DesktopApi _createApi(Uri uri, String? token) => _ios
      ? AckwrapApi.managed(readConnection: () async => _service)
      : AckwrapApi(baseUri: uri, token: token);

  Future<void> _refreshWidgets() async {
    try {
      await channel.invokeMethod<void>('proxyChanged');
    } on PlatformException {
      // The selector change already succeeded. WidgetKit can retry later.
    } on MissingPluginException {
      // The Flutter scene is no longer attached.
    }
  }

  void _detach() {
    unawaited(_widgetUpdates?.cancel());
    _widgetUpdates = null;
    _session?.dispose();
    _session = null;
    _service = null;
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
