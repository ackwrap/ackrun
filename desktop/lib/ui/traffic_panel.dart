import 'dart:async';
import 'dart:math' as math;

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/foundation.dart' show ValueListenable, listEquals;
import 'package:material_ui/material_ui.dart';

import '../management_api.dart';
import '../l10n/desktop_language.dart';
import 'desktop_motion.dart';

part 'traffic_sparkline.dart';

const _window = 32;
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
    this.windowVisibility,
  });

  final DashboardApi? source;
  final bool running;
  final DashboardConnections? snapshot;
  final bool snapshotUnavailable;
  final int? proxyPort, groupCount;
  final ValueListenable<bool>? windowVisibility;

  @override
  State<TrafficPanel> createState() => _TrafficPanelState();
}

class _TrafficPanelState extends State<TrafficPanel> {
  StreamSubscription<TrafficSample>? _stream;
  Timer? _timer;
  List<TrafficSample> _samples = const [];
  int _generation = 0;
  int _sampleSequence = 0;
  bool _interrupted = false;

  @override
  void initState() {
    super.initState();
    // A hidden window may not get another frame until it is restored.
    widget.windowVisibility?.addListener(_visibilityChanged);
    _connect();
  }

  @override
  void didUpdateWidget(covariant TrafficPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.windowVisibility != widget.windowVisibility) {
      oldWidget.windowVisibility?.removeListener(_visibilityChanged);
      widget.windowVisibility?.addListener(_visibilityChanged);
    }
    if (!identical(oldWidget.source, widget.source) ||
        oldWidget.running != widget.running ||
        oldWidget.windowVisibility != widget.windowVisibility) {
      _resetStream();
    }
  }

  void _visibilityChanged() {
    if (!widget.windowVisibility!.value) {
      setState(_resetStream);
      return;
    }
    // Let the first frame apply any core or endpoint changes made in the tray.
    final generation = _generation;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && generation == _generation) _connect();
    });
  }

  void _resetStream() {
    _disconnect();
    _samples = const [];
    _interrupted = false;
    _connect();
  }

  void _connect() {
    final source = widget.source;
    if (source == null ||
        !widget.running ||
        widget.windowVisibility?.value == false) {
      return;
    }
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
          _sampleSequence++;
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
    widget.windowVisibility?.removeListener(_visibilityChanged);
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
        ? strings.coreNotRunning
        : widget.source == null
        ? strings.statisticsNotAvailable
        : _interrupted
        ? strings.realTimeTrafficDisconnected
        : widget.snapshotUnavailable
        ? strings.statisticsNotAvailable
        : point == null
        ? strings.connecting
        : null;
    final counts = [
      (
        strings.activeConnection,
        snapshot?.activeCount.toString() ?? '--',
        Icons.link_rounded,
        t.amber,
      ),
      (
        strings.memoryOccupancy,
        formatDashboardBytes(snapshot?.memoryBytes),
        Icons.memory_rounded,
        t.accent,
      ),
      (
        strings.proxyGroups,
        widget.groupCount?.toString() ?? '--',
        Icons.layers_outlined,
        t.success,
      ),
      (
        strings.proxyPort,
        widget.proxyPort?.toString() ?? '--',
        Icons.electrical_services_rounded,
        t.download,
      ),
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 12),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final scale = MediaQuery.textScalerOf(context);
          final chinese = desktopLocale.languageCode == 'zh';
          final fourColumnWidth = chinese ? 384.0 : 560.0;
          final columns = constraints.maxWidth >= scale.scale(fourColumnWidth)
              ? 4
              : 2;
          final inline =
              columns == 2 &&
              constraints.maxWidth >= scale.scale(chinese ? 240 : 400);
          const countGap = 6.0;
          final tileWidth =
              (constraints.maxWidth - countGap * (columns - 1)) / columns - .01;
          final cat = constraints.maxWidth >= scale.scale(195);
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
                  Icon(Icons.speed_rounded, color: t.accent, size: 15),
                  Flexible(
                    child: Text(
                      strings.runtimeStats,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              if (phase != null)
                Text(
                  phase,
                  style: theme.textTheme.bodySmall?.copyWith(color: t.warning),
                ),
            ],
          );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 6,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 25),
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Padding(
                      padding: EdgeInsetsDirectional.only(end: cat ? 62 : 0),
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
                      label: strings.upload,
                      value: formatDashboardBytes(point?.up, rate: true),
                      total: snapshot?.uploadBytes,
                      trend: [for (final sample in _samples) sample.up],
                      sequence: _sampleSequence,
                      color: t.amber,
                    ),
                  ),
                  Expanded(
                    child: _RateTile(
                      label: strings.download,
                      value: formatDashboardBytes(point?.down, rate: true),
                      total: snapshot?.downloadBytes,
                      trend: [for (final sample in _samples) sample.down],
                      sequence: _sampleSequence,
                      color: t.download,
                    ),
                  ),
                ],
              ),
              Wrap(
                spacing: countGap,
                runSpacing: countGap,
                children: [
                  for (final (label, value, icon, color) in counts)
                    SizedBox(
                      width: tileWidth,
                      child: _CountTile(
                        inline: inline,
                        label: label,
                        value: value,
                        icon: icon,
                        color: color,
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
    required this.sequence,
    required this.total,
    required this.color,
  });

  final String label, value;
  final List<int> trend;
  final int sequence;
  final int? total;
  final Color color;
  static const _chartHeight = 44.0;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final t = AckwrapTokens.of(context);
    final parts = value.split(' ');
    final tile = ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: t.glass
                ? [t.panelInset(context, strong: true), t.panelInset(context)]
                : [
                    t.dark
                        ? Color.alphaBlend(
                            t.accent.withValues(alpha: .07),
                            t.inset,
                          )
                        : t.inset,
                    t.dark ? t.inset : const Color(0xfffbf8ee),
                  ],
          ),
        ),
        child: Stack(
          children: [
            if (trend.length >= 2)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: _chartHeight,
                child: IgnorePointer(
                  child: RepaintBoundary(
                    child: _TrafficSparkline(
                      samples: trend,
                      sequence: sequence,
                      color: color,
                    ),
                  ),
                ),
              ),
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 100),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(7, 7, 7, _chartHeight),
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
                      child: _TrafficNumber(
                        value: value,
                        child: Text.rich(
                          TextSpan(
                            text: parts.first,
                            children: [
                              if (parts.length > 1)
                                TextSpan(
                                  text: ' ${parts.last}',
                                  style: TextStyle(fontSize: 14, color: t.text),
                                ),
                            ],
                          ),
                          style: theme.textTheme.titleLarge?.copyWith(
                            fontSize: 24,
                            height: 1.15,
                            fontWeight: FontWeight.w700,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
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
            message: strings.total3(
              label.toString(),
              (formatDashboardBytes(total)).toString(),
            ),
            child: tile,
          );
  }
}

