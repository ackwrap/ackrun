part of 'workspace_runtime_bar.dart';

class _WorkspaceSky extends StatelessWidget {
  const _WorkspaceSky({required this.coreRunning, required this.coreStopped});

  final bool coreRunning, coreStopped;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 48,
    child: Center(
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          spacing: 8,
          children: [
            DesktopMotionCue(
              trigger: Theme.of(context).brightness,
              builder: DesktopMotion.fade,
              child: const AckwrapCreamSticker(CreamSticker.sky, width: 206),
            ),
            DesktopMotionCue(
              key: const ValueKey('workspace-cat-wake'),
              trigger: coreRunning ? true : null,
              builder: (_, phase, child) => Transform.translate(
                offset: Offset(0, -2 * math.sin(math.pi * phase)),
                child: child,
              ),
              child: DesktopMotionLoop(
                active: coreStopped,
                duration: const Duration(milliseconds: 3800),
                builder: (_, phase, child) => Transform.translate(
                  key: const ValueKey('workspace-cat-breath'),
                  offset: Offset(0, -.7 * (1 - math.cos(2 * math.pi * phase))),
                  child: child,
                ),
                child: SizedBox(
                  width: 106,
                  height: 40,
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    child: coreRunning
                        ? Image.asset(
                            'assets/dashboard/awake-cat.webp',
                            package: SystemVpnScope.maybeOf(context) == null
                                ? null
                                : 'ackwrap_desktop',
                            key: const ValueKey('workspace-awake-cat'),
                            width: 106,
                            height: 40,
                            excludeFromSemantics: true,
                          )
                        : const AckwrapCreamSticker(
                            CreamSticker.sleepingCat,
                            width: 106,
                          ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
