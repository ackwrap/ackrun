import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'tokens.dart';

part 'select.dart';

/// Share decoration across controlled, form-backed and debounced searches.
/// The caller owns query state and decides when to show the clear action.
InputDecoration ackwrapSearchDecoration({
  String? hintText,
  String? labelText,
  IconData icon = Icons.search_rounded,
  double? iconSize,
  VoidCallback? onClear,
  Widget clearIcon = const Icon(Icons.close_rounded, size: 18),
  EdgeInsetsGeometry? contentPadding,
  Color? fillColor,
  bool? isDense,
}) => InputDecoration(
  labelText: labelText,
  hintText: hintText,
  prefixIcon: Icon(icon, size: iconSize),
  suffixIcon: onClear == null
      ? null
      : IconButton(onPressed: onClear, icon: clearIcon),
  contentPadding: contentPadding,
  fillColor: fillColor,
  isDense: isDense,
);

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
    final t = AckwrapTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: t.mobile ? 3 : 6,
      children: [
        ExcludeSemantics(
          child: Text(
            label,
            style:
                labelStyle ??
                (t.mobile
                    ? theme.textTheme.bodySmall?.copyWith(
                        color: t.secondary,
                        fontSize: 11.5,
                        height: 1.3,
                      )
                    : theme.textTheme.bodyMedium),
          ),
        ),
        field,
      ],
    );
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
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final colGap = t.mobile ? math.min(columnGap, 8.0) : columnGap;
        final rGap = t.mobile ? math.min(rowGap, 8.0) : rowGap;
        final int count;
        if (t.mobile) {
          final targetCols = math.min(columns, 2);
          final effectiveMinWidth =
              minColumnWidth <= 200 && minViewportWidth <= 640
              ? math.min(minColumnWidth, 136.0)
              : minColumnWidth;
          final canSplit =
              columns >= 2 &&
              constraints.maxWidth >=
                  MediaQuery.textScalerOf(context).scale(effectiveMinWidth) *
                          targetCols +
                      colGap * (targetCols - 1);
          count = canSplit ? targetCols : 1;
        } else {
          final canSplit =
              MediaQuery.sizeOf(context).width >= minViewportWidth &&
              constraints.maxWidth >=
                  MediaQuery.textScalerOf(context).scale(minColumnWidth) *
                          columns +
                      colGap * (columns - 1);
          count = canSplit ? columns : 1;
        }
        final width = (constraints.maxWidth - colGap * (count - 1)) / count;
        return Wrap(
          spacing: colGap,
          runSpacing: rGap,
          children: [
            for (final child in children)
              SizedBox(width: width - (count > 1 ? .01 : 0), child: child),
          ],
        );
      },
    );
  }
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

    final dense = t.compact || t.mobile;
    if (!inline) {
      return CheckboxListTile(
        contentPadding: EdgeInsets.zero,
        dense: dense,
        visualDensity: dense ? VisualDensity.compact : VisualDensity.standard,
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
          scale: dense ? 13 / Checkbox.width : 1,
          transformHitTests: false,
          child: Checkbox(
            value: value,
            onChanged: change == null ? null : setValue,
            visualDensity: dense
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
      spacing: inlineGap ?? (dense ? 6 : 0),
      children: labelFirst ? children.reversed.toList() : children,
    );
  }
}

/// The owner decides which items are visible and how a mixed selection toggles.
class AckwrapTableCheckbox extends StatelessWidget {
  const AckwrapTableCheckbox({
    super.key,
    required this.label,
    required this.value,
    this.onChanged,
    this.caption = false,
    this.large = false,
    this.density = AckwrapCheckboxDensity.table,
  });

  final String label;
  final bool? value;
  final ValueChanged<bool?>? onChanged;
  final bool caption, large;
  final AckwrapCheckboxDensity density;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final native = density == AckwrapCheckboxDensity.native;
    final tight = density == AckwrapCheckboxDensity.compact;
    final control = Checkbox(
      value: value,
      tristate: true,
      onChanged: onChanged,
      semanticLabel: label,
      visualDensity: native ? null : VisualDensity.compact,
      materialTapTargetSize: tight ? t.tapTargets : null,
      shape: tight
          ? RoundedRectangleBorder(borderRadius: BorderRadius.circular(3))
          : null,
    );
    final box = native
        ? control
        : SizedBox.square(
            dimension: t.controlHeight(large ? 18 : 16),
            child: Transform.scale(
              scale: t.compact && !large ? 13 / Checkbox.width : 1,
              transformHitTests: false,
              child: control,
            ),
          );
    if (!caption) return box;
    final row = Row(
      spacing: 6,
      children: [
        box,
        Flexible(
          child: ExcludeSemantics(
            child: GestureDetector(
              onTap: onChanged == null
                  ? null
                  : () => onChanged!(!(value ?? false)),
              child: Text(label, style: Theme.of(context).textTheme.bodySmall),
            ),
          ),
        ),
      ],
    );
    return tight ? SizedBox(height: t.controlHeight(16), child: row) : row;
  }
}

enum AckwrapCheckboxDensity { native, table, compact }

Widget ackwrapSwitch(
  BuildContext context, {
  Key? key,
  Widget? title,
  required bool value,
  required ValueChanged<bool>? onChanged,
}) {
  final t = AckwrapTokens.of(context);
  final control = Transform.scale(
    scale: t.compact ? .76 : 1,
    alignment: title == null
        ? Alignment.center
        : AlignmentDirectional.centerEnd.resolve(Directionality.of(context)),
    transformHitTests: false,
    child: Switch(
      key: title == null ? key : null,
      value: value,
      onChanged: onChanged,
      materialTapTargetSize: t.tapTargets,
      activeTrackColor: t.buttonPrimary,
      activeThumbColor: t.buttonText,
      inactiveTrackColor: t.border,
      inactiveThumbColor: t.secondary,
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
    ),
  );
  if (title == null) return control;
  return MergeSemantics(
    key: key,
    child: ListTile(
      contentPadding: EdgeInsets.zero,
      title: title,
      trailing: control,
      enabled: onChanged != null,
      onTap: onChanged == null ? null : () => onChanged(!value),
    ),
  );
}
