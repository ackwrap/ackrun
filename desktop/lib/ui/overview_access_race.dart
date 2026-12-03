part of 'overview_page.dart';

const _accessArtScale = .8;

enum _AccessRaceTone {
  good(1, 460, 340),
  mid(.5, 680, 480),
  bad(.25, 960, 760),
  offline(0, 1400, 1400);

  const _AccessRaceTone(this.distance, this.travelMs, this.gaitMs);

  final double distance;
  final int travelMs;
  final int gaitMs;
}

class _AccessRaceTrack extends StatelessWidget {
  const _AccessRaceTrack({super.key, required this.tone, required this.round});

  final _AccessRaceTone? tone;
  final int? round;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final result = tone;
    final distance = result?.distance ?? 0;
    final racing = distance > 0;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final trackColor = switch (result) {
      _AccessRaceTone.good => Color.lerp(t.line, t.success, .34)!,
      _AccessRaceTone.mid => Color.lerp(t.line, t.warning, .34)!,
      _AccessRaceTone.bad => Color.lerp(t.line, t.error, .32)!,
      _AccessRaceTone.offline || null => t.line,
    };

    return IgnorePointer(
      child: SizedBox(
        height: _AccessRaceSprite.height,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = math.min(
              constraints.maxWidth,
              _AccessRaceSprite.width,
            );
            final travel =
                (constraints.maxWidth - width) * distance * (rtl ? -1 : 1);
            return Stack(
              clipBehavior: Clip.none,
              children: [
                if (racing)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 2,
                    height: 1.5,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: trackColor,
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                  ),
                PositionedDirectional(
                  key: const ValueKey('access-race-runner'),
                  start: 0,
                  bottom: 0,
                  width: width,
                  height: _AccessRaceSprite.height,
                  child: DesktopMotionCue(
                    trigger: racing ? round : null,
                    duration: Duration(milliseconds: result?.travelMs ?? 460),
                    child: result == null
                        ? null
                        : FittedBox(
                            alignment: Alignment.bottomCenter,
                            child: Transform.scale(
                              scaleX: rtl ? -_accessArtScale : _accessArtScale,
                              scaleY: _accessArtScale,
                              alignment: Alignment.bottomCenter,
                              child: _AccessRaceSprite(tone: result),
                            ),
                          ),
                    builder: (_, phase, child) => Transform.translate(
                      offset: Offset(
                        travel * Curves.easeOut.transform(phase),
                        0,
                      ),
                      child: child,
                    ),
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

class _AccessRaceSprite extends StatelessWidget {
  const _AccessRaceSprite({required this.tone});

  final _AccessRaceTone tone;
  static const width = 92.0;
  static const height = 42.0;
  static const _columns = 4;
  static const _rows = 4;
  static const _atlasWidth = _columns * width;
  static const _atlasHeight = _rows * height;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: width,
    height: height,
    child: ClipRect(
      child: DesktopMotionLoop(
        active: true,
        duration: Duration(milliseconds: tone.gaitMs),
        child: Image.asset(
          'assets/dashboard/access-race.webp',
          package: 'ackwrap_ui',
          width: _atlasWidth,
          height: _atlasHeight,
          filterQuality: FilterQuality.medium,
          excludeFromSemantics: true,
        ),
        builder: (_, phase, child) {
          final frame = (phase * _columns).floor() % _columns;
          return OverflowBox(
            alignment: Alignment(
              2 * frame / (_columns - 1) - 1,
              2 * tone.index / (_rows - 1) - 1,
            ),
            minWidth: _atlasWidth,
            maxWidth: _atlasWidth,
            minHeight: _atlasHeight,
            maxHeight: _atlasHeight,
            child: child,
          );
        },
      ),
    ),
  );
}
