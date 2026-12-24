import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../ackwrap_api.dart' show ApiException;
import 'workspace_page_insets.dart';
import '../l10n/desktop_language.dart';

String advancedToolError(Object? error) => switch (error) {
  ApiException(:final message) => message,
  _ => strings.operationNotCompleteRefreshAndTry,
};

class AdvancedToolScroll extends StatelessWidget {
  const AdvancedToolScroll({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding:
        WorkspacePageInsets.maybeOf(context) ??
        WorkspacePageInsets.forWidth(MediaQuery.sizeOf(context).width),
    child: Column(
      spacing: switch (AckwrapTokens.of(context).density) {
        AckwrapDensity.standard => 16,
        AckwrapDensity.comfortable => 20,
        _ => 13,
      },
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    ),
  );
}

/// Preserve reading order and let long titles and actions wrap naturally.
/// Use the available card width, not the physical monitor resolution.
class AdvancedToolGrid extends StatelessWidget {
  const AdvancedToolGrid({
    super.key,
    required this.children,
    this.spacing = 12,
  });

  final List<Widget> children;
  final double spacing;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final wide =
          children.length > 1 &&
          box.maxWidth >= MediaQuery.textScalerOf(context).scale(1680);
      return Column(
        spacing: spacing,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: !wide
            ? children
            : [
                for (var i = 0; i < children.length; i += 2)
                  Table(
                    columnWidths: {1: FixedColumnWidth(spacing)},
                    defaultVerticalAlignment:
                        TableCellVerticalAlignment.intrinsicHeight,
                    children: [
                      TableRow(
                        children: [
                          children[i],
                          const SizedBox.shrink(),
                          if (i + 1 < children.length)
                            children[i + 1]
                          else
                            const SizedBox.shrink(),
                        ],
                      ),
                    ],
                  ),
              ],
      );
    },
  );
}

class AdvancedToolSection extends StatelessWidget {
  const AdvancedToolSection({
    super.key,
    required this.title,
    required this.description,
    required this.actions,
    required this.child,
  });

  final String title, description;
  final List<Widget> actions;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            OverflowBar(
              alignment: MainAxisAlignment.spaceBetween,
              overflowAlignment: OverflowBarAlignment.start,
              spacing: 12,
              overflowSpacing: 8,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 4,
                  children: [
                    Text(title, style: theme.textTheme.titleSmall),
                    Text(description, style: theme.textTheme.bodySmall),
                  ],
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: actions,
                ),
              ],
            ),
            const Divider(height: 1),
            child,
          ],
        ),
      ),
    );
  }
}

/// A form stays open on rejection and closes only after the server acknowledges
/// the write. The surrounding page owns the resulting list refresh.
class AdvancedEditDialog<T> extends StatefulWidget {
  const AdvancedEditDialog({
    super.key,
    required this.title,
    required this.content,
    required this.submit,
    required this.active,
    this.validate,
    this.label,
    this.canSubmit = true,
    this.variant = AckwrapButtonVariant.primary,
    this.size = AckwrapDialogSize.medium,
    this.actionSize = AckwrapButtonSize.action,
  });

  final String title;
  final String? label;
  final Widget Function(bool saving) content;
  final Future<T> Function() submit;
  final bool Function() active;
  final bool Function()? validate;
  final bool canSubmit;
  final AckwrapButtonVariant variant;
  final AckwrapDialogSize size;
  final AckwrapButtonSize actionSize;

  @override
  State<AdvancedEditDialog<T>> createState() => _AdvancedEditDialogState<T>();
}

class _AdvancedEditDialogState<T> extends State<AdvancedEditDialog<T>> {
  bool _saving = false;
  String? _error;

  Future<void> _submit() async {
    if (_saving || !widget.canSubmit || !widget.active()) return;
    if (widget.validate?.call() == false) {
      setState(() => _error = null);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final result = await widget.submit();
      if (mounted &&
          widget.active() &&
          ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context, result);
      }
    } catch (error) {
      if (!mounted || !widget.active()) return;
      setState(() {
        _error = advancedToolError(error);
        _saving = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) => PopScope<T>(
    canPop: !_saving,
    child: AckwrapDialog(
      size: widget.size,
      title: Text(widget.title),
      closable: !_saving,
      content: Column(
        spacing: 12,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_error case final error?)
            AckwrapNotice(message: error, isError: true),
          widget.content(_saving),
        ],
      ),
      actions: [
        AckwrapActionButton(
          size: widget.actionSize,
          label: strings.cancel,
          onPressed: _saving ? null : () => Navigator.pop(context),
        ),
        AckwrapActionButton(
          size: widget.actionSize,
          label: _saving ? strings.working : (widget.label ?? strings.save),
          variant: widget.variant,
          onPressed: _saving || !widget.canSubmit ? null : _submit,
        ),
      ],
    ),
  );
}

Widget advancedTextField(
  String label,
  TextEditingController controller, {
  Key? key,
  required bool enabled,
  String? hint,
  bool secret = false,
  int lines = 1,
  TextInputType? keyboardType,
}) => AckwrapField(
  label: label,
  child: TextField(
    key: key ?? ValueKey('advanced-field-$label'),
    controller: controller,
    enabled: enabled,
    obscureText: secret,
    autocorrect: false,
    enableSuggestions: false,
    enableIMEPersonalizedLearning: !secret,
    maxLines: lines,
    keyboardType: keyboardType,
    decoration: InputDecoration(hintText: hint),
  ),
);
