import 'package:flutter/material.dart';

import 'tokens.dart';

enum AckwrapDialogSize {
  small(420),
  medium(520),
  large(760),
  wide(1120);

  const AckwrapDialogSize(this.width);
  final double width;
}

/// Equivalent of the WebUI Modal: only the body scrolls; title and actions stay
/// reachable. The Flutter route still owns Escape, focus trapping and restore.
class AckwrapDialog extends StatelessWidget {
  const AckwrapDialog({
    super.key,
    required this.title,
    required this.content,
    this.actions = const [],
    this.headerActions = const [],
    this.size = AckwrapDialogSize.medium,
    this.width,
    this.closable = true,
    this.focusClose = false,
    this.reserveScrollbarSpace = false,
    this.panelKey,
  });

  final Widget title, content;
  final List<Widget> actions;
  final List<Widget> headerActions;
  final AckwrapDialogSize size;
  final double? width;
  final bool closable;

  /// Give the close control initial focus when this matches the workflow.
  final bool focusClose;

  /// Reserve a Windows-style scrollbar gutter when the form is taller than
  /// its viewport.
  final bool reserveScrollbarSpace;
  final Key? panelKey;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final t = AckwrapTokens.of(context);
    final headHeight = t.controlHeight(32);
    final maxWidth = width ?? size.width;
    const padding = EdgeInsets.symmetric(
      horizontal: AckwrapTokens.dialogHorizontalPadding,
      vertical: AckwrapTokens.dialogVerticalPadding,
    );
    return Dialog(
      constraints: BoxConstraints(maxWidth: maxWidth),
      insetPadding: const EdgeInsets.all(AckwrapTokens.dialogInset),
      elevation: 16,
      shadowColor: Colors.black.withValues(alpha: t.dark ? .54 : .25),
      // Define the shape here as well as in the app's theme, so individually
      // mounted dialogs keep the same geometry.
      backgroundColor: t.elevated,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(t.radiusDialog),
        side: BorderSide(color: t.dark ? t.line : t.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        key: panelKey,
        width: maxWidth,
        child: Padding(
          padding: const EdgeInsets.all(1),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: padding,
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: headHeight),
                  child: Row(
                    spacing: 8,
                    children: [
                      Expanded(
                        child: Semantics(
                          namesRoute: true,
                          header: true,
                          child: DefaultTextStyle(
                            style: theme.textTheme.titleLarge!.copyWith(
                              fontSize: 16,
                              height: 1.5,
                              color: t.text,
                              fontWeight: FontWeight.w600,
                            ),
                            child: title,
                          ),
                        ),
                      ),
                      ...headerActions,
                      if (closable)
                        IconButton(
                          tooltip: MaterialLocalizations.of(
                            context,
                          ).closeButtonTooltip,
                          autofocus: focusClose,
                          onPressed: () => Navigator.of(context).maybePop(),
                          style: ButtonStyle(
                            minimumSize: WidgetStatePropertyAll(
                              Size.square(headHeight),
                            ),
                            padding: const WidgetStatePropertyAll(
                              EdgeInsets.zero,
                            ),
                            tapTargetSize: t.tapTargets,
                            visualDensity: VisualDensity.standard,
                            foregroundColor: WidgetStatePropertyAll(
                              t.secondary,
                            ),
                            shape: WidgetStatePropertyAll(
                              RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(
                                  t.radiusMedium,
                                ),
                              ),
                            ),
                            side: WidgetStateProperty.resolveWith(
                              (states) => states.contains(WidgetState.focused)
                                  ? BorderSide(color: t.accent, width: 2)
                                  : BorderSide.none,
                            ),
                          ),
                          icon: const Icon(Icons.close_rounded, size: 16),
                        ),
                    ],
                  ),
                ),
              ),
              Divider(height: 1, color: t.line),
              Flexible(
                child: reserveScrollbarSpace
                    ? _DialogScrollBody(padding: padding, content: content)
                    : SingleChildScrollView(
                        primary: false,
                        keyboardDismissBehavior:
                            ScrollViewKeyboardDismissBehavior.onDrag,
                        padding: padding,
                        child: content,
                      ),
              ),
              if (actions.isNotEmpty) ...[
                Divider(height: 1, color: t.line),
                Padding(
                  padding: padding,
                  child: OverflowBar(
                    alignment: MainAxisAlignment.end,
                    overflowAlignment: OverflowBarAlignment.end,
                    spacing: 8,
                    overflowSpacing: 6,
                    children: actions,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _DialogScrollBody extends StatefulWidget {
  const _DialogScrollBody({required this.padding, required this.content});

  final EdgeInsets padding;
  final Widget content;

  @override
  State<_DialogScrollBody> createState() => _DialogScrollBodyState();
}

class _DialogScrollBodyState extends State<_DialogScrollBody> {
  final _controller = ScrollController();
  bool _overflowing = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollMetricsNotification>(
        onNotification: (notification) {
          if (notification.depth != 0 ||
              notification.metrics.axis != Axis.vertical) {
            return false;
          }
          final overflowing = notification.metrics.maxScrollExtent > 0;
          if (_overflowing != overflowing) {
            setState(() => _overflowing = overflowing);
          }
          return false;
        },
        child: Scrollbar(
          controller: _controller,
          thumbVisibility: _overflowing,
          child: ScrollConfiguration(
            behavior: ScrollConfiguration.of(
              context,
            ).copyWith(scrollbars: false),
            child: SingleChildScrollView(
              controller: _controller,
              primary: false,
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: widget.padding.add(
                EdgeInsetsDirectional.only(end: _overflowing ? 15 : 0),
              ),
              child: widget.content,
            ),
          ),
        ),
      );
}
