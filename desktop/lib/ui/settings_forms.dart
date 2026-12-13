part of 'settings_page.dart';

class _SettingsCard extends StatelessWidget {
  const _SettingsCard({super.key, required this.child, this.gradient});
  final Widget child;
  final Gradient? gradient;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final padding = EdgeInsets.all(
      SystemVpnScope.maybeOf(context) != null ? 12 : 20,
    );
    if (t.glass) {
      return AckwrapCard(
        child: Padding(padding: padding, child: child),
      );
    }
    return Container(
      decoration: BoxDecoration(
        color: t.card,
        gradient: gradient,
        border: Border.all(color: t.cardBorder),
        borderRadius: BorderRadius.circular(t.radiusCard),
        boxShadow: t.cardShadows,
      ),
      padding: padding,
      child: child,
    );
  }
}

class _SettingsHeading extends StatelessWidget {
  const _SettingsHeading({
    required this.title,
    required this.icon,
    this.tag,
    this.action,
  });

  final String title;
  final IconData icon;
  final Widget? tag, action;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final heading = Row(
      spacing: 8,
      children: [
        Icon(icon, size: 18, color: t.accent),
        Flexible(
          child: Semantics(
            header: true,
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(text: title),
                  if (tag != null) ...[
                    const TextSpan(text: ' '),
                    WidgetSpan(
                      alignment: PlaceholderAlignment.middle,
                      child: tag!,
                    ),
                  ],
                ],
              ),
              style: const TextStyle(
                fontSize: 13,
                height: 20 / 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
      ],
    );
    final trailing = action;
    if (trailing == null) return heading;
    return LayoutBuilder(
      builder: (context, constraints) => Row(
        spacing: 12,
        children: [
          Expanded(child: heading),
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: constraints.maxWidth / 2),
            child: trailing,
          ),
        ],
      ),
    );
  }
}

/// Settings pairs allocate each column first, then stretch to the larger card.
/// This keeps responsive children measurable (unlike intrinsic sizing) and
/// subscribes to both sizes even when a card is already stretched.
class _SettingsPair extends MultiChildRenderObjectWidget {
  _SettingsPair({
    required Widget first,
    required Widget second,
    this.stretchSecond = true,
  }) : super(children: [first, second]);

  final bool stretchSecond;

  @override
  _SettingsPairLayout createRenderObject(BuildContext context) =>
      _SettingsPairLayout(stretchSecond, Directionality.of(context));

  @override
  void updateRenderObject(
    BuildContext context,
    _SettingsPairLayout renderObject,
  ) => renderObject.update(stretchSecond, Directionality.of(context));
}

class _SettingsPairParentData extends ContainerBoxParentData<RenderBox> {}

class _SettingsPairLayout extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _SettingsPairParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _SettingsPairParentData> {
  _SettingsPairLayout(this._stretchSecond, this._direction);

  bool _stretchSecond;
  TextDirection _direction;

  void update(bool stretchSecond, TextDirection direction) {
    if (_stretchSecond == stretchSecond && _direction == direction) return;
    _stretchSecond = stretchSecond;
    _direction = direction;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _SettingsPairParentData) {
      child.parentData = _SettingsPairParentData();
    }
  }

  @override
  void performLayout() {
    const gap = 16.0;
    final first = firstChild!;
    final second = lastChild!;
    final width = (constraints.maxWidth - gap) / 2;
    final natural = BoxConstraints.tightFor(width: width);
    first.layout(natural, parentUsesSize: true);
    second.layout(natural, parentUsesSize: true);
    final height = math.max(first.size.height, second.size.height);
    // Do not make height tight: the child must still invalidate this row when
    // its natural height changes (for example when NTP fields are hidden).
    final stretched = natural.copyWith(maxHeight: height);
    if (first.size.height < height) {
      first.layout(stretched, parentUsesSize: true);
    }
    if (_stretchSecond && second.size.height < height) {
      second.layout(stretched, parentUsesSize: true);
    }
    final next = Offset(width + gap, 0);
    final ltr = _direction == TextDirection.ltr;
    (first.parentData! as _SettingsPairParentData).offset = ltr
        ? Offset.zero
        : next;
    (second.parentData! as _SettingsPairParentData).offset = ltr
        ? next
        : Offset.zero;
    size = constraints.constrain(Size(constraints.maxWidth, height));
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}

TextStyle _settingCaption(BuildContext context, {Color? color}) =>
    Theme.of(context).textTheme.bodySmall!.copyWith(
      height: 4 / 3,
      letterSpacing: 0,
      color: color ?? AckwrapTokens.of(context).secondary,
    );

