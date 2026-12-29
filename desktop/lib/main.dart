import 'dart:io';

import 'package:flutter/widgets.dart';

import 'desktop_app.dart';
import 'desktop_preferences.dart';
import 'l10n/desktop_language.dart';
import 'managed_service_connection.dart';
import 'ssh_workbench_window.dart';

void _configureImageCache() {
  final cache = PaintingBinding.instance.imageCache;
  cache.maximumSize = 128;
  cache.maximumSizeBytes = 24 << 20;
}

Future<void> main(List<String> arguments) async {
  final binding = WidgetsFlutterBinding.ensureInitialized();
  _configureImageCache();
  final language = DesktopLanguagePreference.local();
  final motion = DesktopMotionPreference.local();
  final appearance = DesktopThemePreference.local();
  final display = DesktopDisplayPreference.local();
  await Future.wait([
    language.load(),
    motion.load(),
    appearance.load(),
    display.load(),
  ]);
  initializeDesktopLanguage(
    binding.platformDispatcher.locales,
    preferred: language.preferred,
  );
  final endpoint = Platform.environment['ACKWRAP_DESKTOP_URL']?.trim();
  final managed =
      (Platform.isMacOS &&
          const bool.fromEnvironment('ACKWRAP_PACKAGED_MACOS')) ||
      (Platform.isWindows || Platform.isLinux) &&
          arguments.contains('--managed-service');
  final automatic = managed && (endpoint == null || endpoint.isEmpty);
  runApp(
    AckwrapDesktopApp(
      initialEndpoint: endpoint == null || endpoint.isEmpty
          ? 'http://127.0.0.1:18080'
          : endpoint,
      initialToken: automatic
          ? null
          : Platform.environment['ACKWRAP_API_TOKEN'],
      readManagedConnection: managed ? readManagedServiceConnection : null,
      managedSocketPath: managed ? managedServiceSocketPath : null,
      discoverManagedService: automatic,
      requestCustomCaption: Platform.isWindows,
      useLinuxWindowFrame: Platform.isLinux,
      useNativeTray: Platform.isWindows || Platform.isLinux || Platform.isMacOS,
      languagePreference: language,
      motionPreference: motion,
      themePreference: appearance,
      displayPreference: display,
    ),
  );
}

@pragma('vm:entry-point')
Future<void> sshWorkbenchMain(List<String> arguments) async {
  final binding = WidgetsFlutterBinding.ensureInitialized();
  _configureImageCache();
  initializeDesktopLanguage(
    binding.platformDispatcher.locales,
    preferred: desktopLocaleForTag(arguments.firstOrNull),
  );
  final display = DesktopDisplayPreference.local();
  await display.load();
  runApp(SshWorkbenchWindow(display: display));
}
