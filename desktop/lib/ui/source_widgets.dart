import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';

import '../library_options_api.dart';

typedef SourceNotice = ({String message, bool isError});

String sourceLabel(String value, String fallback) =>
    libraryDisplayLabel(value, fallback);

/// Owns a single modal route so replacement of this connection also removes
/// its dialog (including any unsaved secret input).
class SourceDialogScope {
  Route<dynamic>? _route;

  bool get isOpen => _route != null;

  Future<T?> show<T>(
    BuildContext context,
    WidgetBuilder builder, {
    bool dismissible = false,
  }) async {
    if (isOpen) return null;
    final navigator = Navigator.of(context, rootNavigator: true);
    final route = DialogRoute<T>(
      context: context,
      themes: InheritedTheme.capture(from: context, to: navigator.context),
      builder: builder,
      barrierDismissible: dismissible,
      barrierColor: AckwrapTokens.of(context).overlay,
    );
    _route = route;
    try {
      return await navigator.push(route);
    } finally {
      if (identical(_route, route)) _route = null;
    }
  }

  void dispose() {
    final route = _route;
    _route = null;
    if (route == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final navigator = route.navigator;
      if (navigator != null && navigator.mounted && route.isActive) {
        navigator.removeRoute(route);
      }
    });
  }
}
