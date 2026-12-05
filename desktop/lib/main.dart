import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';

import 'ackwrap_api.dart';
import 'desktop_app.dart';
import 'desktop_preferences.dart';
import 'l10n/desktop_language.dart';
import 'ssh_workbench_window.dart';
import 'ui/window_title_bar.dart';

Future<void> main(List<String> arguments) async {
  final binding = WidgetsFlutterBinding.ensureInitialized();
  final language = DesktopLanguagePreference.local();
  final motion = DesktopMotionPreference.local();
  await Future.wait([language.load(), motion.load()]);
  initializeDesktopLanguage(
    binding.platformDispatcher.locales,
    preferred: language.preferred,
  );
  final endpoint = Platform.environment['ACKWRAP_DESKTOP_URL']?.trim();
  final managed = Platform.isWindows && arguments.contains('--managed-service');
  final automatic = managed && (endpoint == null || endpoint.isEmpty);
  runApp(
    AckwrapDesktopApp(
      initialEndpoint: endpoint == null || endpoint.isEmpty
          ? 'http://127.0.0.1:18080'
          : endpoint,
      initialToken: automatic ? null : Platform.environment['ACKWRAP_API_TOKEN'],
      readManagedConnection: managed ? _readManagedConnection : null,
      discoverManagedService: automatic,
      requestCustomCaption: Platform.isWindows,
      useNativeTray: Platform.isWindows || Platform.isLinux || Platform.isMacOS,
      languagePreference: language,
      motionPreference: motion,
    ),
  );
}

Future<ManagedServiceDetails?> _readManagedConnection() async {
  final service = await ackwrapWindowChannel.invokeMapMethod<String, Object?>(
    'managedServiceConnection',
  );
  if (service case {
    'pid': final int runningPID,
    'record': final String record,
  }) {
    if (jsonDecode(record) case {
      'pid': final int writerPID,
      'port': final int port,
      'token': final String token,
    } when runningPID > 0 && runningPID == writerPID) {
      return (port: port, token: token);
    }
  }
  return null;
}

@pragma('vm:entry-point')
void sshWorkbenchMain(List<String> arguments) {
  final binding = WidgetsFlutterBinding.ensureInitialized();
  initializeDesktopLanguage(
    binding.platformDispatcher.locales,
    preferred: desktopLocaleForTag(arguments.firstOrNull),
  );
  runApp(const SshWorkbenchWindow());
}
