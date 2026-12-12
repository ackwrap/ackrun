part of 'overview_page.dart';

class _PuppyChase extends StatefulWidget {
  const _PuppyChase({
    required this.trackWidth,
    required this.visible,
    required this.progressLabel,
  });

  static const _puppySize = Size(64, 36);
  static const _butterflySize = Size(18, 12);
  static const _height = 48.0;
  static const _inset = 8.0;
  static const minimumTrackWidth = 128.0;

  final double trackWidth;
  final bool visible;
  final String? progressLabel;

  @override
  State<_PuppyChase> createState() => _PuppyChaseState();
}

class _PuppyChaseState extends State<_PuppyChase>
    with SingleTickerProviderStateMixin {
  static const _puppy = Image(
    image: AssetImage('assets/dashboard/running-puppy.webp'),
    filterQuality: FilterQuality.medium,
    excludeFromSemantics: true,
  );
  static const _restingPuppy = Image(
    image: AssetImage('assets/dashboard/resting-puppy.webp'),
    filterQuality: FilterQuality.medium,
    excludeFromSemantics: true,
  );
  static const _butterfly = Image(
    image: AssetImage('assets/dashboard/fluttering-butterfly.webp'),
    filterQuality: FilterQuality.medium,
    excludeFromSemantics: true,
  );
  static const _mobilePuppy = Image(
    image: AssetImage(
      'assets/dashboard/running-puppy.webp',
      package: 'ackwrap_desktop',
    ),
    filterQuality: FilterQuality.medium,
    excludeFromSemantics: true,
  );
  static const _mobileRestingPuppy = Image(
    image: AssetImage(
      'assets/dashboard/resting-puppy.webp',
      package: 'ackwrap_desktop',
    ),
    filterQuality: FilterQuality.medium,
    excludeFromSemantics: true,
  );
  static const _mobileButterfly = Image(
    image: AssetImage(
      'assets/dashboard/fluttering-butterfly.webp',
      package: 'ackwrap_desktop',
    ),
    filterQuality: FilterQuality.medium,
    excludeFromSemantics: true,
  );

  late final _motion = AnimationController(vsync: this, value: .25);
  late final AppLifecycleListener _lifecycle;
  late bool _foreground;
  bool _reducedMotion = false;

  double get _distance => math.max(
    0,
    widget.trackWidth - _PuppyChase._puppySize.width - 2 * _PuppyChase._inset,
  );

  int get _periodMilliseconds =>
      math.max(1800, (_distance * 2000 / 105).round());

  bool get _chasing =>
      widget.progressLabel != null && !_reducedMotion && _distance > 0;

  @override
  void initState() {
    super.initState();
    final binding = WidgetsBinding.instance;
    _foreground = DesktopMotion.isForeground(binding.lifecycleState);
    _lifecycle = AppLifecycleListener(
      binding: binding,
      onStateChange: (state) {
        _foreground = DesktopMotion.isForeground(state);
        _updateMotion();
      },
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reducedMotion = MediaQuery.disableAnimationsOf(context);
    _updateMotion();
  }

  @override
  void didUpdateWidget(_PuppyChase oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.trackWidth != widget.trackWidth ||
        oldWidget.visible != widget.visible ||
        oldWidget.progressLabel != widget.progressLabel) {
      _updateMotion();
    }
  }

  void _updateMotion() {
    if (!_chasing || !_foreground || !widget.visible) {
      _motion.stop();
      return;
    }
    // One period is a round trip; the puppy slows down at each turn.
    final period = Duration(milliseconds: _periodMilliseconds);
    if (_motion.isAnimating && _motion.duration == period) return;
    _motion
      ..duration = period
      ..repeat();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _motion.dispose();
    super.dispose();
  }

  static ({double along, double stride, bool leftward}) _pose(double phase) {
    final leftward = phase >= .5;
    final stride = Curves.easeInOutSine.transform((phase * 2) % 1);
    return (
      along: leftward ? 1 - stride : stride,
      stride: stride,
      leftward: leftward,
    );
  }

  @override
  Widget build(BuildContext context) {
    final mobile = SystemVpnScope.maybeOf(context) != null;
    final distance = _distance;
    final scale = math.min(
      1.0,
      widget.trackWidth / _PuppyChase._puppySize.width,
    );
    final puppySize = _PuppyChase._puppySize * scale;
    final butterflySize = _PuppyChase._butterflySize * scale;
    final butterflyDistance =
        distance + (puppySize.width - butterflySize.width) / 2;
    final center = widget.trackWidth / 2;
    final strides = math.max(1, (distance / 40).round());
    final period = _periodMilliseconds;
    final flightLead = math.min(.19, 360 / period);
    final flaps = (period / 240).round();
    final bobs = (period / 760).round();
    final resting = !_chasing;
    final puppyStrip = resting
        ? (mobile ? _mobileRestingPuppy : _restingPuppy)
        : (mobile ? _mobilePuppy : _puppy);
    final butterflyStrip = mobile ? _mobileButterfly : _butterfly;
    final progressLabel = widget.progressLabel;
    final ink = AckwrapTokens.of(context).amber;
    final dashWidth = math.min(36.0, widget.trackWidth);
    final track = IgnorePointer(
      child: SizedBox(
        key: const ValueKey('dashboard-running-puppy'),
        height: _PuppyChase._height,
        child: RepaintBoundary(
          child: AnimatedBuilder(
            animation: _motion,
            builder: (context, _) {
              final phase = _motion.value;
              final puppy = _pose(phase);
              final flight = _pose((phase + flightLead) % 1);
              final puppyX = center + (puppy.along - .5) * distance;
              final butterflyX = resting
                  ? (puppyX + (puppy.leftward ? -40 : 40) * scale)
                        .clamp(
                          butterflySize.width / 2,
                          widget.trackWidth - butterflySize.width / 2,
                        )
                        .toDouble()
                  : center + (flight.along - .5) * butterflyDistance;
              // When they cross at a turn, the butterfly hops above the puppy.
              final touching = (puppySize.width + butterflySize.width) / 2;
              final clearSpace =
                  ((butterflyX - puppyX).abs() - touching).clamp(0.0, 20.0) /
                  20;
              final butterflyY =
                  clearSpace * (5 + math.sin(phase * bobs * 2 * math.pi) * 3);
              final dashLeft = (puppyX - (puppy.leftward ? 0 : dashWidth))
                  .clamp(0.0, widget.trackWidth - dashWidth)
                  .toDouble();
              return Stack(
                children: [
                  if (progressLabel != null) ...[
                    Positioned(
                      bottom: 0,
                      left: 0,
                      right: 0,
                      height: 2,
                      child: _CoreProgressInk(ink.withValues(alpha: .16)),
                    ),
                    Positioned(
                      bottom: 0,
                      left: 0,
                      width: dashWidth,
                      height: 2,
                      child: Transform.translate(
                        offset: Offset(dashLeft, 0),
                        child: _CoreProgressInk(ink),
                      ),
                    ),
                  ],
                  _ChaseSprite(
                    key: const ValueKey('dashboard-chase-puppy'),
                    size: puppySize,
                    offset: Offset(
                      puppyX - puppySize.width / 2,
                      _PuppyChase._height - puppySize.height,
                    ),
                    strip: puppyStrip,
                    frames: resting ? 1 : _ChaseSprite.framesPerStrip,
                    frame: resting
                        ? 0
                        : _ChaseSprite.frameAt(puppy.stride * strides),
                    leftward: puppy.leftward,
                  ),
                  _ChaseSprite(
                    key: const ValueKey('dashboard-chase-butterfly'),
                    size: butterflySize,
                    offset: Offset(
                      butterflyX - butterflySize.width / 2,
                      butterflyY,
                    ),
                    strip: butterflyStrip,
                    frames: _ChaseSprite.framesPerStrip,
                    frame: resting ? 0 : _ChaseSprite.frameAt(phase * flaps),
                    leftward: resting ? puppy.leftward : flight.leftward,
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
    return progressLabel == null
        ? track
        : Semantics(
            key: const ValueKey('dashboard-core-progress'),
            label: progressLabel,
            liveRegion: true,
            child: track,
          );
  }
}

class _CoreProgressInk extends StatelessWidget {
  const _CoreProgressInk(this.color);

  final Color color;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(99),
    ),
  );
}

class _ChaseSprite extends StatelessWidget {
  const _ChaseSprite({
    super.key,
    required this.size,
    required this.offset,
    required this.strip,
    required this.frames,
    required this.frame,
    required this.leftward,
  });

  // Both strips contain four equally sized poses, in playback order.
  static const framesPerStrip = 4;
  static int frameAt(double cycle) =>
      (cycle * framesPerStrip).floor() % framesPerStrip;

  final Size size;
  final Offset offset;
  final Image strip;
  final int frames, frame;
  final bool leftward;

  @override
  Widget build(BuildContext context) => Positioned(
    left: 0,
    top: 0,
    width: size.width,
    height: size.height,
    child: Transform.translate(
      offset: offset,
      child: Transform.flip(
        flipX: leftward,
        child: ClipRect(
          child: OverflowBox(
            alignment: Alignment.topLeft,
            minWidth: size.width * frames,
            maxWidth: size.width * frames,
            child: Transform.translate(
              offset: Offset(-size.width * frame, 0),
              child: strip,
            ),
          ),
        ),
      ),
    ),
  );
}
