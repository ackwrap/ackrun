part of 'overview_page.dart';

const _accessArtScale = .8;

enum _AccessRaceTone {
  good(1, 460, 340, 780),
  mid(.5, 680, 480, 1350),
  bad(.25, 960, 760, 2600),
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
    final soilColor = switch (result) {
      _AccessRaceTone.good => Color.lerp(t.tertiary, t.success, .50)!,
      _AccessRaceTone.mid => Color.lerp(t.tertiary, t.warning, .52)!,
      _AccessRaceTone.bad => Color.lerp(t.tertiary, t.error, .46)!,
      _AccessRaceTone.offline || null => Color.lerp(t.border, t.tertiary, .15)!,
    };
    final washColor = switch (result) {
      _AccessRaceTone.good => t.success.withValues(alpha: .12),
      _AccessRaceTone.mid => t.warning.withValues(alpha: .11),
      _AccessRaceTone.bad => t.error.withValues(alpha: .10),
      _AccessRaceTone.offline || null => t.inset.withValues(alpha: .50),
    };
    final grassColor = switch (result) {
      _AccessRaceTone.good => Color.lerp(t.secondary, t.success, .72)!,
      _AccessRaceTone.mid => Color.lerp(t.secondary, t.warning, .78)!,
      _AccessRaceTone.bad => Color.lerp(t.tertiary, t.error, .62)!,
      _AccessRaceTone.offline || null => t.tertiary.withValues(alpha: .55),
    };
    final pebbleColor = switch (result) {
      _AccessRaceTone.good => Color.lerp(t.tertiary, t.success, .38)!,
      _AccessRaceTone.mid => Color.lerp(t.tertiary, t.warning, .42)!,
      _AccessRaceTone.bad => Color.lerp(t.tertiary, t.error, .44)!,
      _AccessRaceTone.offline || null => t.tertiary.withValues(alpha: .45),
    };
    final flowerColor = switch (result) {
      _AccessRaceTone.good => const Color(0xFFF2BE42),
      _AccessRaceTone.mid => Color.lerp(t.warning, const Color(0xFFFFF5D6), .15)!,
      _AccessRaceTone.bad || _AccessRaceTone.offline || null => null,
    };

    return IgnorePointer(
      child: SizedBox(
        height: 36,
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
                if (result != null)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    height: 14,
                    child: _AccessRoadBelt(
                      tone: result,
                      soilColor: soilColor,
                      washColor: washColor,
                      grassColor: grassColor,
                      pebbleColor: pebbleColor,
                      flowerColor: flowerColor,
                      rtl: rtl,
                    ),
                  ),
                PositionedDirectional(
                  key: const ValueKey('access-race-runner'),
                  start: 0,
                  bottom: 2,
                  width: width,
                  height: _AccessRaceSprite.height,
                  child: DesktopMotionCue(
                    trigger: racing ? round : null,
                    duration: Duration(milliseconds: result?.travelMs ?? 460),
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
                                    width * _accessArtScale - 14,
                                  ),
                                  height: 4,
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(999),
                                    gradient: RadialGradient(
                                      colors: [
                                        t.text.withValues(alpha: .16),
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
    required this.soilColor,
    required this.washColor,
    required this.grassColor,
    required this.pebbleColor,
    required this.flowerColor,
    required this.rtl,
  });

  final _AccessRaceTone tone;
  final Color soilColor;
  final Color washColor;
  final Color grassColor;
  final Color pebbleColor;
  final Color? flowerColor;
  final bool rtl;

  @override
  Widget build(BuildContext context) {
    final active = tone.roadMs > 0;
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
      child: DesktopMotionLoop(
        active: active,
        duration: Duration(milliseconds: active ? tone.roadMs : 1350),
        child: const SizedBox.expand(),
        builder: (_, phase, _) => CustomPaint(
          painter: _AccessRoadPainter(
            phase: active ? phase : 0,
            soilColor: soilColor,
            washColor: washColor,
            grassColor: grassColor,
            pebbleColor: pebbleColor,
            flowerColor: flowerColor,
            rtl: rtl,
          ),
        ),
      ),
    );
  }
}

class _AccessRoadPainter extends CustomPainter {
  const _AccessRoadPainter({
    required this.phase,
    required this.soilColor,
    required this.washColor,
    required this.grassColor,
    required this.pebbleColor,
    required this.flowerColor,
    required this.rtl,
  });

  static const _period = 120.0;

  final double phase;
  final Color soilColor;
  final Color washColor;
  final Color grassColor;
  final Color pebbleColor;
  final Color? flowerColor;
  final bool rtl;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    canvas.save();
    canvas.clipRect(Offset.zero & size);