TextStyle _settingLabel(BuildContext context, {bool large = false}) =>
    _settingCaption(
      context,
      color: AckwrapTokens.of(context).text,
    ).copyWith(fontSize: large ? 14 : 12, height: large ? 20 / 14 : 4 / 3);

class _SettingsLink extends StatelessWidget {
  const _SettingsLink(this.label, {required this.onPressed});
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final style = _settingCaption(context, color: t.accent);
    return Semantics(
      link: true,
      child: TextButton(
        style: ackwrapButtonStyle(context, variant: AckwrapButtonVariant.ghost)
            .copyWith(
              minimumSize: WidgetStatePropertyAll(Size(0, t.controlHeight(16))),
              padding: const WidgetStatePropertyAll(EdgeInsets.zero),
              foregroundColor: WidgetStatePropertyAll(
                onPressed == null ? t.disabled : t.accent,
              ),
              textStyle: WidgetStatePropertyAll(
                style.copyWith(decoration: TextDecoration.underline),
              ),
            ),
        onPressed: onPressed,
        child: Text(label),
      ),
    );
  }
}

class _SettingsInfo extends StatelessWidget {
  const _SettingsInfo(this.message, {this.accent = false});
  final String message;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Color.alphaBlend(t.accentWash, t.card),
        borderRadius: BorderRadius.circular(t.radiusMedium),
      ),
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Text(
          message,
          style: _settingCaption(context, color: accent ? t.accent : null),
        ),
      ),
    );
  }
}

class _SettingsField extends StatefulWidget {
  const _SettingsField({
    super.key,
    required this.label,
    required this.controller,
    required this.enabled,
    this.largeLabel = false,
    this.numeric = false,
    this.maxLength,
    this.hint,
    this.validator,
    this.lines = 1,
    this.labelStyle,
  });

  final String label;
  final TextEditingController controller;
  final bool enabled, largeLabel, numeric;
  final String? hint;
  final int? maxLength;
  final int lines;
  final FormFieldValidator<String>? validator;
  final TextStyle? labelStyle;

  @override
  State<_SettingsField> createState() => _SettingsFieldState();
}

class _SettingsFieldState extends State<_SettingsField> {
  final _focus = FocusNode();

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AckwrapField(
    label: widget.label,
    labelStyle:
        widget.labelStyle ?? _settingLabel(context, large: widget.largeLabel),
    child: TextFormField(
      controller: widget.controller,
      focusNode: _focus,
      enabled: widget.enabled,
      maxLines: widget.lines,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      keyboardType: widget.numeric ? TextInputType.number : null,
      inputFormatters: [
        if (widget.numeric) FilteringTextInputFormatter.digitsOnly,
        if (widget.maxLength case final limit?)
          LengthLimitingTextInputFormatter(limit),
      ],
      textInputAction: widget.lines == 1
          ? TextInputAction.next
          : TextInputAction.newline,
      decoration: InputDecoration(hintText: widget.hint, errorMaxLines: 2),
      validator: widget.validator,
    ),
  );
}

class _SettingsProblem implements Exception {
  const _SettingsProblem(this.describe);
  final String Function() describe;
}

abstract class _SettingsPane<T> extends StatefulWidget {
  const _SettingsPane({super.key, required this.api, required this.revision});
  final DesktopSettingsApi? api;
  final int revision;
}

