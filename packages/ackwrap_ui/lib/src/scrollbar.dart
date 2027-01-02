import 'package:material_ui/material_ui.dart';

import 'tokens.dart';

/// The WebUI's visible scroll thumb, without a second platform scrollbar.
class AckwrapScrollbar extends StatelessWidget {
  const AckwrapScrollbar({
    super.key,
    required this.controller,
    required this.child,
    this.axis = Axis.vertical,
    this.thumbColor,
  });

  final ScrollController controller;
  final Axis axis;
  final Color? thumbColor;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    return RawScrollbar(
      controller: controller,
      thumbVisibility: true,
      thumbColor:
          thumbColor ?? t.tertiary.withValues(alpha: t.dark ? .65 : .75),
      radius: const Radius.circular(999),
      thickness: 9,
      crossAxisMargin: 3,
      mainAxisMargin: 4,
      notificationPredicate: (n) => n.depth == 0 && n.metrics.axis == axis,
      child: ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
        child: child,
      ),
    );
  }
}

/// Vertical previews wrap. Horizontal previews reserve a gutter only on overflow.
class AckwrapCodeBlock extends StatelessWidget {
  const AckwrapCodeBlock({
    super.key,
    required this.code,
    required this.style,
    this.selectable = false,
  }) : horizontalController = null,
       textKey = null;

  const AckwrapCodeBlock.horizontal({
    super.key,
    required this.code,
    required this.style,
    required ScrollController controller,
    this.textKey,
  }) : horizontalController = controller,
       selectable = false;

  final String code;
  final TextStyle? style;
  final ScrollController? horizontalController;
  final Key? textKey;
  final bool selectable;

  @override
  Widget build(BuildContext context) {
    final controller = horizontalController;
    if (controller == null) {
      return SingleChildScrollView(
        primary: false,
        padding: const EdgeInsets.all(16),
        child: selectable
            ? SelectableText(code, style: style)
            : Text(code, style: style),
      );
    }
    final t = AckwrapTokens.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        const inset = 12.0;
        final measurement = TextPainter(
          text: TextSpan(text: code, style: style),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout();
        final overflow = measurement.width > constraints.maxWidth - 2 * inset;
        measurement.dispose();
        return ClipRRect(
          borderRadius: BorderRadius.circular(t.radiusMedium),
          child: ColoredBox(
            color: t.elevated,
            child: AckwrapScrollbar(
              axis: Axis.horizontal,
              controller: controller,
              thumbColor: t.pageScrollThumb,
              child: SingleChildScrollView(
                controller: controller,
                primary: false,
                scrollDirection: Axis.horizontal,
                padding: EdgeInsets.fromLTRB(
                  inset,
                  inset,
                  inset,
                  overflow ? inset + 15 : inset,
                ),
                child: Text(code, key: textKey, style: style, softWrap: false),
              ),
            ),
          ),
        );
      },
    );
  }
}
