import 'dart:math' as math;

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';

import 'desktop_motion.dart';

class DesktopRefreshAction extends StatelessWidget {
  const DesktopRefreshAction({
    super.key,
    required this.label,
    required this.busy,
    required this.onPressed,
    this.width,
    this.variant = AckwrapButtonVariant.ghost,
  });

  final String label;
  final bool busy;
  final VoidCallback? onPressed;
  final double? width;
  final AckwrapButtonVariant variant;

  @override
  Widget build(BuildContext context) => AckwrapIconAction(
    label: label,
    icon: Icons.refresh_rounded,
    size: AckwrapButtonSize.small,
    variant: variant,
    width: width,
    onPressed: busy ? null : onPressed,
    iconBuilder: (icon) => DesktopMotionLoop(
      active: busy,
      duration: const Duration(milliseconds: 1100),
      builder: (_, phase, child) =>
          Transform.rotate(angle: phase * 2 * math.pi, child: child),
      child: icon,
    ),
  );
}
