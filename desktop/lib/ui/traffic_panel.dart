import 'dart:async';
import 'dart:math' as math;

import 'package:ackwrap_ui/ackwrap_ui.dart';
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
    this.proxyPort,
    this.groupCount,
  });

  final DashboardApi? source;
  final bool running;
  final DashboardConnections? snapshot;
  final bool snapshotUnavailable;
  final int? proxyPort, groupCount;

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
    final t = AckwrapTokens.of(context);
    final point = _samples.lastOrNull;
    final snapshot = widget.snapshot;
    final phase = !widget.running
        ? '核心未运行'
        : widget.source == null
        ? '统计不可用'
        : _interrupted
        ? '实时流量断开'
        : widget.snapshotUnavailable
        ? '统计不可用'
        : point == null
        ? '正在连接'
        : '实时更新';
    final stats = [
      (
        '上传',
        formatDashboardBytes(point?.up, rate: true),
        [for (final sample in _samples) sample.up],
      ),
      (
        '下载',
        formatDashboardBytes(point?.down, rate: true),
        [for (final sample in _samples) sample.down],
      ),
      ('上传总量', formatDashboardBytes(snapshot?.uploadBytes), const <int>[]),
      ('下载总量', formatDashboardBytes(snapshot?.downloadBytes), const <int>[]),
      ('活动连接', snapshot?.activeCount.toString() ?? '—', const <int>[]),
      (
        'Ackwrap Go 内存',
        formatDashboardBytes(snapshot?.memoryBytes),
        const <int>[],
      ),
      ('策略组', widget.groupCount?.toString() ?? '—', const <int>[]),
      ('代理端口', widget.proxyPort?.toString() ?? '—', const <int>[]),
    ];
    return Padding(
      padding: const EdgeInsets.all(17),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final scale = MediaQuery.textScalerOf(context);
          final columns = constraints.maxWidth >= scale.scale(195) ? 4 : 2;
          final wideGrid = constraints.maxWidth >= scale.scale(300);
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
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 8,
                    children: [
                      const Icon(Icons.speed_rounded, size: 15),
                      Text('运行统计', style: theme.textTheme.titleSmall),
                    ],
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 4,
                    children: [
                      Icon(
                        Icons.monitor_heart_outlined,
                        size: 12,
                        color: phase == '实时更新' ? t.success : t.warning,
                      ),
                      Text(
                        phase,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: phase == '实时更新' ? t.success : t.warning,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              Column(
                spacing: 8,
                children: [
                  for (var start = 0; start < stats.length; start += columns)
                    IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: 8,
                        children: [
                          for (final (label, value, trend)
                              in stats.skip(start).take(columns))
                            Expanded(
                              child: _StatTile(
                                label: label,
                                value: value,
                                trend: trend,
                                height: wideGrid || start == 0 ? 76 : 97,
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

class _StatTile extends StatelessWidget {
  const _StatTile({
    required this.label,
    required this.value,
    required this.trend,
    required this.height,
  });

  final String label, value;
  final List<int> trend;
  final double height;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final t = AckwrapTokens.of(context);
    final scaled = MediaQuery.textScalerOf(context).scale(14) > 14;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: t.inset,
        borderRadius: BorderRadius.circular(t.dark ? t.radiusSmall : 16),
      ),
      child: Stack(
        children: [
          if (trend.length >= 2)
            Positioned(
              left: 5,
              right: 5,
              bottom: 4,
              height: 18,
              child: IgnorePointer(
                child: RepaintBoundary(
                  child: CustomPaint(
                    painter: _Sparkline(trend, t.accent, Colors.transparent),
                  ),
                ),
              ),
            ),
          ConstrainedBox(
            constraints: BoxConstraints(minHeight: height),
            child: Padding(
              // The measured four-tile row must keep a 5-digit port on one
              // line even when the statistics card is only 243 px wide.
              padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 6),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                spacing: 8,
                children: [
                  Text(
                    label,
                    textAlign: TextAlign.center,
                    maxLines: scaled ? null : 3,
                    overflow: scaled ? null : TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: t.secondary,
                      letterSpacing: 0,
                      height: 1.25,
                    ),
                  ),
                  Text(
                    value,
                    textAlign: TextAlign.center,
                    maxLines: scaled ? null : 2,
                    overflow: scaled ? null : TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontSize: 14,
                      height: 1.2,
                      letterSpacing: -.35,
                      fontWeight: FontWeight.w700,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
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
