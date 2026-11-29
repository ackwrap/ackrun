part of 'overview_page.dart';

class _WalkingPuppy extends StatefulWidget {
  const _WalkingPuppy({required this.trackWidth, required this.visible});

  final double trackWidth;
  final bool visible;

  @override
  State<_WalkingPuppy> createState() => _WalkingPuppyState();
}

class _WalkingPuppyState extends State<_WalkingPuppy>
    with SingleTickerProviderStateMixin {
  late final _walk = AnimationController(vsync: this);
  bool _reducedMotion = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reducedMotion = MediaQuery.disableAnimationsOf(context);
    _updateWalk();
  }

  @override
  void didUpdateWidget(_WalkingPuppy oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.trackWidth != widget.trackWidth ||
        oldWidget.visible != widget.visible) {
      _updateWalk();
    }
  }

  void _updateWalk() {
    final travel = _PuppyPainter.travel(widget.trackWidth);
    if (_reducedMotion || !widget.visible || travel == 0) {
      _walk.stop();
      return;
    }
    // A full period is one walk in each direction, at about 75 px/s.
    final period = Duration(
      milliseconds: math.max(1600, (travel * 2000 / 75).round()),
    );
    if (_walk.isAnimating && _walk.duration == period) return;
    _walk.duration = period;
    _walk.repeat();
  }

  @override
  void dispose() {
    _walk.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: RepaintBoundary(
      child: CustomPaint(
        key: const ValueKey('dashboard-walking-puppy'),
        size: const Size(double.infinity, 28),
        painter: _PuppyPainter(_walk),
      ),
    ),
  );
}

/// Side profile in the cream sticker palette, with alternating pairs of paws.
class _PuppyPainter extends CustomPainter {
  _PuppyPainter(this.walk) : super(repaint: walk);

  final Animation<double> walk;
  static const _width = 51.0;
  static const _inset = 13.0;
  static const _outline = Color(0xff694b3a);
  static const _coat = Color(0xffe6af79);
  static const _ear = Color(0xffc58a58);
  static const _cream = Color(0xfffaf0dc);

  static double travel(double width) =>
      math.max(0, width - 2 * _inset - _width);

  @override
  void paint(Canvas canvas, Size size) {
    final leftward = walk.value >= .5;
    final progress = (walk.value * 2) % 1;
    final eased = Curves.easeInOutSine.transform(progress);
    final pathLength = travel(size.width);
    final x = _inset + (leftward ? 1 - eased : eased) * pathLength;
    final stride = eased * pathLength * (2 * math.pi / 34);
    final swing = math.sin(stride);
    final bounce = (math.cos(stride * 2) - 1) * .35;

    canvas.save();
    canvas.translate(x, size.height - 28);
    if (leftward) {
      canvas.translate(_width, 0);
      canvas.scale(-1, 1);
    }
    canvas.drawOval(
      const Rect.fromLTWH(11, 25, 30, 2),
      Paint()..color = _outline.withValues(alpha: .22),
    );
    final fill = Paint();
    final line = Paint()
      ..color = _outline
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;

    void shape(Path path, Color color) {
      canvas.drawPath(path, fill..color = color);
      canvas.drawPath(path, line);
    }

    void leg(double hip, double swing, Color color) {
      final foot = hip + swing * 4;
      final ground = 25.5 - math.max(0, swing) * 2.8;
      shape(
        Path()
          ..moveTo(hip - 2.7, 17)
          ..quadraticBezierTo(hip - 3, 20, foot - 2.8, ground - 2)
          ..quadraticBezierTo(foot - 3, ground, foot - .6, ground)
          ..lineTo(foot + 2.2, ground)
          ..quadraticBezierTo(foot + 4.5, ground, foot + 2.5, ground - 2.4)
          ..lineTo(hip + 2.4, 17)
          ..close(),
        color,
      );
    }

    leg(17, -swing, _ear);
    leg(34, swing, _ear);
    canvas.save();
    canvas.translate(0, bounce);
    final tailLift = math.sin(stride + .6) * 1.6;
    shape(
      Path()
        ..moveTo(16, 13)
        ..cubicTo(10, 14, 7, 11 + tailLift, 5, 7 + tailLift)
        ..cubicTo(2, 6 + tailLift, 3, 12 + tailLift, 7, 15)
        ..quadraticBezierTo(11, 19, 16, 16)
        ..close(),
      _coat,
    );
    shape(
      Path()
        ..moveTo(13, 12)
        ..cubicTo(18, 9, 26, 11, 30, 11)
        ..cubicTo(35, 8, 41, 11, 39, 17)
        ..quadraticBezierTo(37, 22, 28, 22)
        ..lineTo(19, 22)
        ..cubicTo(12, 22, 9, 17, 13, 12)
        ..close(),
      _coat,
    );
    canvas.drawPath(
      Path()
        ..moveTo(22, 20.8)
        ..cubicTo(27, 17.2, 34, 19, 37, 15)
        ..quadraticBezierTo(36, 21, 28, 21)
        ..close(),
      fill..color = _cream,
    );
    canvas.restore();
    leg(14.5, swing, _cream);
    leg(33, -swing, _cream);
    canvas.translate(0, bounce);
    shape(
      Path()
        ..moveTo(30, 12)
        ..cubicTo(29, 4, 35, 1, 40, 3)
        ..quadraticBezierTo(45, 4.8, 45.5, 9)
        ..cubicTo(52, 8.5, 50, 15, 46, 16)
        ..cubicTo(41, 18.5, 32, 17.5, 30, 12)
        ..close(),
      _coat,
    );
    canvas.drawPath(
      Path()
        ..moveTo(41.5, 5.5)
        ..quadraticBezierTo(44, 7, 44.6, 10.4)
        ..cubicTo(51, 8.6, 49, 14.8, 44.6, 15.6)
        ..quadraticBezierTo(41, 17, 38, 14.8)
        ..quadraticBezierTo(41, 11.8, 41.5, 5.5)
        ..close(),
      fill..color = _cream,
    );
    shape(
      Path()
        ..moveTo(34.5, 5)
        ..cubicTo(31, 4.5, 29, 7.5, 28.5, 11.5)
        ..cubicTo(28, 15.8, 31.5, 17.8, 34, 14.5)
        ..quadraticBezierTo(36, 11, 36.3, 8)
        ..quadraticBezierTo(36.5, 5.5, 34.5, 5)
        ..close(),
      _ear,
    );
    canvas.drawOval(
      const Rect.fromLTWH(40, 7.4, 2.6, 3.2),
      fill..color = _outline,
    );
    canvas.drawOval(const Rect.fromLTWH(46.5, 9, 3.2, 2.6), fill);
    canvas.drawOval(
      const Rect.fromLTWH(38, 11.5, 3.7, 1.7),
      fill..color = const Color(0xffe8a991),
    );
    canvas.drawPath(
      Path()
        ..moveTo(46.5, 13.4)
        ..quadraticBezierTo(45.5, 15.5, 43.8, 14.4),
      line,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_PuppyPainter oldDelegate) => oldDelegate.walk != walk;
}
