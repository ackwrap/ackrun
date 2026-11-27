import 'dart:async';
import 'dart:math' as math;

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

import '../management_api.dart';

const _window = 60;
const _tileGap = 8.0;

String formatDashboardBytes(int? bytes, {bool rate = false}) {
  if (bytes == null) return '--';
  const units = ['B', 'KB', 'MB', 'GB', 'TB', 'PB', 'EB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  final rounded = (value * 100).round() / 100;
  final number = rounded == rounded.truncate()
      ? rounded.truncate().toString()
      : rounded.toString();
  return '$number ${units[unit]}${rate ? '/s' : ''}';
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
    final counts = [
      ('活动连接', snapshot?.activeCount.toString() ?? '--'),
      ('内存占用', formatDashboardBytes(snapshot?.memoryBytes)),
      ('策略组', widget.groupCount?.toString() ?? '--'),
      ('代理端口', widget.proxyPort?.toString() ?? '--'),
    ];
    return Padding(
      padding: t.dark
          ? const EdgeInsets.all(17)
          : const EdgeInsets.symmetric(horizontal: 13, vertical: 12),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final scale = MediaQuery.textScalerOf(context);
          final columns = constraints.maxWidth >= scale.scale(208) ? 4 : 2;
          final countGap = t.dark ? _tileGap : 4.0;
          final tileWidth =
              (constraints.maxWidth - countGap * (columns - 1)) / columns - .01;
          final cat = !t.dark && constraints.maxWidth >= scale.scale(195);
          final heading = Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 3,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 8,
                children: [
                  Icon(
                    Icons.speed_rounded,
                    color: t.dark ? null : t.accent,
                    size: 15,
                  ),
                  Text(
                    '运行统计',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontSize: t.dark ? null : 15,
                      fontWeight: t.dark ? null : FontWeight.w700,
                    ),
                  ),
                ],
              ),
              if (phase != '实时更新')
                Text(
                  phase,
                  style: theme.textTheme.bodySmall?.copyWith(color: t.warning),
                ),
            ],
          );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: t.dark ? 12 : 6,
            children: [
              if (t.dark)
                heading
              else
                ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 25),
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Padding(
                        padding: EdgeInsetsDirectional.only(end: cat ? 46 : 0),
                        child: heading,
                      ),
                      if (cat)
                        const PositionedDirectional(
                          end: 1,
                          bottom: -9,
                          child: AckwrapCreamSticker(
                            CreamSticker.wavingCat,
                            width: 57,
                          ),
                        ),
                    ],
                  ),
                ),
              Row(
                spacing: _tileGap,
                children: [
                  Expanded(
                    child: _RateTile(
                      label: '上传',
                      value: formatDashboardBytes(point?.up, rate: true),
                      total: snapshot?.uploadBytes,
                      trend: [for (final sample in _samples) sample.up],
                      color: t.dark ? const Color(0xffff9c52) : t.amber,
                      bird: !t.dark && constraints.maxWidth >= scale.scale(222),
                    ),
                  ),
                  Expanded(
                    child: _RateTile(
                      label: '下载',
                      value: formatDashboardBytes(point?.down, rate: true),
                      total: snapshot?.downloadBytes,
                      trend: [for (final sample in _samples) sample.down],
                      color: t.download,
                    ),
                  ),
                ],
              ),
              Wrap(
                spacing: countGap,
                runSpacing: countGap,
                children: [
                  for (final (label, value) in counts)
                    SizedBox(
                      width: tileWidth,
                      child: _CountTile(label: label, value: value),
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
    required this.total,
    required this.color,
    this.bird = false,
  });

  final String label, value;
  final List<int> trend;
  final int? total;
  final Color color;
  final bool bird;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final t = AckwrapTokens.of(context);
    final parts = value.split(' ');
    final tile = ClipRRect(
      borderRadius: BorderRadius.circular(t.radiusMedium),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: t.dark ? t.inset : null,
          gradient: t.dark
              ? null
              : LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [t.inset, const Color(0xfffbf8ee)],
                ),
        ),
        child: Stack(
          children: [
            if (trend.length >= 2)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: t.dark ? 42 : 61,
                child: IgnorePointer(
                  child: RepaintBoundary(
                    child: CustomPaint(
                      painter: _Sparkline(trend, color, trim: !t.dark),
                    ),
                  ),
                ),
              ),
            if (bird)
              const PositionedDirectional(
                end: 15,
                bottom: 33,
                child: AckwrapCreamSticker(CreamSticker.bird, width: 25),
              ),
            ConstrainedBox(
              constraints: BoxConstraints(minHeight: t.dark ? 108 : 126),
              child: Padding(
                padding: t.dark
                    ? const EdgeInsets.fromLTRB(10, 10, 10, 42)
                    : const EdgeInsets.fromLTRB(7, 7, 7, 61),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      label,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: t.tertiary,
                      ),
                    ),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: AlignmentDirectional.centerStart,
                      child: Text.rich(
                        TextSpan(
                          text: parts.first,
                          children: [
                            if (parts.length > 1)
                              TextSpan(
                                text: ' ${parts.last}',
                                style: TextStyle(
                                  fontSize: t.dark ? 13 : 14,
                                  color: t.dark ? t.secondary : t.text,
                                ),
                              ),
                          ],
                        ),
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontSize: t.dark ? 21 : 24,
                          height: 1.15,
                          fontWeight: FontWeight.w700,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
    return total == null
        ? tile
        : Tooltip(
            message: '$label总量：${formatDashboardBytes(total)}',
            child: tile,
          );
  }
}

