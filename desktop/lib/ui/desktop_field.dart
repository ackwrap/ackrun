import 'package:flutter/material.dart';

/// A persistent label for a desktop form field; it doesn't jump when focused.
class DesktopField extends StatelessWidget {
  const DesktopField({
    super.key,
    required this.label,
    required this.child,
    this.showLabel = true,
  });

  final String label;
  final Widget child;
  final bool showLabel;

  @override
  Widget build(BuildContext context) {
    final field = Semantics(label: label, child: child);
    if (!showLabel) return field;
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 5,
      children: [
        ExcludeSemantics(
          child: Text(
            label,
            style: theme.textTheme.labelMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        field,
      ],
    );
  }
}
