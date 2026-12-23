import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../library_options_api.dart';
import '../l10n/desktop_language.dart';

String groupSubscriptionLabel(
  Set<String> ids,
  List<LibraryNodeFacet> subscriptions,
) {
  if (ids.isEmpty) return strings.all;
  final labels = {for (final item in subscriptions) item.value: item.label};
  return ids
      .map((id) => labels[id] ?? strings.subscriptions2(id.toString()))
      .join('、');
}

/// Requests focus before opening a route so mouse and keyboard both have a
/// deterministic return target.
class SourceGroupButton extends StatefulWidget {
  const SourceGroupButton(
    this.label, {
    super.key,
    required this.onPressed,
    this.icon,
    this.width = 52,
    this.autofocus = false,
    this.danger = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final double width;
  final bool autofocus, danger;

  @override
  State<SourceGroupButton> createState() => _SourceGroupButtonState();
}

class _SourceGroupButtonState extends State<SourceGroupButton> {
  final _focus = FocusNode();

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final icon = widget.icon;
    return OutlinedButton(
      focusNode: _focus,
      autofocus: widget.autofocus,
      onPressed: widget.onPressed == null
          ? null
          : () {
              _focus.requestFocus();
              widget.onPressed!();
            },
      style:
          ackwrapButtonStyle(
            context,
            size: AckwrapButtonSize.action,
            variant: widget.danger
                ? AckwrapButtonVariant.dangerAction
                : AckwrapButtonVariant.secondary,
          ).copyWith(
            minimumSize: WidgetStatePropertyAll(
              Size(widget.width, t.controlHeight(32)),
            ),
            padding: WidgetStatePropertyAll(
              EdgeInsets.symmetric(
                horizontal: widget.width == 64 ? 9 : 10,
                vertical: 4,
              ),
            ),
          ),
      child: icon == null
          ? Text(widget.label)
          : Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 6,
              children: [
                Icon(icon, size: 14),
                Flexible(child: Text(widget.label)),
              ],
            ),
    );
  }
}

class SourceGroupCheck extends StatelessWidget {
  const SourceGroupCheck({
    super.key,
    required this.label,
    required this.value,
    this.onChanged,
    this.caption = false,
    this.large = false,
  });

  final String label;
  final bool? value;
  final VoidCallback? onChanged;
  final bool caption, large;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final size = t.controlHeight(large ? 18 : 16);
    final checkbox = SizedBox.square(
      dimension: size,
      child: Transform.scale(
        scale: t.compact && !large ? 13 / Checkbox.width : 1,
        transformHitTests: false,
        child: Checkbox(
          value: value,
          tristate: true,
          semanticLabel: label,
          onChanged: onChanged == null ? null : (_) => onChanged!(),
          visualDensity: VisualDensity.compact,
        ),
      ),
    );
    if (!caption) return checkbox;
    return Row(
      spacing: 6,
      children: [
        checkbox,
        Flexible(
          child: ExcludeSemantics(
            child: GestureDetector(
              onTap: onChanged,
              child: Text(label, style: Theme.of(context).textTheme.bodySmall),
            ),
          ),
        ),
      ],
    );
  }
}

class SourceGroupChoice extends StatelessWidget {
  const SourceGroupChoice({
    super.key,
    required this.label,
    required this.checked,
    this.onChanged,
    this.count,
    this.highlight = true,
  });

  final String label;
  final bool checked, highlight;
  final int? count;
  final VoidCallback? onChanged;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final active = checked && highlight;
    final base = ackwrapButtonStyle(context, size: AckwrapButtonSize.table);
    return Semantics(
      checked: checked,
      child: OutlinedButton(
        onPressed: onChanged,
        style: base.copyWith(
          minimumSize: WidgetStatePropertyAll(Size(0, t.fieldHeight)),
          padding: const WidgetStatePropertyAll(
            EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          ),
          textStyle: const WidgetStatePropertyAll(TextStyle(fontSize: 12)),
          foregroundColor: WidgetStatePropertyAll(
            active ? t.buttonText : t.secondary,
          ),
          backgroundColor: WidgetStateProperty.resolveWith(
            (states) => active
                ? t.buttonPrimary
                : states.contains(WidgetState.hovered)
                ? t.buttonHover
                : t.buttonFill,
          ),
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(t.radiusMedium),
            ),
          ),
          side: WidgetStateProperty.resolveWith(
            (states) => BorderSide(
              color: states.contains(WidgetState.focused)
                  ? t.accent
                  : active
                  ? t.accentBorder
                  : t.border,
              width: states.contains(WidgetState.focused) ? 2 : 1,
            ),
          ),
        ),
        child: Row(
          spacing: 8,
          children: [
            ExcludeSemantics(
              child: Container(
                width: 16,
                height: 16,
                decoration: BoxDecoration(
                  color: checked
                      ? (active ? t.buttonText : t.buttonPrimary)
                      : t.buttonHover,
                  borderRadius: BorderRadius.circular(3),
                  border: Border.all(
                    color: checked ? Colors.transparent : t.tertiary,
                  ),
                ),
                child: checked
                    ? Icon(
                        Icons.check,
                        size: 13,
                        color: active ? t.buttonPrimary : t.buttonText,
                      )
                    : null,
              ),
            ),
            Expanded(
              child: AckwrapFlagText(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (count case final n?)
              Text(
                '$n',
                style: TextStyle(color: active ? t.buttonText : t.tertiary),
              ),
          ],
        ),
      ),
    );
  }
}
