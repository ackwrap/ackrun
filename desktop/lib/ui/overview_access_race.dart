part of 'overview_page.dart';

enum _AccessRaceTone { good, mid, bad, offline }

class _AccessRaceTrack extends StatelessWidget {
  const _AccessRaceTrack({super.key, required this.tone, required this.round});

  final _AccessRaceTone? tone;
  final int? round;

  static const _runnerWidth = 26.0;
  static const _runnerHeight = 22.0;

  @override
  Widget build(BuildContext context) {
    final (duration, strides, lift) = switch (tone) {
      _AccessRaceTone.good => (const Duration(milliseconds: 420), 3, 3.0),
      _AccessRaceTone.mid => (const Duration(milliseconds: 640), 2, 1.5),
      _AccessRaceTone.bad => (const Duration(milliseconds: 940), 2, .5),
      _ => (DesktopMotion.quick, 0, 0.0),
    };
    final racing = strides > 0;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final flip = switch (tone) {
      _AccessRaceTone.mid => !rtl,
      _AccessRaceTone.bad => rtl,
      _ => false,
    };
    final Widget? art = switch (tone) {
      _AccessRaceTone.good => const AckwrapCreamSticker(
        CreamSticker.rabbit,
        width: _runnerWidth,
      ),
      _AccessRaceTone.mid => const AckwrapCreamSticker(
        CreamSticker.squirrel,
        width: _runnerWidth,
      ),
      _AccessRaceTone.bad => Image.asset(
        'assets/dashboard/probe-turtle.webp',
        width: _runnerWidth,
        height: _runnerWidth * 72 / 92,
        fit: BoxFit.contain,
        excludeFromSemantics: true,
      ),
      _AccessRaceTone.offline => const AckwrapCreamSticker(
        CreamSticker.sleepingCat,
        width: _runnerWidth,
      ),
      null => null,
    };

    return IgnorePointer(
      child: SizedBox(
        height: 26,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = math.min(constraints.maxWidth, _runnerWidth);
            final travel = (constraints.maxWidth - width) * (rtl ? -1 : 1);
            return Stack(
              clipBehavior: Clip.none,
              children: [
                if (racing)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 1,
                    height: 1,
                    child: ColoredBox(color: AckwrapTokens.of(context).line),
                  ),
                PositionedDirectional(
                  key: const ValueKey('access-race-runner'),
                  start: 0,
                  bottom: 1,
                  width: width,
                  height: _runnerHeight,
                  child: DesktopMotionCue(
                    trigger: racing ? round : null,
                    duration: duration,
                    child: art == null
                        ? null
                        : FittedBox(
                            alignment: Alignment.bottomCenter,
                            child: flip
                                ? Transform.flip(flipX: true, child: art)
                                : art,
                          ),
                    builder: (context, phase, child) {
                      if (!racing) return child ?? const SizedBox.shrink();
                      return Transform.translate(
                        offset: Offset(
                          travel * phase,
                          -lift * math.sin(math.pi * strides * phase).abs(),
                        ),
                        child: child,
                      );
                    },
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
