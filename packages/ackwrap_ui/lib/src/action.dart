import 'package:flutter/material.dart';

import 'theme.dart';
import 'tokens.dart';

/// Icon-only equivalent of a WebUI action button, with an accessible label.
class AckwrapIconAction extends StatelessWidget {
  const AckwrapIconAction({
    super.key,
    required this.label,
    required this.icon,
    required this.onPressed,
    this.size = AckwrapButtonSize.action,
    this.variant = AckwrapButtonVariant.secondary,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final AckwrapButtonSize size;
  final AckwrapButtonVariant variant;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    return IconButton(
      tooltip: label,
      icon: Icon(icon, size: size == AckwrapButtonSize.row ? 14 : 16),
      style: ackwrapButtonStyle(context, variant: variant, size: size).copyWith(
        minimumSize: WidgetStatePropertyAll(
          Size.square(t.controlHeight(size.height)),
        ),
        padding: const WidgetStatePropertyAll(EdgeInsets.all(4)),
      ),
      onPressed: onPressed,
    );
  }
}
