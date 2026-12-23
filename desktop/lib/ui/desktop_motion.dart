import 'package:material_ui/material_ui.dart';

abstract final class DesktopMotion {
  static const quick = Duration(milliseconds: 170);
  static const transition = Duration(milliseconds: 280);
  static const rebound = Cubic(.34, 1.56, .64, 1);

  static bool isForeground(AppLifecycleState? state) =>
      state == null || state == AppLifecycleState.resumed;

  static bool enabledOf(BuildContext context) =>
      !MediaQuery.disableAnimationsOf(context) &&
      TickerMode.valuesOf(context).enabled;

  static Duration durationOf(BuildContext context, Duration duration) =>
      enabledOf(context) ? duration : Duration.zero;

  static Widget fade(BuildContext context, double phase, Widget? child) =>
      Opacity(
        opacity: .76 + .24 * Curves.easeOut.transform(phase),
        child: child,
      );
}

typedef DesktopMotionBuilder =
    Widget Function(BuildContext context, double phase, Widget? child);

/// Plays once when a visible operation, selection or value changes.
class DesktopMotionCue extends StatefulWidget {
  const DesktopMotionCue({
    super.key,
    required this.trigger,
    required this.builder,
    this.duration = DesktopMotion.transition,
    this.delay = Duration.zero,
    this.child,
  });

  final Object? trigger;
  final DesktopMotionBuilder builder;
  final Duration duration, delay;
  final Widget? child;

  @override
  State<DesktopMotionCue> createState() => _DesktopMotionCueState();
}

class _DesktopMotionCueState extends State<DesktopMotionCue>
    with SingleTickerProviderStateMixin {
  late final _motion = AnimationController(vsync: this, value: 1);
  bool _enabled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _enabled = DesktopMotion.enabledOf(context);
    if (!_enabled && _motion.isAnimating) _motion.value = 1;
  }

  @override
  void didUpdateWidget(DesktopMotionCue oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.trigger != widget.trigger) _play();
  }

  void _play() {
    if (!_enabled || widget.trigger == null) {
      if (_motion.isAnimating) _motion.value = 1;
      return;
    }
    _motion
      ..duration = widget.duration + widget.delay
      ..forward(from: 0);
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final start =
        widget.delay.inMicroseconds /
        (widget.duration + widget.delay).inMicroseconds;
    final interval = Interval(start, 1);
    return AnimatedBuilder(
      animation: _motion,
      child: widget.child,
      builder: (context, child) =>
          widget.builder(context, interval.transform(_motion.value), child),
    );
  }
}

/// A loop that consumes frames only while its business state is active.
class DesktopMotionLoop extends StatefulWidget {
  const DesktopMotionLoop({
    super.key,
    required this.active,
    required this.duration,
    required this.builder,
    required this.child,
  });

  final bool active;
  final Duration duration;
  final DesktopMotionBuilder builder;
  final Widget child;

  @override
  State<DesktopMotionLoop> createState() => _DesktopMotionLoopState();
}

class _DesktopMotionLoopState extends State<DesktopMotionLoop>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final _motion = AnimationController(vsync: this);
  late bool _foreground;
  bool _enabled = false;
  bool _reduced = false;

  @override
  void initState() {
    super.initState();
    final binding = WidgetsBinding.instance;
    _foreground = DesktopMotion.isForeground(binding.lifecycleState);
    binding.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = DesktopMotion.isForeground(state);
    _sync();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = MediaQuery.disableAnimationsOf(context);
    _enabled = TickerMode.valuesOf(context).enabled;
    _sync();
  }

  @override
  void didUpdateWidget(DesktopMotionLoop oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active ||
        oldWidget.duration != widget.duration) {
      _sync();
    }
  }

  void _sync() {
    if (!widget.active || _reduced) {
      if (_motion.isAnimating || _motion.value != 0) _motion.value = 0;
    } else if (!_foreground || !_enabled) {
      _motion.stop(canceled: false);
    } else if (!_motion.isAnimating || _motion.duration != widget.duration) {
      _motion
        ..duration = widget.duration
        ..repeat();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: AnimatedBuilder(
      animation: _motion,
      child: widget.child,
      builder: (context, child) =>
          widget.builder(context, _motion.value, child),
    ),
  );
}
