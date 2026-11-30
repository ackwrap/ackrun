part of 'overview_page.dart';

class _RunningPuppy extends StatefulWidget {
  const _RunningPuppy({required this.trackWidth, required this.visible});

  static const _width = 64.0;
  static const _height = 36.0;
  static const _inset = 8.0;
  static const _frames = 4;
  static const minimumTrackWidth = _width + 2 * _inset + 48;

  final double trackWidth;
  final bool visible;

  @override
  State<_RunningPuppy> createState() => _RunningPuppyState();
}

class _RunningPuppyState extends State<_RunningPuppy>
    with SingleTickerProviderStateMixin {
  late final _motion = AnimationController(vsync: this, value: .25);
  bool _reducedMotion = false;

  double get _distance => math.max(
    0,
    widget.trackWidth - _RunningPuppy._width - 2 * _RunningPuppy._inset,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reducedMotion = MediaQuery.disableAnimationsOf(context);
    _updateMotion();
  }

  @override
  void didUpdateWidget(_RunningPuppy oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.trackWidth != widget.trackWidth ||
        oldWidget.visible != widget.visible) {
      _updateMotion();
    }
  }

  void _updateMotion() {
    final distance = _distance;
    if (_reducedMotion || !widget.visible || distance == 0) {
      _motion.stop();
      return;
    }
    // One period is a round trip; the puppy slows down at each turn.
    final period = Duration(
      milliseconds: math.max(1800, (distance * 2000 / 105).round()),
    );
    if (_motion.isAnimating && _motion.duration == period) return;
    _motion
      ..duration = period
      ..repeat();
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final distance = _distance;
    final width = math.min(_RunningPuppy._width, widget.trackWidth);
    final height = _RunningPuppy._height * width / _RunningPuppy._width;
    final strides = math.max(1, (distance / 40).round());
    return IgnorePointer(
      child: SizedBox(
        key: const ValueKey('dashboard-running-puppy'),
        height: _RunningPuppy._height,
        child: RepaintBoundary(
          child: AnimatedBuilder(
            animation: _motion,
            child: const Image(
              image: AssetImage('assets/dashboard/running-puppy.webp'),
              filterQuality: FilterQuality.medium,
              excludeFromSemantics: true,
            ),
            builder: (context, strip) {
              final leftward = _motion.value >= .5;
              final progress = Curves.easeInOutSine.transform(
                (_motion.value * 2) % 1,
              );
              final x =
                  (widget.trackWidth - width - distance) / 2 +
                  (leftward ? 1 - progress : progress) * distance;
              // Whole strides per pass keep the first pose aligned at each turn.
              final frame = _reducedMotion || distance == 0
                  ? 2
                  : (progress * strides * _RunningPuppy._frames).floor() %
                        _RunningPuppy._frames;
              return Stack(
                children: [
                  Positioned(
                    left: 0,
                    bottom: 0,
                    width: width,
                    height: height,
                    child: Transform.translate(
                      offset: Offset(x, 0),
                      child: Transform.flip(
                        flipX: leftward,
                        child: Stack(
                          children: [
                            Positioned(
                              left: -width * frame,
                              top: 0,
                              width: width * _RunningPuppy._frames,
                              height: height,
                              child: strip!,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