class _TrafficNumber extends StatelessWidget {
  const _TrafficNumber({required this.value, required this.child});

  final String value;
  final Widget child;

  @override
  Widget build(BuildContext context) => DesktopMotionCue(
    trigger: value,
    duration: DesktopMotion.quick,
    builder: (context, phase, child) => Transform.translate(
      offset: Offset(0, 2 * (1 - Curves.easeOutCubic.transform(phase))),
      child: DesktopMotion.fade(context, phase, child),
    ),
    child: child,
  );
}

class _CountTile extends StatefulWidget {
  const _CountTile({
    required this.inline,
    required this.label,
    required this.value,
    required this.icon,
    required this.color,
  });

  final bool inline;
  final String label, value;
  final IconData icon;
  final Color color;

  @override
  State<_CountTile> createState() => _CountTileState();
}

class _CountTileState extends State<_CountTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context);
    final enabled = DesktopMotion.enabledOf(context);
    final borderColor = _hovered
        ? Color.alphaBlend(widget.color.withValues(alpha: .35), t.border)
        : t.border;
    final label = FittedBox(
      fit: BoxFit.scaleDown,
      alignment: AlignmentDirectional.centerStart,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 4,
        children: [
          Icon(widget.icon, size: 13, color: widget.color),
          Text(
            widget.label,
            style: theme.textTheme.labelSmall?.copyWith(color: t.secondary),
          ),
        ],
      ),
    );
    final value = FittedBox(
      fit: BoxFit.scaleDown,
      alignment: AlignmentDirectional.centerStart,
      child: _TrafficNumber(
        value: widget.value,
        child: Text(
          widget.value,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedContainer(
        duration: enabled ? DesktopMotion.quick : Duration.zero,
        curve: Curves.easeOutCubic,
        constraints: BoxConstraints(minHeight: widget.inline ? 30 : 52),
        padding: widget.inline
            ? const EdgeInsets.symmetric(horizontal: 5, vertical: 3)
            : const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(11),
          border: Border.all(color: borderColor),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: t.glass
                ? [t.panelInset(context, strong: true), t.panelInset(context)]
                : [
                    t.dark
                        ? Color.alphaBlend(
                            t.accent.withValues(alpha: .06),
                            t.inset,
                          )
                        : t.inset,
                    t.dark ? t.inset : const Color(0xfffbf8ee),
                  ],
          ),
        ),
        child: widget.inline
            ? Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                spacing: 4,
                children: [
                  Flexible(child: label),
                  Flexible(child: value),
                ],
              )
            : Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 3,
                children: [label, value],
              ),
      ),
    );
  }
}