    final shift = (rtl ? 1 : -1) * phase * _period;
    final washPaint = Paint()..color = washColor;
    final soilPaint = Paint()
      ..color = soilColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.25
      ..strokeCap = StrokeCap.round;
    final tracePaint = Paint()
      ..color = soilColor.withValues(alpha: 0.45)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.9
      ..strokeCap = StrokeCap.round;
    final grassPaint = Paint()
      ..color = grassColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.15
      ..strokeCap = StrokeCap.round;
    final pebblePaint = Paint()..color = pebbleColor;
    final stemPaint = Paint()
      ..color = grassColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0
      ..strokeCap = StrokeCap.round;
    final flowerPaint = flowerColor == null
        ? null
        : (Paint()..color = flowerColor!);

    for (var ox = shift - _period; ox < size.width + _period; ox += _period) {
      final washPath = Path()
        ..moveTo(ox, 11.2)
        ..quadraticBezierTo(ox + 30, 10.3, ox + 60, 11.2)
        ..quadraticBezierTo(ox + 90, 12.1, ox + 120, 11.2)
        ..lineTo(ox + 120, size.height)
        ..lineTo(ox, size.height)
        ..close();
      canvas.drawPath(washPath, washPaint);

      final soilPath = Path()
        ..moveTo(ox, 11.2)
        ..quadraticBezierTo(ox + 30, 10.3, ox + 60, 11.2)
        ..quadraticBezierTo(ox + 90, 12.1, ox + 120, 11.2);
      canvas.drawPath(soilPath, soilPaint);

      final tracePath = Path()
        ..moveTo(ox + 22, 12.7)
        ..quadraticBezierTo(ox + 28, 12.4, ox + 34, 12.7)
        ..moveTo(ox + 80, 12.6)
        ..quadraticBezierTo(ox + 85, 12.9, ox + 91, 12.6);
      canvas.drawPath(tracePath, tracePaint);

      final grassPath = Path()
        ..moveTo(ox + 14, 11.0)
        ..quadraticBezierTo(ox + 12.2, 7.8, ox + 10.6, 6.4)
        ..moveTo(ox + 14.2, 11.0)
        ..quadraticBezierTo(ox + 14.5, 6.8, ox + 15.3, 4.8)
        ..moveTo(ox + 14.5, 11.0)
        ..quadraticBezierTo(ox + 16.6, 8.0, ox + 18.2, 6.8)
        ..moveTo(ox + 46, 10.9)
        ..quadraticBezierTo(ox + 47, 8.2, ox + 48.4, 7.2)
        ..moveTo(ox + 68, 11.1)
        ..quadraticBezierTo(ox + 66.2, 8.2, ox + 64.8, 7.0)
        ..moveTo(ox + 68.3, 11.1)
        ..quadraticBezierTo(ox + 70.2, 8.0, ox + 71.8, 6.6)
        ..moveTo(ox + 97.5, 11.0)
        ..quadraticBezierTo(ox + 96.4, 8.2, ox + 95.2, 6.9)
        ..moveTo(ox + 98.0, 11.0)
        ..quadraticBezierTo(ox + 99.8, 7.6, ox + 101.4, 6.0);
      canvas.drawPath(grassPath, grassPaint);

      canvas.drawOval(
        Rect.fromCenter(center: Offset(ox + 37, 12.1), width: 3.6, height: 1.9),
        pebblePaint,
      );
      canvas.drawOval(
        Rect.fromCenter(center: Offset(ox + 40.5, 12.4), width: 2.4, height: 1.4),
        pebblePaint,
      );
      canvas.drawOval(
        Rect.fromCenter(center: Offset(ox + 111, 12.2), width: 2.8, height: 1.6),
        pebblePaint,
      );

      if (flowerPaint != null) {
        final stemPath = Path()
          ..moveTo(ox + 68.2, 11.0)
          ..quadraticBezierTo(ox + 68.4, 7.2, ox + 68.8, 5.4);
        canvas.drawPath(stemPath, stemPaint);
        canvas.drawCircle(Offset(ox + 68.9, 4.8), 1.35, flowerPaint);
      }
    }

    canvas.restore();
  }

  @override
  bool shouldRepaint(_AccessRoadPainter old) =>
      old.phase != phase ||
      old.soilColor != soilColor ||
      old.washColor != washColor ||
      old.grassColor != grassColor ||
      old.pebbleColor != pebbleColor ||
      old.flowerColor != flowerColor ||
      old.rtl != rtl;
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
