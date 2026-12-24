part of 'field.dart';

/// A form select whose menu opens below the field, regardless of the value.
class AckwrapSelect<T> extends StatelessWidget {
  const AckwrapSelect({
    super.key,
    this.fieldKey,
    this.label,
    this.showLabel = true,
    this.helperText,
    this.hint,
    this.validator,
    this.disabledForeground,
    this.contentPadding,
    this.controlled = false,
    required this.value,
    required this.items,
    required this.onChanged,
  });

  final Key? fieldKey;
  final String? label, helperText, hint;
  final bool showLabel;
  final T? value;
  final List<DropdownMenuItem<T>> items;
  final ValueChanged<T?>? onChanged;
  final FormFieldValidator<T>? validator;
  final Color? disabledForeground;
  final EdgeInsetsGeometry? contentPadding;

  /// When a selection requires confirmation, keep showing [value] until the
  /// parent supplies the accepted value.
  final bool controlled;

  @override
  Widget build(BuildContext context) {
    final field = _SelectFormField<T>(
      key: fieldKey,
      initialValue: value,
      enabled: onChanged != null && items.isNotEmpty,
      onChanged: onChanged,
      validator: validator,
      builder: (field) => _SelectTrigger<T>(select: this, field: field),
    );
    return label == null
        ? field
        : AckwrapField(label: label!, showLabel: showLabel, child: field);
  }
}

class _SelectFormField<T> extends FormField<T> {
  const _SelectFormField({
    super.key,
    super.initialValue,
    super.enabled,
    super.validator,
    required this.onChanged,
    required super.builder,
  });

  final ValueChanged<T?>? onChanged;

  @override
  FormFieldState<T> createState() => _SelectFormFieldState<T>();
}

class _SelectFormFieldState<T> extends FormFieldState<T> {
  _SelectFormField<T> get _select => widget as _SelectFormField<T>;

  @override
  void didChange(T? value) {
    super.didChange(value);
    _select.onChanged?.call(value);
  }

  @override
  void didUpdateWidget(FormField<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialValue != widget.initialValue) {
      setValue(widget.initialValue);
    }
  }

  @override
  void reset() {
    super.reset();
    _select.onChanged?.call(value);
  }
}

typedef _MenuRoom = ({double width, double height, double offset});

class _SelectTrigger<T> extends StatefulWidget {
  const _SelectTrigger({required this.select, required this.field});

  final AckwrapSelect<T> select;
  final FormFieldState<T> field;

  @override
  State<_SelectTrigger<T>> createState() => _SelectTriggerState<T>();
}

class _SelectTriggerState<T> extends State<_SelectTrigger<T>> {
  static const _gap = 4.0;
  static const _screenMargin = 8.0;
  final _menu = MenuController();
  final _focus = FocusNode(debugLabel: 'AckwrapSelect');
  final _anchor = GlobalKey();
  final _content = GlobalKey();
  _MenuRoom? _room;
  bool _opening = false;

  bool get _enabled => widget.field.widget.enabled;

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  _MenuRoom? _measure() {
    final anchor = _anchor.currentContext?.findRenderObject();
    final content = _content.currentContext;
    final overlay = Overlay.of(context, rootOverlay: true);
    final space = overlay.context.findRenderObject();
    final border = content == null ? null : InputDecorator.containerOf(content);
    if (anchor is! RenderBox || space is! RenderBox || border == null) {
      return null;
    }
    final fieldBottom = border
        .localToGlobal(Offset(0, border.size.height), ancestor: space)
        .dy;
    final anchorBottom = anchor
        .localToGlobal(Offset(0, anchor.size.height), ancestor: space)
        .dy;
    final media = MediaQuery.of(overlay.context);
    final bottom =
        space.size.height - media.padding.bottom - media.viewInsets.bottom;
    return (
      width: border.size.width,
      height: bottom - fieldBottom - _gap - _screenMargin,
      offset: fieldBottom - anchorBottom + _gap,
    );
  }

  Future<void> _toggle() async {
    if (!_enabled || _opening) return;
    if (_menu.isOpen) {
      _menu.close();
      return;
    }
    _focus.requestFocus();
    var room = _measure();
    if (room == null) return;
    final anchor = _anchor.currentContext!;
    final tokens = AckwrapTokens.of(context);
    final minItemHeight = tokens.mobile ? 36.0 : tokens.controlHeight(40);
    if (room.height < minItemHeight + 8 && Scrollable.maybeOf(anchor) != null) {
      _opening = true;
      try {
        await Scrollable.ensureVisible(anchor, alignment: .2);
        await WidgetsBinding.instance.endOfFrame;
      } finally {
        _opening = false;
      }
      if (!mounted || !_enabled) return;
      room = _measure();
    }
    if (room == null || room.height <= 0) return;
    setState(() => _room = room);
    _menu.open();
  }

  void _focusChanged(bool _) => _menuChanged();

