import 'package:flutter/widgets.dart';

const workspaceWideWidth = 1024.0;

/// The common content edge for pages shown inside the desktop workspace.
class WorkspacePageInsets extends InheritedWidget {
  const WorkspacePageInsets({
    super.key,
    required this.value,
    required super.child,
  });

  final EdgeInsets value;

  static EdgeInsets forWidth(double width) {
    final wide = width >= workspaceWideWidth;
    final side = wide ? 22.0 : (width >= 640 ? 24.0 : 16.0);
    return EdgeInsets.fromLTRB(side, wide ? 4 : 8, side, 24);
  }

  static EdgeInsets? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<WorkspacePageInsets>()?.value;

  @override
  bool updateShouldNotify(WorkspacePageInsets oldWidget) =>
      value != oldWidget.value;
}