class _CountTile extends StatelessWidget {
  const _CountTile({required this.label, required this.value});

  final String label, value;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context);
    final content = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 54),
      child: Padding(
        padding: t.dark
            ? const EdgeInsets.symmetric(horizontal: 4, vertical: 6)
            : const EdgeInsets.fromLTRB(7, 9, 7, 5),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                label,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: t.dark ? t.tertiary : t.text,
                ),
              ),
            ),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                value,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ],
        ),
      ),
    );
    return t.dark
        ? DecoratedBox(
            decoration: BoxDecoration(
              color: t.inset,
              borderRadius: BorderRadius.circular(t.radiusSmall),
            ),
            child: content,
          )
        : Stack(
            fit: StackFit.passthrough,
            children: [
              Positioned.fill(
                child: LayoutBuilder(
                  builder: (_, size) => AckwrapCreamSticker(
                    CreamSticker.catBadge,
                    width: size.maxWidth,
                    height: size.maxHeight,
                  ),
                ),
              ),
              content,
            ],
          );
  }
}

class _Sparkline extends CustomPainter {
  const _Sparkline(this.samples, this.color, {required this.trim});

  final List<int> samples;
  final Color color;
  final bool trim;

  @override
  void paint(Canvas canvas, Size size) {
    if (samples.length < 2) return;
    final peak = math.max(1, samples.reduce(math.max));
    final step = size.width / (samples.length - 1);
    final baseline = size.height - 3;
    final path = Path();
    var lastY = baseline;
    for (final (index, sample) in samples.indexed) {
      final x = step * index;
      final y = baseline - (size.height - 6) * sample / peak;
      if (index == 0) {
        path.moveTo(x, y);
      } else {
        final mid = x - step / 2;
        path.cubicTo(mid, lastY, mid, y, x, y);
      }
      lastY = y;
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
          colors: [color.withValues(alpha: .48), color.withValues(alpha: .07)],
        ).createShader(Offset.zero & size),
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4,
    );
    if (trim) {
      final ink = Paint()..color = color.withValues(alpha: .8);
      for (final metric in path.computeMetrics()) {
        for (var distance = 2.0; distance < metric.length; distance += 4) {
          final point = metric.getTangentForOffset(distance)!.position;
          canvas.drawCircle(point.translate(0, -3), .6, ink);
        }
      }
    }
  }

  @override
  bool shouldRepaint(_Sparkline oldDelegate) =>
      trim != oldDelegate.trim ||
      color != oldDelegate.color ||
      !listEquals(samples, oldDelegate.samples);
}
