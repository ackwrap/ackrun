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
      ('活动连接', snapshot?.activeCount.toString() ?? '--', const <int>[]),
      (
        'Ackwrap Go 内存',
        formatDashboardBytes(snapshot?.memoryBytes),
        const <int>[],
      ),
      ('策略组', widget.groupCount?.toString() ?? '--', const <int>[]),
      ('代理端口', widget.proxyPort?.toString() ?? '--', const <int>[]),
    ];
    return Padding(
      padding: const EdgeInsets.all(17),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final scale = MediaQuery.textScalerOf(context);
          final columns = switch (constraints.maxWidth) {
            final width when width >= scale.scale(195) => 4,
            final width when width >= scale.scale(115) => 2,
            _ => 1,
          };
          final tileWidth =
              (constraints.maxWidth - _tileGap * (columns - 1)) / columns;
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
                spacing: _tileGap,
                children: [
                  for (var start = 0; start < stats.length; start += columns)
                    Table(
                      // Measure wrapped text at its column width before
                      // stretching every box to the tallest tile in the row.
                      defaultVerticalAlignment:
                          TableCellVerticalAlignment.intrinsicHeight,
                      columnWidths: {
                        for (var i = 1; i < columns * 2 - 1; i += 2)
                          i: const FixedColumnWidth(_tileGap),
                      },
                      children: [
                        TableRow(
                          children: [
                            for (var i = 0; i < columns; i++) ...[
                              if (i > 0) const SizedBox.shrink(),
                              _StatTile(
                                label: stats[start + i].$1,
                                value: stats[start + i].$2,
                                trend: stats[start + i].$3,
                                width: tileWidth,
                              ),
                            ],
                          ],
                        ),
                      ],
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
    required this.width,
  });

  final String label, value;
  final List<int> trend;
  final double width;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final t = AckwrapTokens.of(context);
    final labelStyle = theme.textTheme.labelSmall!.copyWith(
      fontWeight: FontWeight.w400,
      letterSpacing: 0,
      height: 1.5,
      color: t.secondary,
    );
    final valueStyle = theme.textTheme.titleSmall!.copyWith(
      fontSize: 14,
      height: 4 / 3,
      letterSpacing: -.35,
      fontWeight: FontWeight.w700,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    double textWidth(String text, TextStyle style, {bool longestWord = false}) {
      final painter = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: direction,
        textScaler: scaler,
      )..layout();
      final extent = longestWord
          ? painter.minIntrinsicWidth
          : painter.maxIntrinsicWidth;
      painter.dispose();
      return extent.ceilToDouble();
    }

    // Leave the browser's gutter (8px padding + 1px border per side), but let
    // a whole word or number borrow part of it instead of splitting the token.
    double available(double wordWidth) =>
        math.min(width, math.max(width - 18, wordWidth));

    final labelWidth = textWidth(label, labelStyle, longestWord: true);
    final shorten = label == 'Ackwrap Go 内存' && labelWidth > width;
    final shownLabel = shorten ? 'Go 内存' : label;
    final labelText = SizedBox(
      width: available(
        shorten
            ? textWidth(shownLabel, labelStyle, longestWord: true)
            : labelWidth,
      ),
      child: Text(shownLabel, textAlign: TextAlign.center, style: labelStyle),
    );
    final words = value.split(' ');
    final valueWidth = words
        .map((word) => textWidth(word, valueStyle))
        .reduce(math.max);
    final valueText = valueWidth <= width
        ? SizedBox(
            width: available(valueWidth),
            child: Text(
              value,
              textAlign: TextAlign.center,
              style: valueStyle,
              softWrap: words.length > 1,
            ),
          )
        // A long number at extreme zoom may not fit even with zero padding.
        // Fit each token without splitting it, and announce the full value.
        : Semantics(
            label: value,
            excludeSemantics: true,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final word in words)
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(word, style: valueStyle),
                  ),
              ],
            ),
          );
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
            constraints: const BoxConstraints(minHeight: 76),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 9),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                spacing: 8,
                children: [
                  if (shorten)
                    Tooltip(
                      message: label,
                      child: ExcludeSemantics(child: labelText),
                    )
                  else
                    labelText,
                  valueText,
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