  void _menuChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context);
    final select = widget.select;
    final field = widget.field;
    final enabled = _enabled;
    final selected = select.items.indexWhere(
      (item) => item.value == field.value,
    );
    final focusIndex = selected >= 0 && select.items[selected].enabled
        ? selected
        : select.items.indexWhere((item) => item.enabled);
    final disabledColor = select.disabledForeground ?? t.disabled;
    final style = (theme.textTheme.bodySmall ?? const TextStyle()).copyWith(
      fontSize: t.compact || t.mobile ? 12 : 14,
      color: enabled ? t.text : disabledColor,
    );
    final border = t.dark
        ? t.fieldBorder.copyWith(borderSide: BorderSide.none)
        : t.fieldBorder;
    final room = _room;
    return MenuAnchor(
      controller: _menu,
      childFocusNode: _focus,
      useRootOverlay: true,
      consumeOutsideTap: true,
      crossAxisUnconstrained: false,
      alignmentOffset: Offset(0, room?.offset ?? _gap),
      reservedPadding: const EdgeInsets.all(_screenMargin),
      style: MenuStyle(
        alignment: AlignmentDirectional.bottomStart,
        // Pin only the width. A fixed infinite height resolves to the full
        // available height when Flutter applies the maximum constraints.
        minimumSize: WidgetStatePropertyAll(Size(room?.width ?? 0, 0)),
        maximumSize: room == null
            ? null
            : WidgetStatePropertyAll(Size(room.width, room.height)),
        visualDensity: VisualDensity.standard,
        padding: WidgetStatePropertyAll(
          EdgeInsets.symmetric(
            vertical: room == null || room.height >= 48 ? 4 : 0,
          ),
        ),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(t.radiusSmall),
          ),
        ),
        side: WidgetStatePropertyAll(BorderSide(color: t.border)),
        backgroundColor: WidgetStatePropertyAll(t.elevated),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        elevation: const WidgetStatePropertyAll(8),
      ),
      onOpen: _menuChanged,
      onClose: _menuChanged,
      menuChildren: [
        for (final (index, item) in select.items.indexed)
          Semantics(
            selected: index == selected,
            child: MenuItemButton(
              autofocus: index == focusIndex,
              style: ButtonStyle(
                minimumSize: WidgetStatePropertyAll(
                  Size(0, t.mobile ? 36 : t.controlHeight(40)),
                ),
                tapTargetSize: t.tapTargets,
                padding: const WidgetStatePropertyAll(
                  EdgeInsets.symmetric(horizontal: 10),
                ),
                textStyle: WidgetStatePropertyAll(style),
                foregroundColor: WidgetStatePropertyAll(
                  item.enabled ? t.text : disabledColor,
                ),
                backgroundColor: index == selected
                    ? WidgetStatePropertyAll(t.sidebarHover)
                    : null,
              ),
              onPressed: enabled && item.enabled
                  ? () {
                      item.onTap?.call();
                      if (select.controlled) {
                        select.onChanged!(item.value);
                      } else {
                        field.didChange(item.value);
                      }
                    }
                  : null,
              child: item.child,
            ),
          ),
      ],
      child: FocusableActionDetector(
        key: _anchor,
        enabled: enabled,
        focusNode: _focus,
        mouseCursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
        onFocusChange: _focusChanged,
        shortcuts: const {
          SingleActivator(LogicalKeyboardKey.arrowDown): ActivateIntent(),
        },
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              _toggle();
              return null;
            },
          ),
        },
        child: Semantics(
          button: true,
          enabled: enabled,
          expanded: _menu.isOpen,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: enabled ? _toggle : null,
            child: InputDecorator(
              baseStyle: style,
              isFocused: enabled && (_focus.hasFocus || _menu.isOpen),
              isEmpty: selected < 0,
              decoration: InputDecoration(
                isDense: true,
                enabled: enabled,
                constraints: BoxConstraints(minHeight: t.fieldHeight),
                contentPadding:
                    (select.contentPadding ??
                            const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 5,
                            ))
                        .add(
                          EdgeInsets.symmetric(
                            vertical: t.extraVerticalPadding,
                          ),
                        ),
                border: border,
                enabledBorder: border,
                disabledBorder: border,
                focusedBorder: t.fieldBorder.copyWith(
                  borderSide: BorderSide(color: t.accent),
                ),
                helperText: select.helperText,
                helperMaxLines: 2,
                errorText: field.errorText,
                errorMaxLines: 2,
              ),
              child: Row(
                key: _content,
                spacing: 8,
                children: [
                  Expanded(
                    child: DefaultTextStyle(
                      style: style,
                      overflow: TextOverflow.ellipsis,
                      maxLines: 1,
                      child: selected < 0
                          ? Text(select.hint ?? '')
                          : select.items[selected].child,
                    ),
                  ),
                  Icon(
                    Icons.keyboard_arrow_down_rounded,
                    size: 16,
                    color: enabled ? t.text : disabledColor,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
