part of 'overview_page.dart';

const _accessArtScale = .8;

enum _AccessRaceTone {
  good(1, 460, 340, 720),
  mid(.5, 680, 480, 1250),
  bad(.25, 960, 760, 2400),
  offline(0, 1400, 1400, 0);

  const _AccessRaceTone(
    this.distance,
    this.travelMs,
    this.gaitMs,
    this.roadMs,
  );

  final double distance;
  final int travelMs;
  final int gaitMs;
  final int roadMs;
}

double _accessRaceDistance(int latencyMs) {
  final ms = math.max(0, latencyMs).toDouble();
  if (ms <= 100) {
    return 1.0 - 0.22 * (ms / 100.0);
  }
  if (ms <= 300) {
    return 0.78 - 0.36 * ((ms - 100.0) / 200.0);
  }
  return 0.06 + 0.36 / (1.0 + (ms - 300.0) / 320.0);
}

class _AccessRaceTrack extends StatelessWidget {
  const _AccessRaceTrack({
    super.key,
    required this.tone,
    this.latencyMs,
    required this.round,
    required this.scale,
  });

  final _AccessRaceTone? tone;
  final int? latencyMs;
  final int? round;
  final double scale;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final result = tone;
    final ms = latencyMs;
    final hasLatency = result != null && result != _AccessRaceTone.offline && ms != null;
    final distance = switch (result) {
      null => 0.0,
      _AccessRaceTone.offline => 0.0,
      _ when hasLatency => _accessRaceDistance(ms),
      _ => result.distance,
    };
    final travelMs = switch (result) {
      null => 460,
      _AccessRaceTone.offline => result.travelMs,
      _ when hasLatency => (400 + (1.0 - distance) * 560).round(),
      _ => result.travelMs,
    };
    final roadMs = switch (result) {
      null => 0,
      _AccessRaceTone.offline => 0,
      _ when hasLatency => (2500 - distance * 1850).round(),
      _ => result.roadMs,
    };
    final racing = distance > 0;
    final rtl = Directionality.of(context) == TextDirection.rtl;

    return IgnorePointer(
      child: SizedBox(
        height: 38 * scale,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = math.min(
              constraints.maxWidth,
              _AccessRaceSprite.width * scale,
            );
            final travel =
                (constraints.maxWidth - width) * distance * (rtl ? -1 : 1);
            return Stack(
              clipBehavior: Clip.none,
              children: [
                if (result != null)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    height: _AccessRoadBelt.roadHeight * scale,
                    child: _AccessRoadBelt(
                      tone: result,
                      roadMs: roadMs,
                      rtl: rtl,
                      scale: scale,
                    ),
                  ),
                PositionedDirectional(
                  key: const ValueKey('access-race-runner'),
                  start: 0,
                  bottom: 4 * scale,
                  width: width,
                  height: _AccessRaceSprite.height * scale,
                  child: DesktopMotionCue(
                    trigger: racing ? round : null,
                    duration: Duration(milliseconds: travelMs),
                    child: result == null
                        ? null
                        : Stack(
                            alignment: Alignment.bottomCenter,
                            clipBehavior: Clip.none,
                            children: [
                              Positioned(
                                bottom: 0,
                                child: Container(
                                  width: math.max(
                                    0,
                                    width * _accessArtScale - 14 * scale,
                                  ),
                                  height: 4 * scale,
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(999),
                                    gradient: RadialGradient(
                                      colors: [
                                        t.text.withValues(alpha: .18),
                                        t.text.withValues(alpha: 0),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                              FittedBox(
                                alignment: Alignment.bottomCenter,
                                child: Transform.scale(
                                  scaleX: rtl
                                      ? -_accessArtScale
                                      : _accessArtScale,
                                  scaleY: _accessArtScale,
                                  alignment: Alignment.bottomCenter,
                                  child: _AccessRaceSprite(tone: result),
                                ),
                              ),
                            ],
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

class _AccessRoadBelt extends StatelessWidget {
  const _AccessRoadBelt({
    required this.tone,
    required this.roadMs,
    required this.rtl,
    required this.scale,
  });

  static const roadPeriod = 94.0;
  static const roadHeight = 18.0;

  final _AccessRaceTone tone;
  final int roadMs;
  final bool rtl;
  final double scale;

  @override
  Widget build(BuildContext context) {
    final active = roadMs > 0;
    final period = roadPeriod * scale;
    final t = AckwrapTokens.of(context);
    final roadImage = Image.asset(
      'assets/dashboard/access-race-road.webp',
      package: 'ackwrap_ui',
      height: roadHeight * scale,
      repeat: ImageRepeat.repeatX,
      alignment: rtl ? Alignment.bottomRight : Alignment.bottomLeft,
      filterQuality: FilterQuality.medium,
      excludeFromSemantics: true,
    );

    final tintedRoad = switch (tone) {
      _AccessRaceTone.good => roadImage,
      _AccessRaceTone.mid => ColorFiltered(
        colorFilter: ColorFilter.mode(
          t.warning.withValues(alpha: 0.12),
          BlendMode.srcATop,
        ),
        child: roadImage,
      ),
      _AccessRaceTone.bad => ColorFiltered(
        colorFilter: ColorFilter.mode(
          t.error.withValues(alpha: 0.22),
          BlendMode.srcATop,
        ),
        child: roadImage,
      ),
      _AccessRaceTone.offline => Opacity(
        opacity: 0.72,
        child: ColorFiltered(
          colorFilter: ColorFilter.mode(
            t.inset.withValues(alpha: 0.35),
            BlendMode.srcATop,
          ),
          child: roadImage,
        ),
      ),
    };

    return ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (bounds) => const LinearGradient(
        colors: [
          Colors.transparent,
          Colors.black,
          Colors.black,
          Colors.transparent,
        ],
        stops: [0.0, 0.08, 0.92, 1.0],
      ).createShader(bounds),
      child: ClipRect(
        child: DesktopMotionLoop(
          active: active,
          duration: Duration(milliseconds: active ? roadMs : 1250),
          child: tintedRoad,
          builder: (_, phase, child) {
            final shift = (rtl ? 1 : -1) * (active ? phase : 0.0) * period;
            return Stack(
              clipBehavior: Clip.hardEdge,
              children: [
                Positioned(
                  left: rtl ? -period + shift : shift,
                  right: rtl ? -shift : -period - shift,
                  top: 0,
                  bottom: 0,
                  child: child!,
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
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return SizedBox(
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
            cacheWidth: (_atlasWidth * dpr).round(),
            cacheHeight: (_atlasHeight * dpr).round(),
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
}