mixin _SettingsState<T, W extends _SettingsPane<T>> on State<W> {
  T? _saved;
  String Function()? _error;
  bool _loading = false;
  bool _saving = false;
  int _readRevision = 0;
  final _dialogs = SourceDialogScope();

  Future<T> read(DesktopSettingsApi api);
  void populate(T value) {}

  bool get _canEdit =>
      widget.api != null && _saved != null && !_loading && !_saving;
  bool _owns(DesktopSettingsApi api) => mounted && identical(api, widget.api);

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(W oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.api, oldWidget.api)) {
      _dialogs.dispose();
      _saving = false;
      _saved = null;
      unawaited(_load());
    } else if (widget.revision != oldWidget.revision &&
        !_saving &&
        !_dialogs.isOpen) {
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    _dialogs.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final api = widget.api;
    final revision = ++_readRevision;
    setState(() {
      _loading = api != null;
      _error = null;
    });
    if (api == null) return;
    try {
      final next = await read(api);
      if (!_owns(api) || _readRevision != revision) return;
      setState(() {
        _saved = next;
        populate(next);
        _loading = false;
      });
    } catch (_) {
      if (!_owns(api) || _readRevision != revision) return;
      setState(() {
        _saved = null;
        _loading = false;
        _error = () => strings.canNotReadThisSettingTry;
      });
    }
  }

  /// The connection owns both the submitted mutation and its readback.
  /// A successful write with a failed readback must not be retried blindly.
  Future<void> _commit(
    Future<void> Function(DesktopSettingsApi api) write, {
    required String Function() success,
    bool Function(T value)? verified,
  }) async {
    final api = widget.api;
    if (!_canEdit || api == null) {
      throw _SettingsProblem(
        () => strings.settingsOrConnectionsHaveBeenChanged,
      );
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      try {
        await write(api);
      } catch (_) {
        throw _SettingsProblem(() => strings.couldNotSaveCheckSettingsOr);
      }
      if (!_owns(api)) return;
      T? current;
      try {
        current = await read(api);
      } catch (_) {
        // The mutation already returned success; a read failure is separate.
      }
      if (!_owns(api)) return;
      final confirmed = current != null && (verified?.call(current) ?? true);
      setState(() {
        _saved = current;
        if (current != null) populate(current);
        if (!confirmed) {
          _error = () => strings.submittedButFailedToVerifyStorage;
        }
      });
      if (mounted && confirmed) {
        AckwrapToastHost.show(
          context,
          success(),
          kind: AckwrapToastKind.success,
        );
      }
    } finally {
      if (_owns(api)) setState(() => _saving = false);
    }
  }

  Future<void> _commitInline(
    Future<void> Function(DesktopSettingsApi api) write, {
    required String Function() success,
    bool Function(T value)? verified,
  }) async {
    final api = widget.api;
    try {
      await _commit(write, success: success, verified: verified);
    } on _SettingsProblem catch (problem) {
      if (api != null && _owns(api)) setState(() => _error = problem.describe);
    }
  }

  Widget? get _notice {
    if (widget.api == null) return Text(strings.connectToServerServiceManaged);
    if (_loading && _saved == null) {
      return LinearProgressIndicator(semanticsLabel: strings.readingSettings);
    }
    if (_error case final error?) {
      return AckwrapNotice(
        message: error(),
        isError: true,
        actionLabel: _saved == null ? strings.reread : null,
        onAction: _saved == null ? _load : null,
      );
    }
    return null;
  }

  Future<bool> _confirm(
    String title,
    String message,
    String action, {
    bool danger = false,
  }) async {
    final api = widget.api;
    final result = await _dialogs.show<bool>(
      context,
      (context) => AckwrapDialog(
        size: AckwrapDialogSize.small,
        focusClose: true,
        title: Text(title),
        content: Text(message, style: _settingCaption(context)),
        actions: [
          AckwrapActionButton(
            label: strings.cancel,
            onPressed: () => Navigator.of(context).pop(false),
          ),
          AckwrapActionButton(
            label: action,
            variant: danger
                ? AckwrapButtonVariant.danger
                : AckwrapButtonVariant.primary,
            onPressed: () => Navigator.of(context).pop(true),
          ),
        ],
      ),
      dismissible: true,
    );
    return result == true && api != null && _owns(api) && _canEdit;
  }
}

class _SettingsEditorDialog extends StatefulWidget {
  const _SettingsEditorDialog({
    required this.title,
    required this.body,
    required this.onSave,
    this.size = AckwrapDialogSize.medium,
  });

  final String title;
  final AckwrapDialogSize size;
  final Widget Function(BuildContext context, bool enabled) body;
  final Future<void> Function() onSave;

  @override
  State<_SettingsEditorDialog> createState() => _SettingsEditorDialogState();
}

class _SettingsEditorDialogState extends State<_SettingsEditorDialog> {
  final _form = GlobalKey<FormState>();
  var _busy = false;
  String Function()? _error;

  Future<void> _save() async {
    if (_busy || !_validateSettings(_form)) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.onSave();
      if (mounted) Navigator.of(context).pop();
    } on _SettingsProblem catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.describe;
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: AckwrapDialog(
      panelKey: const ValueKey('settings-editor-dialog'),
      size: widget.size,
      title: Text(widget.title),
      focusClose: true,
      closable: !_busy,
      content: Form(
        key: _form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 16,
          children: [
            widget.body(context, !_busy),
            if (_error case final error?)
              AckwrapNotice(message: error(), isError: true),
          ],
        ),
      ),
      actions: [
        AckwrapActionButton(
          label: strings.cancel,
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
        ),
        AckwrapActionButton(
          label: _busy ? strings.saving : strings.save,
          onPressed: _busy ? null : _save,
        ),
      ],
    ),
  );
}

bool _validateSettings(GlobalKey<FormState> form) {
  final invalid = form.currentState?.validateGranularly();
  if (invalid == null) return false;
  if (invalid.isEmpty) return true;
  final field = invalid.first.context;
  field.findAncestorStateOfType<_SettingsFieldState>()?._focus.requestFocus();
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (field.mounted) {
      unawaited(Scrollable.ensureVisible(field, alignment: .3));
    }
  });
  return false;
}
