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

class SourceGroupButton extends StatelessWidget {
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
  Widget build(BuildContext context) => AckwrapActionButton(
    label: label,
    icon: icon,
    iconSize: 14,
    autofocus: autofocus,
    onPressed: onPressed,
    variant: danger
        ? AckwrapButtonVariant.dangerAction
        : AckwrapButtonVariant.secondary,
    style: ButtonStyle(
      minimumSize: WidgetStatePropertyAll(
        Size(width, AckwrapTokens.of(context).controlHeight(32)),
      ),
      padding: WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: width == 64 ? 9 : 10, vertical: 4),
      ),
    ),
  );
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
