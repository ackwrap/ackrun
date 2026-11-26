import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../management_api.dart';
import 'shared.dart';

const _window = 60;

class TrafficPanel extends StatefulWidget {
  const TrafficPanel({super.key, required this.source, required this.running});

  final DashboardApi? source;
  final bool running;

  @override
  State<TrafficPanel> createState() => _TrafficPanelState();
}

class _TrafficPanelState extends State<TrafficPanel> {
  StreamSubscription<TrafficSample>? _stream;
  Timer? _timer;
  List<TrafficSample> _samples = const [];
  int _generation = 0;
  bool _live = false;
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
      _live = false;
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
        _live = false;
        _interrupted = true;
        // Do not connect points across an unknown time interval.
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
          _live = true;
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
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final down = dark ? const Color(0xff9bbafb) : const Color(0xff426ef0);
    final up = dark ? const Color(0xff75e8ce) : const Color(0xff07816b);
    final point = _live ? _samples.lastOrNull : null;
    final peak = _samples.fold(0, (peak, sample) {
      return math.max(peak, math.max(sample.up, sample.down));
    });
    final ceiling = math.max(1024, peak * 1.12).toDouble();
    final label = _live
        ? '实时'
        : !widget.running
        ? '未运行'
        : widget.source == null
        ? '不可用'
        : _interrupted
        ? '正在重连'
        : '等待采样';
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(17, 15, 17, 13),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '实时流量',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                StatusPill(
                  label: label,
                  icon: _live ? Icons.circle : Icons.circle_outlined,
                  highlight: _live,
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 22,
              runSpacing: 5,
              children: [
                _Rate(label: '下载', rate: point?.down, color: down),
                _Rate(label: '上传', rate: point?.up, color: up),
              ],
            ),
            const SizedBox(height: 8),
            SizedBox(
              height: 100,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: RepaintBoundary(
                      child: CustomPaint(
                        painter: _TrafficChart(
                          samples: _samples,
                          ceiling: ceiling,
                          grid: colors.outlineVariant,
                          download: down,
                          upload: up,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 7),
                  Column(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        _rate(ceiling.round()),
                        style: theme.textTheme.labelSmall,
                      ),
                      Text('0', style: theme.textTheme.labelSmall),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 5),
            Text(
              '最近 60 个采样 · 字节/秒',
              style: theme.textTheme.labelSmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Rate extends StatelessWidget {
  const _Rate({required this.label, required this.rate, required this.color});

  final String label;
  final int? rate;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.circle, size: 7, color: color),
            const SizedBox(width: 5),
            Text(label, style: theme.textTheme.labelSmall),
          ],
        ),
        Text(
          rate == null ? '—' : _rate(rate!),
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w700,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}

String _rate(int bytes) {
  if (bytes < 1024) return '$bytes B/s';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KiB/s';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MiB/s';
}

class _TrafficChart extends CustomPainter {
  const _TrafficChart({
    required this.samples,
    required this.ceiling,
    required this.grid,
    required this.download,
    required this.upload,
  });

  final List<TrafficSample> samples;
  final double ceiling;
  final Color grid;
  final Color download;
  final Color upload;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width < 2 || size.height < 2) return;
    final bottom = size.height - 4;
    const top = 4.0;
    final gridPaint = Paint()..color = grid;
    for (var i = 0; i <= 3; i++) {
      final y = top + (bottom - top) * (i / 3);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }
    if (samples.isEmpty) return;
    void series(Color color, int Function(TrafficSample) value) {
      final points = [
        for (var i = 0; i < samples.length; i++)
          Offset(
            3 +
                (size.width - 6) *
                    (_window - samples.length + i) /
                    (_window - 1),
            bottom -
                (bottom - top) * (value(samples[i]) / ceiling).clamp(0.0, 1.0),
          ),
      ];
      final path = Path()..addPolygon(points, false);
      final shade = Path.from(path)
        ..lineTo(points.last.dx, bottom)
        ..lineTo(points.first.dx, bottom)
        ..close();
      canvas.drawPath(
        shade,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              color.withValues(alpha: .24),
              color.withValues(alpha: .04),
            ],
          ).createShader(Offset.zero & size),
      );
      canvas.drawPath(
        path,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..strokeJoin = StrokeJoin.round,
      );
      canvas.drawCircle(points.last, 2.5, Paint()..color = color);
    }

    series(download, (sample) => sample.down);
    series(upload, (sample) => sample.up);
  }

  @override
  bool shouldRepaint(_TrafficChart oldDelegate) =>
      !identical(samples, oldDelegate.samples) ||
      grid != oldDelegate.grid ||
      download != oldDelegate.download ||
      upload != oldDelegate.upload;
}
