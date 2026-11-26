import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

import '../management_api.dart';

const _window = 60;

class TrafficPanel extends StatefulWidget {
  const TrafficPanel({
    super.key,
    required this.source,
    required this.running,
    required this.tileHeight,
  });

  final DashboardApi? source;
  final bool running;
  final double tileHeight;

  @override
  State<TrafficPanel> createState() => _TrafficPanelState();
}

class _TrafficPanelState extends State<TrafficPanel> {
  StreamSubscription<TrafficSample>? _stream;
  Timer? _timer;
  List<TrafficSample> _samples = const [];
  int _generation = 0;
  bool _interrupted = false;

  @override
  void initState() {
    super.initState();
    _connect();
  }

  @override
  void didUpdateWidget(covariant TrafficPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.source, widget.source) ||
        oldWidget.running != widget.running) {
      _disconnect();
      _samples = const [];
      _interrupted = false;
      _connect();
    }
  }

  void _connect() {
    final source = widget.source;
    if (source == null || !widget.running) return;
    final generation = ++_generation;
    bool current() => mounted && generation == _generation;

    void retry() {
      if (!current()) return;
      _disconnect();
      setState(() {
        _interrupted = true;
        // Never connect chart points across a gap in measurements.
        _samples = const [];
      });
      _timer = Timer(const Duration(seconds: 5), _connect);
    }

    void awaitSample() {
      _timer?.cancel();
      _timer = Timer(const Duration(seconds: 8), retry);
    }

    awaitSample();
    _stream = source.traffic().listen(
      (sample) {
        if (!current()) return;
        awaitSample();
        setState(() {
          _samples = List.unmodifiable([
            ..._samples.skip(math.max(0, _samples.length - _window + 1)),
            sample,
          ]);
          _interrupted = false;
        });
      },
      onError: (Object _, StackTrace _) => retry(),
      onDone: retry,
    );
  }

  void _disconnect() {
    _generation++;
    _timer?.cancel();
    _timer = null;
    if (_stream case final stream?) unawaited(stream.cancel());
    _stream = null;
  }

  @override
  void dispose() {
    _disconnect();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final point = _samples.lastOrNull;
    final phase = !widget.running
        ? '未运行'
        : widget.source == null
        ? '不可用'
        : _interrupted
        ? '正在重连'
        : '等待采样';
    return Semantics(
      label: '实时流量',
      container: true,
      child: LayoutBuilder(
        builder: (context, constraints) {
          Widget tile({required bool upload}) => SizedBox(
            height: widget.tileHeight,
            child: _TrafficTile(
              label: upload ? '上传' : '下载',
              icon: upload
                  ? Icons.arrow_upward_rounded
                  : Icons.arrow_downward_rounded,
              color: upload
                  ? Color.lerp(colors.primary, colors.onSurfaceVariant, .35)!
                  : colors.primary,
              rate: upload ? point?.up : point?.down,
              series: [
                for (final sample in _samples) upload ? sample.up : sample.down,
              ],
              placeholder: upload ? phase : '最近 60 个采样',
            ),
          );
          final upload = tile(upload: true);
          final download = tile(upload: false);
          if (constraints.maxWidth < 264) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [upload, const SizedBox(height: 12), download],
            );
          }
          return Row(
            children: [
              Expanded(child: upload),
              const SizedBox(width: 12),
              Expanded(child: download),
            ],
          );
        },
      ),
    );
  }
}

class _TrafficTile extends StatelessWidget {
  const _TrafficTile({
    required this.label,
    required this.icon,
    required this.rate,
    required this.series,
    required this.color,
    required this.placeholder,
  });

  final String label;
  final IconData icon;
  final int? rate;
  final List<int> series;
  final Color color;
  final String placeholder;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final peak = series.fold(0, (largest, sample) => math.max(largest, sample));
    final (amount, unit) = rate == null ? ('—', '') : _formatRate(rate!);
    final (peakAmount, peakUnit) = _formatRate(peak);
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: 57,
            child: IgnorePointer(
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: _SpeedSparkline(series, color, peak),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 14, 12, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(icon, size: 17, color: color),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(label, style: theme.textTheme.labelLarge),
                    ),
                  ],
                ),
                const SizedBox(height: 5),
                Text.rich(
                  TextSpan(
                    text: amount,
                    children: [
                      if (unit.isNotEmpty)
                        TextSpan(
                          text: ' $unit',
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.headlineMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  rate == null ? placeholder : '峰值 $peakAmount $peakUnit',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

(String, String) _formatRate(int bytes) {
  if (bytes < 1024) return ('$bytes', 'B/s');
  if (bytes < 1024 * 1024) return ((bytes / 1024).toStringAsFixed(1), 'KiB/s');
  return ((bytes / (1024 * 1024)).toStringAsFixed(1), 'MiB/s');
}

class _SpeedSparkline extends CustomPainter {
  const _SpeedSparkline(this.samples, this.color, this.peak);

  final List<int> samples;
  final Color color;
  final int peak;

  @override
  void paint(Canvas canvas, Size size) {
    if (peak == 0 || size.width < 2 || size.height < 2) return;
    final bottom = size.height;
    final span = size.height - 14;
    final points = [
      for (final (index, sample) in samples.indexed)
        Offset(
          size.width * (_window - samples.length + index) / (_window - 1),
          bottom - 2 - span * (sample / peak),
        ),
    ];
    if (points.length == 1) {
      canvas.drawCircle(
        Offset(size.width - 2, points.single.dy),
        2,
        Paint()..color = color,
      );
      return;
    }
    final line = Path()..moveTo(points.first.dx, points.first.dy);
    for (var i = 1; i < points.length; i++) {
      final start = points[i - 1];
      final end = points[i];
      final middle = (start.dx + end.dx) / 2;
      line.cubicTo(middle, start.dy, middle, end.dy, end.dx, end.dy);
    }
    final area = Path.from(line)
      ..lineTo(points.last.dx, bottom)
      ..lineTo(points.first.dx, bottom)
      ..close();
    canvas.drawPath(area, Paint()..color = color.withValues(alpha: .13));
    canvas.drawPath(
      line,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.7
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_SpeedSparkline oldDelegate) =>
      color != oldDelegate.color ||
      peak != oldDelegate.peak ||
      !listEquals(samples, oldDelegate.samples);
}
