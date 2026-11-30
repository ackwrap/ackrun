part of 'traffic_panel.dart';

class _TrafficSparkline extends StatefulWidget {
  const _TrafficSparkline({
    required this.samples,
    required this.sequence,
    required this.color,
  });

  final List<int> samples;
  final int sequence;
  final Color color;

  @override
  State<_TrafficSparkline> createState() => _TrafficSparklineState();
}

class _TrafficSparklineState extends State<_TrafficSparkline>
    with SingleTickerProviderStateMixin {
  late final _motion = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 240),
    value: 1,
  );
  late List<double> _target = _profile(widget.samples);
  late List<double> _start = _target;
  int _newSamples = 1;
  bool _enabled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _enabled = DesktopMotion.enabledOf(context);
    if (!_enabled && _motion.isAnimating) _motion.value = 1;
  }

  @override
  void didUpdateWidget(_TrafficSparkline oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (listEquals(oldWidget.samples, widget.samples)) return;
    final next = _profile(widget.samples);
    if (listEquals(_target, next)) return;
    // Retarget from the visible curve even if a sample interrupts a frame.
    _start = _levels(_start, _target, _newSamples, _motion.value);
    _target = next;
    _newSamples = (widget.sequence - oldWidget.sequence).clamp(1, _window - 1);
    if (!_enabled) {
      _motion.value = 1;
    } else {
      _motion.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _Sparkline(_start, _target, _newSamples, widget.color, _motion),
  );

  static List<double> _profile(List<int> samples) {
    final peak = math.max(1, samples.reduce(math.max));
    final padding = _window - samples.length;
    // Hold the first reading at the left until the real window fills.
    return List.generate(_window, (index) {
      final value = samples[math.max(0, index - padding)];
      return (11 - 9 * value / peak) / 12;
    }, growable: false);
  }
}

List<double> _levels(
  List<double> start,
  List<double> target,
  int newSamples,
  double time,
) {
  if (time >= 1 || identical(start, target)) return target;
  if (time <= 0) return start;
  final progress = Curves.easeOutCubic.transform(time);
  double level(List<double> points, double at) {
    final position = at.clamp(0.0, points.length - 1.0);
    final left = position.floor();
    final right = position.ceil();
    return points[left] + (points[right] - points[left]) * (position - left);
  }

  // Move the existing readings left by the number of new samples. Blend to
  // the new scale without drawing a duplicate curve or inventing new samples.
  return List.generate(target.length, (index) {
    final before = level(start, index + newSamples * progress);
    final after = level(target, index - newSamples * (1 - progress));
    return before + (after - before) * progress;
  }, growable: false);
}

class _Sparkline extends CustomPainter {
  _Sparkline(this.start, this.target, this.newSamples, this.color, this.motion)
    : super(repaint: motion);

  final List<double> start, target;
  final int newSamples;
  final Color color;
  final Animation<double> motion;

  @override
  void paint(Canvas canvas, Size size) {
    final levels = _levels(start, target, newSamples, motion.value);
    final step = size.width / (levels.length - 1);
    final path = Path()..moveTo(0, levels.first * size.height);
    // Monotone tangents round the corners without drawing beyond a real peak.
    double slope(int index) => levels[index + 1] - levels[index];
    double tangent(int index) {
      if (index == 0) return slope(0);
      final before = slope(index - 1);
      if (index == levels.length - 1) return before;
      final after = slope(index);
      return before * after <= 0 ? 0 : 2 * before * after / (before + after);
    }

    for (var index = 1; index < levels.length; index++) {
      final x = index * step;
      path.cubicTo(
        x - step * 2 / 3,
        (levels[index - 1] + tangent(index - 1) / 3) * size.height,
        x - step / 3,
        (levels[index] - tangent(index) / 3) * size.height,
        x,
        levels[index] * size.height,
      );
    }
    final fill = Path.from(path)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(
      fill,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [color.withValues(alpha: .28), color.withValues(alpha: .04)],
        ).createShader(Offset.zero & size),
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.35
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_Sparkline oldDelegate) =>
      color != oldDelegate.color ||
      newSamples != oldDelegate.newSamples ||
      motion != oldDelegate.motion ||
      !identical(start, oldDelegate.start) ||
      !identical(target, oldDelegate.target);
}
