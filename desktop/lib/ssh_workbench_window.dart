import 'dart:async';

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'ackwrap_api.dart';
import 'l10n/desktop_language.dart';
import 'l10n/desktop_ui_labels.dart';
import 'ssh_hosts_api.dart';
import 'ssh_sessions_api.dart';
import 'ui/ssh_session_view.dart';
import 'ui/window_title_bar.dart';

Future<void> openSshWorkbenchWindow(
  AckwrapApi api,
  SshHost host,
  Brightness brightness,
) => api.handOffSshWorkbench((endpoint, token) async {
  try {
    final opened = await ackwrapWindowChannel
        .invokeMethod<bool>('openSshWorkbench', {
          'endpoint': endpoint.toString(),
          'token': token,
          'hostId': host.id,
          'hostName': host.name,
          'locale': desktopLocale.toLanguageTag(),
          'title': strings.workbenchTitle(host.name),
          'dark': brightness == Brightness.dark,
        });
    if (opened == true) return;
  } on PlatformException {
    // Window creation errors never include the launch arguments in the UI.
  }
  throw ApiException(strings.workbenchOpenFailed);
});

class SshWorkbenchWindow extends StatefulWidget {
  const SshWorkbenchWindow({super.key});

  @override
  State<SshWorkbenchWindow> createState() => _SshWorkbenchWindowState();
}

class _SshWorkbenchWindowState extends State<SshWorkbenchWindow> {
  final _session = GlobalKey<SshSessionViewState>();
  final _visible = ValueNotifier(true);
  AckwrapApi? _api;
  int? _hostId;
  String _hostName = '';
  bool _dark = false;
  bool _customCaption = false;
  bool _failed = false;
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    ackwrapWindowChannel.setMethodCallHandler(_windowCommand);
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_load()));
  }

  Future<void> _load() async {
    try {
      final config = await ackwrapWindowChannel.invokeMethod<Object?>(
        'takeSshWorkbenchLaunch',
      );
      if (!mounted || _closing) return;
      if (config case {
        'endpoint': final String endpoint,
        'token': final String? token,
        'hostId': final int hostId,
        'hostName': final String hostName,
        'dark': final bool dark,
      } when hostId > 0 && hostName.isNotEmpty) {
        final api = AckwrapApi(
          baseUri: AckwrapApi.parseBaseUri(endpoint),
          token: token,
        );
        _api = api;
        final caption = await enableCustomWindowsCaption();
        if (!mounted || _closing) return;
        setState(() {
          _hostId = hostId;
          _hostName = hostName;
          _dark = dark;
          _customCaption = caption;
        });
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

  @override
  void dispose() {
    ackwrapWindowChannel.setMethodCallHandler(null);
    _visible.dispose();
    _api?.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final title = _hostName.isEmpty
        ? strings.sshWorkbench
        : strings.workbenchTitle(_hostName);
    final api = _api;
    final hostId = _hostId;
    return MaterialApp(
      title: title,
      locale: desktopLocale,
      supportedLocales: supportedDesktopLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      debugShowCheckedModeBanner: false,
      theme: ackwrapTheme(_dark ? Brightness.dark : Brightness.light),
      builder: (context, child) => AckwrapToastHost(
        labelForKind: desktopToastLabel,
        child: _customCaption
            ? WindowsFramedContent(title: title, child: child!)
            : child!,
      ),
      home: Scaffold(
        body: !_closing && api != null && hostId != null
            ? SshSessionView(
                key: _session,
                hostId: hostId,
                hostName: _hostName,
                hosts: SshHostsApi(api.workspaceRequest),
                sessions: SshSessionsApi(api),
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
