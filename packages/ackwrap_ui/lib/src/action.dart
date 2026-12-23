import 'package:material_ui/material_ui.dart';

import 'theme.dart';
import 'tokens.dart';

/// A labeled WebUI action. On desktop it keeps focus at the opener when an
/// action presents a dialog, whether activated by mouse or keyboard.
class AckwrapActionButton extends StatefulWidget {
  const AckwrapActionButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.size = AckwrapButtonSize.action,
    this.variant = AckwrapButtonVariant.secondary,
    this.trailing,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final AckwrapButtonSize size;
  final AckwrapButtonVariant variant;

  /// A non-interactive adornment, such as a count, kept inside the button.
  final Widget? trailing;

  @override
  State<AckwrapActionButton> createState() => _AckwrapActionButtonState();
}

class _AckwrapActionButtonState extends State<AckwrapActionButton> {
  final _focus = FocusNode();

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final icon = widget.icon;
    final trailing = widget.trailing;
    final label = Text(widget.label);
    return OutlinedButton(
      focusNode: _focus,
      style: ackwrapButtonStyle(
        context,
        size: widget.size,
        variant: widget.variant,
      ),
      onPressed: widget.onPressed == null
          ? null
          : () {
              _focus.requestFocus();
              widget.onPressed!();
            },
      child: icon == null && trailing == null
          ? label
          : Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 6,
              children: [
                if (icon != null)
                  Icon(
                    icon,
                    size: widget.size == AckwrapButtonSize.field ? 16 : 13,
                  ),
                Flexible(child: label),
                ?trailing,
              ],
            ),
    );
  }
}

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
    this.iconBuilder,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final AckwrapButtonSize size;
  final AckwrapButtonVariant variant;
  final double? width, iconSize;
  final FocusNode? focusNode;
  final Widget Function(Widget icon)? iconBuilder;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final height = t.controlHeight(size.height);
    final minWidth = width ?? height;
    final glyph = Icon(
      icon,
      size:
          iconSize ??
          switch (size) {
            AckwrapButtonSize.row || AckwrapButtonSize.table => 14,
            _ => 16,
          },
    );
    return IconButton(
      tooltip: label,
      focusNode: focusNode,
      icon: iconBuilder?.call(glyph) ?? glyph,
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
