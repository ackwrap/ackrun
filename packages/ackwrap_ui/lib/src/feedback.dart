import 'package:material_ui/material_ui.dart';

import 'tokens.dart';

class AckwrapNotice extends StatelessWidget {
  const AckwrapNotice({
    super.key,
    required this.message,
    this.isError = false,
    this.actionLabel,
    this.onAction,
    this.onDismiss,
  });

  final String message;
  final bool isError;
  final String? actionLabel;
  final VoidCallback? onAction;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final foreground = isError
        ? colors.onErrorContainer
        : colors.onSecondaryContainer;
    return Semantics(
      liveRegion: true,
      child: Material(
        color: isError ? colors.errorContainer : colors.secondaryContainer,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(
            children: [
              Icon(
                isError ? Icons.info_outline : Icons.check_circle_outline,
                size: 18,
                color: foreground,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(message, style: TextStyle(color: foreground)),
              ),
              if (actionLabel != null)
                TextButton(
                  style: TextButton.styleFrom(foregroundColor: foreground),
                  onPressed: onAction,
                  child: Text(actionLabel!),
                ),
              if (onDismiss != null)
                IconButton(
                  tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                  onPressed: onDismiss,
                  color: foreground,
                  icon: const Icon(Icons.close, size: 18),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class AckwrapBadge extends StatelessWidget {
  const AckwrapBadge({
    super.key,
    required this.child,
    required this.color,
    this.padding = const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
    this.shape = const StadiumBorder(),
  });

  final Widget child;
  final Color color;
  final EdgeInsetsGeometry padding;
  final ShapeBorder shape;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: ShapeDecoration(color: color, shape: shape),
    child: Padding(padding: padding, child: child),
  );
}

class AckwrapStatusPill extends StatelessWidget {
  const AckwrapStatusPill({
    super.key,
    required this.label,
    this.icon,
    this.highlight = false,
    this.isError = false,
  });

  final String label;
  final IconData? icon;
  final bool highlight;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final t = AckwrapTokens.of(context);
    final (fill, color) = switch ((isError, highlight)) {
      (true, _) => (t.errorWash, t.error),
      (_, true) => (t.success.withValues(alpha: t.dark ? .12 : .10), t.success),
      _ => (t.inset, t.secondary),
    };
    return AckwrapBadge(
      color: fill,
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: color),
            const SizedBox(width: 5),
          ],
          Flexible(
            child: Text(
              label,
              style: theme.textTheme.labelMedium?.copyWith(
                color: color,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class AckwrapEmptyState extends StatelessWidget {
  const AckwrapEmptyState({
    super.key,
    required this.message,
    this.icon = Icons.info_outline,
    this.loading = false,
  });

  /// Table rows share the parent's scrollable.
  static Widget table({
    required String message,
    double verticalPadding = 20,
    TextStyle? style,
    bool center = false,
  }) => Padding(
    padding: EdgeInsets.symmetric(vertical: verticalPadding),
    child: center
        ? Center(child: Text(message, style: style))
        : Text(message, style: style, textAlign: TextAlign.center),
  );

  final String message;
  final IconData icon;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (loading)
              const CircularProgressIndicator()
            else
              Icon(icon, size: 32, color: theme.colorScheme.onSurfaceVariant),
            const SizedBox(height: 12),
            Text(
              message,
              style: theme.textTheme.bodyMedium,
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}

/// A bounded share of a total. Operation progress remains an overlay.
class AckwrapProgressBar extends StatelessWidget {
  const AckwrapProgressBar({
    super.key,
    required this.value,
    required this.backgroundColor,
    this.height = 5,
  });

  final double value, height;
  final Color backgroundColor;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(999),
    child: LinearProgressIndicator(
      minHeight: height,
      value: value.clamp(0.0, 1.0),
      backgroundColor: backgroundColor,
    ),
  );
}
