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
    this.size = AckwrapDialogSize.medium,
    this.closable = true,
    this.panelKey,
  });

  final Widget title, content;
  final List<Widget> actions;
  final AckwrapDialogSize size;
  final bool closable;
  final Key? panelKey;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final t = AckwrapTokens.of(context);
    final headHeight = t.controlHeight(32);
    const padding = EdgeInsets.symmetric(
      horizontal: AckwrapTokens.dialogHorizontalPadding,
      vertical: AckwrapTokens.dialogVerticalPadding,
    );
    return Dialog(
      constraints: BoxConstraints(maxWidth: size.width),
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
        width: size.width,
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
                      if (closable)
                        IconButton(
                          tooltip: '关闭',
                          onPressed: () => Navigator.of(context).maybePop(),
                          style: IconButton.styleFrom(
                            minimumSize: Size.square(headHeight),
                            padding: EdgeInsets.zero,
                            tapTargetSize: t.tapTargets,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(6),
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
                child: SingleChildScrollView(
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
