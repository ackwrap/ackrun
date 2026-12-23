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
