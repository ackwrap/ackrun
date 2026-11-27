import 'dart:io';

import 'package:flutter/widgets.dart';

import 'desktop_app.dart';
import 'ssh_workbench_window.dart';

void main() {
  final endpoint = Platform.environment['ACKWRAP_DESKTOP_URL']?.trim();
  runApp(
    AckwrapDesktopApp(
      initialEndpoint: endpoint == null || endpoint.isEmpty
          ? 'http://127.0.0.1:18080'
          : endpoint,
      initialToken: Platform.environment['ACKWRAP_API_TOKEN'],
      requestCustomCaption: Platform.isWindows,
    ),
  );
}

@pragma('vm:entry-point')
void sshWorkbenchMain() => runApp(const SshWorkbenchWindow());
