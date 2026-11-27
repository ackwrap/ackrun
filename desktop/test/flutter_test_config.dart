import 'dart:async';

import 'package:ackwrap_desktop/l10n/desktop_language.dart';
import 'package:flutter/widgets.dart';

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  initializeDesktopLanguage(const [Locale('zh')]);
  await testMain();
}
