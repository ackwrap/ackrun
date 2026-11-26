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
    this.width,
    this.iconSize,
    this.focusNode,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final AckwrapButtonSize size;
  final AckwrapButtonVariant variant;
  final double? width, iconSize;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final height = t.controlHeight(size.height);
    final minWidth = width ?? height;
    return IconButton(
      tooltip: label,
      focusNode: focusNode,
      icon: Icon(
        icon,
        size:
            iconSize ??
            switch (size) {
              AckwrapButtonSize.row || AckwrapButtonSize.table => 14,
              _ => 16,
            },
      ),
      style: ackwrapButtonStyle(context, variant: variant, size: size).copyWith(
        minimumSize: WidgetStatePropertyAll(
          Size(minWidth < height ? height : minWidth, height),
        ),
        padding: const WidgetStatePropertyAll(EdgeInsets.all(4)),
      ),
      onPressed: onPressed,
    );
  }
}
