import 'dart:async';

import 'package:ackwrap_desktop/l10n/desktop_language.dart';
import 'package:flutter/foundation.dart' show BindingBase;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  initializeDesktopLanguage(const [Locale('zh')]);
  // Flow tests can settle while synthetic operations are pending. Animation
  // tests opt back into normal motion and pump explicit frame times.
  setUp(() {
    if (BindingBase.debugBindingType() == null) return;
    TestWidgetsFlutterBinding
        .instance
        .platformDispatcher
        .accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
      disableAnimations: true,
    );
  });
  await testMain();
}
