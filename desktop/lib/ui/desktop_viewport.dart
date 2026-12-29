import 'package:flutter/widgets.dart';

import '../desktop_preferences.dart';

/// The OS already maps physical pixels to logical pixels. Apply only the
/// additional user zoom, inside the native caption but above the Navigator.
class DesktopViewport extends StatelessWidget {
  const DesktopViewport({
    super.key,
    required this.display,
    required this.child,
  });

  final DesktopDisplayPreference display;
  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final scale = display.scale;
      final size = box.biggest / scale;
      final data = MediaQuery.of(context);
      return _DisplayScope(
        notifier: display,
        child: MediaQuery(
          data: data.copyWith(
            size: size,
            devicePixelRatio: data.devicePixelRatio * scale,
            padding: data.padding / scale,
            viewPadding: data.viewPadding / scale,
            viewInsets: data.viewInsets / scale,
            systemGestureInsets: data.systemGestureInsets / scale,
          ),
          // Keep the element tree stable when crossing 100%. The same
          // transform is used for painting, hit testing and overlay anchors.
          child: SizedBox.expand(
            child: FittedBox(
              alignment: Alignment.topLeft,
              fit: BoxFit.fill,
              child: SizedBox.fromSize(size: size, child: child),
            ),
          ),
        ),
      );
    },
  );

  static DesktopDisplayPreference? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_DisplayScope>()?.notifier;
}

class _DisplayScope extends InheritedNotifier<DesktopDisplayPreference> {
  const _DisplayScope({required super.notifier, required super.child});
}
