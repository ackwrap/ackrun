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
    required this.groupCount,
    required this.proxyPort,
  });

  final DashboardApi? source;
  final bool running;
  final DashboardConnections? snapshot;
  final bool snapshotUnavailable;
  final int? groupCount, proxyPort;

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
    final live = phase == '实时更新';
    final items = [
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
      ('上传总量', formatDashboardBytes(snapshot?.uploadBytes), null),
      ('下载总量', formatDashboardBytes(snapshot?.downloadBytes), null),
      ('活动连接', snapshot?.activeCount.toString() ?? '—', null),
      ('Ackwrap Go 内存', formatDashboardBytes(snapshot?.memoryBytes), null),
      ('策略组', widget.groupCount?.toString() ?? '—', null),
      ('代理端口', widget.proxyPort?.toString() ?? '—', null),
    ];
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.speed_rounded,
                      size: 18,
                      color: colors.onSurfaceVariant,
                    ),
                    const SizedBox(width: 7),
                    Text(
                      '运行统计',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
                Text(
                  phase,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: live
                        ? colors.onSecondaryContainer
                        : colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            LayoutBuilder(
              builder: (context, constraints) {
                final scale = MediaQuery.textScalerOf(context).scale(12) / 12;
                final columns = constraints.maxWidth >= 345 * scale ? 4 : 2;
                final width =
                    (constraints.maxWidth - (columns - 1) * 7) / columns;
                return Wrap(
                  spacing: 7,
                  runSpacing: 7,
                  children: [
                    for (final (label, value, trend) in items)
                      SizedBox(
                        width:
                            width -
                            .01, // Avoid wrapping an extra tile on a rounded fraction.
                        child: _StatTile(
                          label: label,
                          value: value,
                          trend: trend,
                        ),
                      ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _StatTile extends StatelessWidget {
  const _StatTile({
    required this.label,
    required this.value,
    required this.trend,
  });

  final String label, value;
  final List<int>? trend;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: ColoredBox(
        color: colors.surfaceContainer,
        child: Stack(
          fit: StackFit.passthrough,
          children: [
            if (trend case final samples? when samples.isNotEmpty)
              Positioned(
                bottom: 0,
                left: 0,
                right: 0,
                height: 23,
                child: RepaintBoundary(
                  child: CustomPaint(
                    painter: _Sparkline(samples, colors.primary),
                  ),
                ),
              ),
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 61),
              child: Center(
                widthFactor: 1,
                heightFactor: 1,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: 8,
                    horizontal: 3,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        value,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelLarge?.copyWith(
                          fontWeight: FontWeight.w700,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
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
  const _Sparkline(this.samples, this.color);

  final List<int> samples;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final peak = samples.reduce(math.max);
    if (peak == 0 || samples.length < 2) return;
    final path = Path();
    for (final (index, sample) in samples.indexed) {
      final x = size.width * (_window - samples.length + index) / (_window - 1);
      final y = size.height - 1 - (size.height - 5) * sample / peak;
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
      color != oldDelegate.color || !listEquals(samples, oldDelegate.samples);
}
