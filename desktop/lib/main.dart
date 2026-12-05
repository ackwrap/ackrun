import 'dart:io';

import 'package:flutter/widgets.dart';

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
  runApp(
    AckwrapDesktopApp(
      initialEndpoint: endpoint == null || endpoint.isEmpty
          ? 'http://127.0.0.1:18080'
          : endpoint,
      initialToken: Platform.environment['ACKWRAP_API_TOKEN'],
      readManagedPort: managed
          ? () => ackwrapWindowChannel.invokeMethod<int>('managedServicePort')
          : null,
      discoverManagedService: managed && (endpoint == null || endpoint.isEmpty),
      requestCustomCaption: Platform.isWindows,
      useNativeTray: Platform.isWindows || Platform.isLinux || Platform.isMacOS,
      languagePreference: language,
      motionPreference: motion,
    ),
  );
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
