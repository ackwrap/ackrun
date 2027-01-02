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
    this.autofocus = false,
    this.iconSize,
    this.spacing = 6,
    this.usePlatformIcon = false,
    this.tooltip,
    this.style,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final AckwrapButtonSize size;
  final AckwrapButtonVariant variant;

  /// A non-interactive adornment, such as a count, kept inside the button.
  final Widget? trailing;
  final bool autofocus;
  final double? iconSize;
  final double spacing;
  final bool usePlatformIcon;
  final String? tooltip;
  final ButtonStyle? style;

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
    final tooltip = widget.tooltip;
    final label = Text(
      widget.label,
      maxLines: tooltip == null ? null : 1,
      overflow: tooltip == null ? null : TextOverflow.ellipsis,
    );
    final base = ackwrapButtonStyle(
      context,
      size: widget.size,
      variant: widget.variant,
    );
    final style = widget.style?.merge(base) ?? base;
    final callback = widget.onPressed;
    void activate() {
      _focus.requestFocus();
      callback!();
    }

    final glyph = icon == null
        ? null
        : Icon(
            icon,
            size:
                widget.iconSize ??
                (widget.size == AckwrapButtonSize.field ? 16 : 13),
          );
    if (widget.usePlatformIcon && trailing == null && tooltip == null) {
      return OutlinedButton.icon(
        focusNode: _focus,
        autofocus: widget.autofocus,
        onPressed: callback == null ? null : activate,
        style: style,
        icon: glyph,
        label: label,
      );
    }
    final content = icon == null && trailing == null
        ? label
        : Row(
            mainAxisSize: MainAxisSize.min,
            spacing: widget.spacing,
            children: [
              ?glyph,
              Flexible(child: label),
              ?trailing,
            ],
          );
    return OutlinedButton(
      focusNode: _focus,
      autofocus: widget.autofocus,
      style: style,
      onPressed: callback == null ? null : activate,
      child: tooltip == null
          ? content
          : Tooltip(
              message: tooltip,
              excludeFromSemantics: true,
              child: content,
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
