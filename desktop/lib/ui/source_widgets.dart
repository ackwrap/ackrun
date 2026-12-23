import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../library_label.dart';

typedef SourceNotice = ({String message, bool isError});

String sourceLabel(String value, String fallback) =>
    libraryDisplayLabel(value, fallback);

/// Owns modal routes so replacement of this connection also removes
/// its dialog (including any unsaved secret input).
class SourceDialogScope {
  final _routes = <Route<dynamic>>[];

  bool get isOpen => _routes.isNotEmpty;

  /// Also track popups opened by an embedded widget on the host navigator.
  void track(PopupRoute<dynamic> route) {
    if (_routes.contains(route)) return;
    _routes.add(route);
    route.popped.then((_) => _routes.remove(route));
  }

  Future<T?> show<T>(
    BuildContext context,
    WidgetBuilder builder, {
    bool dismissible = false,
    bool nested = false,
  }) async {
    if (isOpen && !nested) return null;
    final navigator = Navigator.of(context, rootNavigator: true);
    final route = DialogRoute<T>(
      context: context,
      themes: InheritedTheme.capture(from: context, to: navigator.context),
      builder: (context) {
        // Rebuild the contents of an open dialog without replacing its route.
        Localizations.localeOf(context);
        return builder(context);
      },
      barrierDismissible: dismissible,
      barrierColor: AckwrapTokens.of(context).overlay,
    );
    _routes.add(route);
    try {
      return await navigator.push(route);
    } finally {
      _routes.remove(route);
    }
  }

  void dispose() {
    if (!isOpen) return;
    final routes = _routes.reversed.toList();
    _routes.clear();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final route in routes) {
        final navigator = route.navigator;
        if (navigator != null && navigator.mounted && route.isActive) {
          navigator.removeRoute(route);
        }
      }
    });
  }
}
