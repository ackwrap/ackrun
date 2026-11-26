import 'package:flutter/material.dart';

import 'tokens.dart';

/// A persistent label that doesn't jump when the field receives focus.
class AckwrapField extends StatelessWidget {
  const AckwrapField({
    super.key,
    required this.label,
    required this.child,
    this.showLabel = true,
    this.labelStyle,
  });

  final String label;
  final Widget child;
  final bool showLabel;
  final TextStyle? labelStyle;

  @override
  Widget build(BuildContext context) {
    final field = Semantics(label: label, child: child);
    if (!showLabel) return field;
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 6,
      children: [
        ExcludeSemantics(
          child: Text(label, style: labelStyle ?? theme.textTheme.bodyMedium),
        ),
        field,
      ],
    );
  }
}

/// The closed select matches a WebUI field; its menu and input handling stay
/// native, including scrolling and keyboard focus.
class AckwrapSelect<T> extends StatelessWidget {
  const AckwrapSelect({
    super.key,
    this.fieldKey,
    this.label,
    this.showLabel = true,
    this.helperText,
    this.validator,
    this.disabledForeground,
    this.contentPadding,
    required this.value,
    required this.items,
    required this.onChanged,
  });

  final Key? fieldKey;
  final String? label, helperText;
  final bool showLabel;
  final T? value;
  final List<DropdownMenuItem<T>> items;
  final ValueChanged<T?>? onChanged;
  final FormFieldValidator<T>? validator;
  final Color? disabledForeground;
  final EdgeInsetsGeometry? contentPadding;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final t = AckwrapTokens.of(context);
    final disabledColor = disabledForeground ?? t.disabled;
    final border = t.dark
        ? t.fieldBorder.copyWith(borderSide: BorderSide.none)
        : t.fieldBorder;
    final field = DropdownButtonFormField<T>(
      key: fieldKey,
      initialValue: value,
      isExpanded: true,
      icon: const Icon(Icons.keyboard_arrow_down_rounded),
      iconSize: 16,
      iconEnabledColor: t.text,
      iconDisabledColor: disabledColor,
      dropdownColor: t.elevated,
      borderRadius: BorderRadius.circular(t.radiusSmall),
      style: theme.textTheme.bodySmall?.copyWith(
        fontSize: t.compact ? 12 : 14,
        color: onChanged == null ? disabledColor : t.text,
      ),
      decoration: InputDecoration(
        isDense: true,
        enabled: onChanged != null,
        constraints: BoxConstraints(minHeight: t.fieldHeight),
        contentPadding:
            contentPadding ??
            const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        border: border,
        enabledBorder: border,
        disabledBorder: border,
        focusedBorder: t.fieldBorder.copyWith(
          borderSide: BorderSide(color: t.accent),
        ),
        helperText: helperText,
        helperMaxLines: 2,
        errorMaxLines: 2,
      ),
      items: items,
      onChanged: onChanged,
      validator: validator,
    );
    return label == null
        ? field
        : AckwrapField(label: label!, showLabel: showLabel, child: field);
  }
}

/// Just like the WebUI grid, fields keep their order when they stack. A narrow
/// viewport or larger OS text can force a single column before labels overlap.
class AckwrapFormColumns extends StatelessWidget {
  const AckwrapFormColumns({
    super.key,
    required this.columns,
    required this.children,
    this.minColumnWidth = 136,
    this.minViewportWidth = 640,
    this.columnGap = 12,
    this.rowGap = 12,
  });

  final int columns;
  final double minColumnWidth;
  final double minViewportWidth;
  final double columnGap;
  final double rowGap;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final canSplit =
          MediaQuery.sizeOf(context).width >= minViewportWidth &&
          constraints.maxWidth >=
              MediaQuery.textScalerOf(context).scale(minColumnWidth) * columns +
                  columnGap * (columns - 1);
      final count = canSplit ? columns : 1;
      final width = (constraints.maxWidth - columnGap * (count - 1)) / count;
      return Wrap(
        spacing: columnGap,
        runSpacing: rowGap,
        children: [
          for (final child in children)
            SizedBox(width: width - (count > 1 ? .01 : 0), child: child),
        ],
      );
    },
  );
}

class AckwrapCheckbox extends StatelessWidget {
  const AckwrapCheckbox({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
    this.caption,
    this.inline = false,
    this.labelFirst = false,
    this.labelStyle,
    this.inlineGap,
  }) : assert(!inline || caption == null);

  final String label;
  final String? caption;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final bool inline;
  final bool labelFirst;
  final TextStyle? labelStyle;
  final double? inlineGap;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final style = labelStyle ?? Theme.of(context).textTheme.bodySmall;
    final change = onChanged;
    void setValue(bool? value) {
      if (value != null) change?.call(value);
    }

    if (!inline) {
      return CheckboxListTile(
        contentPadding: EdgeInsets.zero,
        dense: t.compact,
        visualDensity: t.compact
            ? VisualDensity.compact
            : VisualDensity.standard,
        controlAffinity: ListTileControlAffinity.leading,
        title: Text(label, style: style),
        subtitle: caption == null ? null : Text(caption!),
        value: value,
        onChanged: change == null ? null : setValue,
      );
    }
    final children = <Widget>[
      SizedBox.square(
        dimension: t.controlHeight(14),
        child: Transform.scale(
          scale: t.compact ? 13 / Checkbox.width : 1,
          transformHitTests: false,
          child: Checkbox(
            value: value,
            onChanged: change == null ? null : setValue,
            visualDensity: t.compact
                ? VisualDensity.compact
                : VisualDensity.standard,
            semanticLabel: label,
          ),
        ),
      ),
      Flexible(
        child: ExcludeSemantics(
          child: GestureDetector(
            onTap: change == null ? null : () => change(!value),
            child: Text(
              label,
              style: style?.copyWith(
                color: change == null ? t.disabled : t.text,
              ),
            ),
          ),
        ),
      ),
    ];
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: inlineGap ?? (t.compact ? 6 : 0),
      children: labelFirst ? children.reversed.toList() : children,
    );
  }
}
