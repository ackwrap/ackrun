import 'dart:async';

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'ackwrap_api.dart';
import 'desktop_preferences.dart';
import 'l10n/desktop_language.dart';
import 'l10n/desktop_ui_labels.dart';
import 'managed_service_connection.dart';
import 'ssh_hosts_api.dart';
import 'ssh_sessions_api.dart';
import 'ui/ssh_session_view.dart';
import 'ui/desktop_viewport.dart';
import 'ui/window_title_bar.dart';

Future<void> openSshWorkbenchWindow(
  AckwrapApi api,
  SshHost host,
  AckwrapTokens tokens,
) => api.handOffSshWorkbench((endpoint, token) async {
  try {
    final opened = await ackwrapWindowChannel.invokeMethod<bool>(
      'openSshWorkbench',
      {
        'endpoint': endpoint?.toString(),
        'token': token,
        'hostId': host.id,
        'hostName': host.name,
        'locale': desktopLocale.toLanguageTag(),
        'title': strings.workbenchTitle(host.name),
        'dark': tokens.dark,
        'glass': tokens.glass,
      },
    );
    if (opened == true) return;
  } on PlatformException {
    // Window creation errors never include the launch arguments in the UI.
  }
  throw ApiException(strings.workbenchOpenFailed);
});

class SshWorkbenchWindow extends StatefulWidget {
  const SshWorkbenchWindow({super.key, this.display});

  final DesktopDisplayPreference? display;

  @override
  State<SshWorkbenchWindow> createState() => _SshWorkbenchWindowState();
}

class _SshWorkbenchWindowState extends State<SshWorkbenchWindow> {
  late final _display = widget.display ?? DesktopDisplayPreference(null);
  final _session = GlobalKey<SshSessionViewState>();
  final _visible = ValueNotifier(true);
  late final SshHostsApi _hosts;
  late final SshSessionsApi _sessions;
  AckwrapApi? _api;
  int? _hostId;
  String _hostName = '';
  bool _dark = false;
  bool _glass = false;
  bool _customCaption = false;
  bool _failed = false;
  bool _closing = false;
  bool _receivedLocale = false;

  String get _title => _hostName.isEmpty
      ? strings.sshWorkbench
      : strings.workbenchTitle(_hostName);

  @override
  void initState() {
    super.initState();
    ackwrapWindowChannel.setMethodCallHandler(_windowCommand);
    desktopLocaleChanges.addListener(_languageChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_load()));
  }

  Future<void> _load() async {
    try {
      final config = await ackwrapWindowChannel.invokeMethod<Object?>(
        'takeSshWorkbenchLaunch',
      );
      if (!mounted || _closing) return;
      if (config
          case {
            'endpoint': final String? endpoint,
            'token': final String? token,
            'hostId': final int hostId,
            'hostName': final String hostName,
            'dark': final bool dark,
          }
          when hostId > 0 && hostName.isNotEmpty) {
        if (config case {'locale': final String tag} when !_receivedLocale) {
          _applyLocale(tag);
        }
        final api = endpoint == null
            ? AckwrapApi.managed(
                readConnection: readManagedServiceConnection,
                socketPath: managedServiceSocketPath,
                token: token,
              )
            : AckwrapApi(
                baseUri: AckwrapApi.parseBaseUri(endpoint),
                token: token,
              );
        _api = api;
        _hosts = SshHostsApi(api.workspaceRequest);
        _sessions = SshSessionsApi(api);
        final caption = await enableCustomWindowsCaption();
        if (!mounted || _closing) return;
        setState(() {
          _hostId = hostId;
          _hostName = hostName;
          _dark = dark;
          _glass = config['glass'] == true;
          _customCaption = caption;
        });
        unawaited(_syncNativeTitle());
        return;
      }
    } on ApiException {
      // Invalid local connection parameters use the same startup message.
    } on PlatformException {
      // The window can still be closed with the native controls.
    }
    if (mounted && !_closing) setState(() => _failed = true);
  }

  Future<void> _windowCommand(MethodCall call) async {
    if (call.method == 'setSshWorkbenchLocale' && call.arguments is String) {
      if (mounted && !_closing) {
        _receivedLocale = true;
        _applyLocale(call.arguments as String);
      }
      return;
    }
    if (call.method == 'setSshWorkbenchVisible' && call.arguments is bool) {
      if (mounted && !_closing) _visible.value = call.arguments as bool;
      return;
    }
    if (call.method != 'prepareSshWorkbenchClose') {
      throw MissingPluginException();
    }
    if (!mounted || _closing) return;
    final releasing = _session.currentState?.shutdown();
    setState(() => _closing = true);
    try {
      await releasing;
    } finally {
      _api?.close();
    }
  }

  void _applyLocale(String tag) {
    if (desktopLocaleForTag(tag) case final locale?) {
      initializeDesktopLanguage(const [], preferred: locale);
    }
  }

  void _languageChanged() {
    setState(() {});
    if (_hostName.isNotEmpty) unawaited(_syncNativeTitle());
  }

  Future<void> _syncNativeTitle() async {
    try {
      await ackwrapWindowChannel.invokeMethod<void>(
        'setSshWorkbenchTitle',
        _title,
      );
    } on PlatformException {
      // Keep the Flutter caption even if the native window has closed.
    }
  }

  @override
  void dispose() {
    desktopLocaleChanges.removeListener(_languageChanged);
    ackwrapWindowChannel.setMethodCallHandler(null);
    _visible.dispose();
    _api?.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final title = _title;
    final hostId = _hostId;
    return MaterialApp(
      title: title,
      locale: desktopLocale,
      supportedLocales: supportedDesktopLocales,
      localizationsDelegates: desktopLocalizationDelegates,
      debugShowCheckedModeBanner: false,
      theme: ackwrapTheme(
        _dark ? Brightness.dark : Brightness.light,
        glass: _glass,
        density: _display.density,
      ),
      builder: (context, child) {
        final view = DesktopViewport(
          display: _display,
          child: AckwrapToastHost(
            labelForKind: desktopToastLabel,
            child: child!,
          ),
        );
        return _customCaption
            ? DesktopFramedContent(title: title, child: view)
            : view;
      },
      home: Scaffold(
        backgroundColor:
            _customCaption && _glass && !MediaQuery.highContrastOf(context)
            ? Colors.transparent
            : null,
        body: !_closing && hostId != null
            ? SshSessionView(
                key: _session,
                hostId: hostId,
                hostName: _hostName,
                hosts: _hosts,
                sessions: _sessions,
                windowVisible: _visible,
              )
            : AckwrapEmptyState(
                message: _closing
                    ? strings.workbenchClosing
                    : _failed
                    ? strings.workbenchInitFailed
                    : strings.workbenchOpening,
                icon: Icons.terminal_rounded,
              ),
      ),
    );
  }
}
