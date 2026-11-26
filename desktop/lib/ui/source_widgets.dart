import 'package:flutter/material.dart';

import 'shared.dart';

typedef SourceNotice = ({String message, bool isError});

class SourceListPanel extends StatelessWidget {
  const SourceListPanel({
    super.key,
    required this.resource,
    required this.emptyMessage,
    required this.emptyIcon,
    required this.loading,
    required this.readFailed,
    required this.onRetry,
    this.list,
    this.footer,
  });

  final String resource;
  final String emptyMessage;
  final IconData emptyIcon;
  final bool loading;
  final bool readFailed;
  final VoidCallback onRetry;
  final Widget? list;
  final Widget? footer;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final hasList = list != null;
    final body =
        list ??
        (loading
            ? PagePlaceholder(message: '正在读取$resource…', loading: true)
            : readFailed
            ? _ReadFailure('无法读取$resource。', onRetry: onRetry)
            : PagePlaceholder(message: emptyMessage, icon: emptyIcon));
    return Material(
      color: colors.surface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: colors.outlineVariant),
      ),
      child: Column(
        children: [
          if (hasList && loading)
            LinearProgressIndicator(
              minHeight: 2,
              semanticsLabel: '正在更新$resource',
            ),
          if (hasList && readFailed)
            InlineNotice(
              message: '无法读取最新$resource，以下为上次结果。',
              isError: true,
              actionLabel: '重试',
              onAction: onRetry,
            ),
          Expanded(child: body),
          if (footer case final widget?) ...[const Divider(height: 1), widget],
        ],
      ),
    );
  }
}

class SourceRow extends StatelessWidget {
  const SourceRow({
    super.key,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.status,
    this.accent = false,
    this.actions = const [],
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final Widget status;
  final bool accent;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final identity = Row(
      children: [
        _Glyph(icon, accent: accent),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: theme.textTheme.titleSmall,
                overflow: TextOverflow.ellipsis,
                maxLines: 1,
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                overflow: TextOverflow.ellipsis,
                maxLines: 1,
              ),
            ],
          ),
        ),
      ],
    );
    final controls = Row(mainAxisSize: MainAxisSize.min, children: actions);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final inlineWidth = MediaQuery.textScalerOf(
            context,
          ).scale(actions.isEmpty ? 300 : 420);
          if (constraints.maxWidth < inlineWidth) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                identity,
                const SizedBox(height: 4),
                Wrap(
                  spacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [status, if (actions.isNotEmpty) controls],
                ),
              ],
            );
          }
          return Row(
            children: [
              Expanded(child: identity),
              const SizedBox(width: 8),
              status,
              if (actions.isNotEmpty) ...[const SizedBox(width: 4), controls],
            ],
          );
        },
      ),
    );
  }
}

class _Glyph extends StatelessWidget {
  const _Glyph(this.icon, {required this.accent});

  final IconData icon;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: accent ? colors.secondaryContainer : colors.primaryContainer,
        borderRadius: BorderRadius.circular(9),
      ),
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Icon(
          icon,
          size: 18,
          color: accent
              ? colors.onSecondaryContainer
              : colors.onPrimaryContainer,
        ),
      ),
    );
  }
}

class SourceIconButton extends StatelessWidget {
  const SourceIconButton({
    super.key,
    required this.label,
    required this.icon,
    required this.onPressed,
    this.color,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: label,
      icon: Icon(icon, size: 19),
      style: IconButton.styleFrom(
        foregroundColor: color,
        visualDensity: VisualDensity.compact,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      onPressed: onPressed,
    );
  }
}

class _ReadFailure extends StatelessWidget {
  const _ReadFailure(this.message, {required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline, color: colors.error, size: 26),
            const SizedBox(height: 8),
            Text(message, textAlign: TextAlign.center),
            TextButton(onPressed: onRetry, child: const Text('重试')),
          ],
        ),
      ),
    );
  }
}

// Parser-generated names can themselves be connection addresses. Do not render
// obvious addresses or links even if the API passed them as display labels.
final _connectionLabel = RegExp(
  r'://|@|::|(?:[a-f0-9]{1,4}:){2,}|(?:\d{1,3}\.){3}\d{1,3}'
  r'|\b(?:[a-z0-9-]+\.)+[a-z][a-z0-9-]*\b|\b[a-z0-9-]+:\d+\b|\blocalhost\b',
  caseSensitive: false,
);

String sourceLabel(String value, String fallback) {
  final label = value.trim();
  return label.isEmpty ||
          label.startsWith('{') ||
          _connectionLabel.hasMatch(label)
      ? fallback
      : label;
}

/// Owns a single modal route so replacement of this connection also removes
/// its dialog (including any unsaved secret input).
class SourceDialogScope {
  Route<dynamic>? _route;

  bool get isOpen => _route != null;

  Future<T?> show<T>(BuildContext context, WidgetBuilder builder) async {
    if (isOpen) return null;
    final navigator = Navigator.of(context, rootNavigator: true);
    final route = DialogRoute<T>(
      context: context,
      themes: InheritedTheme.capture(from: context, to: navigator.context),
      builder: builder,
      barrierDismissible: false,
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
