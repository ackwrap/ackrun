import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

import '../management_api.dart';

const _window = 60;

String formatDashboardBytes(int? bytes, {bool rate = false}) {
  if (bytes == null) return '—';
  const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB', 'PiB', 'EiB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return '${value.toStringAsFixed(unit == 0 ? 0 : 1)} ${units[unit]}${rate ? '/s' : ''}';
}

class TrafficPanel extends StatefulWidget {
  const TrafficPanel({
    super.key,
    required this.source,
    required this.running,
    required this.snapshot,
    required this.snapshotUnavailable,
  });

  final DashboardApi? source;
  final bool running;
  final DashboardConnections? snapshot;
  final bool snapshotUnavailable;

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
        // Don't draw a line across an interval where no samples arrived.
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
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final point = _samples.lastOrNull;
    final snapshot = widget.snapshot;
    final phase = !widget.running
        ? '核心未运行'
        : widget.source == null
        ? '统计不可用'
        : _interrupted
        ? '正在重连'
        : widget.snapshotUnavailable
        ? '部分统计不可用'
        : point == null
        ? '等待采样'
        : '实时更新';
    final totals = [
      ('上传总量', formatDashboardBytes(snapshot?.uploadBytes)),
      ('下载总量', formatDashboardBytes(snapshot?.downloadBytes)),
      ('活动连接', snapshot?.activeCount.toString() ?? '—'),
      ('Ackwrap Go 内存', formatDashboardBytes(snapshot?.memoryBytes)),
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 15, 16, 14),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final scale = MediaQuery.textScalerOf(context);
          final rateColumns = constraints.maxWidth >= scale.scale(245) ? 2 : 1;
          final detailColumns = constraints.maxWidth >= scale.scale(420)
              ? 4
              : constraints.maxWidth >= scale.scale(220)
              ? 2
              : 1;
          final rateWidth =
              (constraints.maxWidth - (rateColumns - 1) * 12) / rateColumns;
          final detailWidth =
              (constraints.maxWidth - (detailColumns - 1) * 10) / detailColumns;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: [
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 10,
                runSpacing: 3,
                children: [
                  Text(
                    '流量与连接',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    phase,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: phase == '实时更新'
                          ? colors.onSecondaryContainer
                          : colors.outline,
                    ),
                  ),
                ],
              ),
              Wrap(
                spacing: 12,
                runSpacing: 9,
                children: [
                  for (final (label, rate, samples, color, icon) in [
                    (
                      '上传',
                      point?.up,
                      [for (final sample in _samples) sample.up],
                      colors.primary,
                      Icons.north_east_rounded,
                    ),
                    (
                      '下载',
                      point?.down,
                      [for (final sample in _samples) sample.down],
                      colors.onSecondaryContainer,
                      Icons.south_west_rounded,
                    ),
                  ])
                    SizedBox(
                      width: rateWidth - .01,
                      child: _RateTile(
                        label: label,
                        value: formatDashboardBytes(rate, rate: true),
                        trend: samples,
                        color: color,
                        icon: icon,
                      ),
                    ),
                ],
              ),
              Wrap(
                spacing: 10,
                runSpacing: 7,
                children: [
                  for (final (label, value) in totals)
                    SizedBox(
                      width: detailWidth - .01,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 2,
                        children: [
                          Text(
                            label,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colors.outline,
                            ),
                          ),
                          Text(
                            value,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}

class _RateTile extends StatelessWidget {
  const _RateTile({
    required this.label,
    required this.value,
    required this.trend,
    required this.color,
    required this.icon,
  });

  final String label, value;
  final List<int> trend;
  final Color color;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(11, 8, 11, 7),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 2,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 5,
              children: [
                Icon(icon, color: color, size: 14),
                Flexible(
                  child: Text(
                    label,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
            Text(
              value,
              style: theme.textTheme.headlineSmall?.copyWith(
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            RepaintBoundary(
              child: SizedBox(
                width: double.infinity,
                height: 18,
                child: CustomPaint(
                  painter: _Sparkline(trend, color, colors.outlineVariant),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Sparkline extends CustomPainter {
  const _Sparkline(this.samples, this.color, this.grid);

  final List<int> samples;
  final Color color, grid;

  @override
  void paint(Canvas canvas, Size size) {
    final baseline = size.height - 1;
    canvas.drawLine(
      Offset(0, baseline),
      Offset(size.width, baseline),
      Paint()..color = grid,
    );
    if (samples.length < 2) return;
    final peak = samples.reduce(math.max);
    final path = Path();
    for (final (index, sample) in samples.indexed) {
      final x = size.width * (_window - samples.length + index) / (_window - 1);
      final y = baseline - (peak == 0 ? 0 : (size.height - 4) * sample / peak);
      if (index == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = color.withValues(alpha: .53)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.35,
    );
  }

  @override
  bool shouldRepaint(_Sparkline oldDelegate) =>
      color != oldDelegate.color ||
      grid != oldDelegate.grid ||
      !listEquals(samples, oldDelegate.samples);
}
