import 'dart:async';

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../ssh_sessions_api.dart';
import 'advanced_tool_widgets.dart';
import 'source_widgets.dart';
import '../l10n/desktop_language.dart';

class SshMonitorBar extends StatelessWidget {
  const SshMonitorBar({
    super.key,
    required this.hostName,
    required this.status,
    required this.statusColor,
    required this.sessions,
    required this.session,
    required this.onReconnect,
    required this.showReconnect,
    this.windowVisible,
  });

  final String hostName, status;
  final Color statusColor;
  final SshSessionsApi sessions;
  final SshSession? session;
  final VoidCallback? onReconnect;
  final bool showReconnect;
  final ValueListenable<bool>? windowVisible;

  @override
  Widget build(BuildContext context) {
    final tokens = AckwrapTokens.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: tokens.card,
        border: Border(top: BorderSide(color: tokens.line)),
      ),
      child: SizedBox(
        height: 36,
        child: Row(
          children: [
            Flexible(
              flex: 2,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 254),
                child: Semantics(
                  liveRegion: true,
                  child: _MonitorItem(
                    icon: Icons.terminal_rounded,
                    label: status,
                    color: statusColor,
                  ),
                ),
              ),
            ),
            Expanded(
              flex: 5,
              child: switch (session) {
                final attached? => _SshMonitorMetrics(
                  key: ObjectKey(attached),
                  hostName: hostName,
                  read: () => sessions.monitor(attached),
                  windowVisible: windowVisible,
                ),
                null => const SizedBox.shrink(),
              },
            ),
            if (showReconnect)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: AckwrapIconAction(
                  label: strings.reconnect,
                  icon: Icons.refresh_rounded,
                  size: AckwrapButtonSize.row,
                  onPressed: onReconnect,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _SshMonitorMetrics extends StatefulWidget {
  const _SshMonitorMetrics({
    super.key,
    required this.hostName,
    required this.read,
    required this.windowVisible,
  });

  final String hostName;
  final Future<SshMonitorSnapshot> Function() read;
  final ValueListenable<bool>? windowVisible;

  @override
  State<_SshMonitorMetrics> createState() => _SshMonitorMetricsState();
}

class _SshMonitorMetricsState extends State<_SshMonitorMetrics> {
  AppLifecycleListener? _lifecycle;
  Timer? _timer;
  SshMonitorSnapshot? _snapshot, _previous;
  String? _error;
  var _visible = true;
  var _reading = false;
  var _generation = 0;

  @override
  void initState() {
    super.initState();
    _bindVisibility();
  }

  @override
  void didUpdateWidget(_SshMonitorMetrics oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.windowVisible == widget.windowVisible) return;
    oldWidget.windowVisible?.removeListener(_windowVisibilityChanged);
    _lifecycle?.dispose();
    _lifecycle = null;
    _hide();
    _bindVisibility();
  }

  void _bindVisibility() {
    if (widget.windowVisible case final visibility?) {
      _visible = visibility.value;
      visibility.addListener(_windowVisibilityChanged);
    } else {
      _visible =
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.hidden;
      _lifecycle = AppLifecycleListener(
        onHide: _hide,
        onShow: _show,
        onResume: _show,
      );
    }
    unawaited(_poll());
  }

  @override
  void dispose() {
    _timer?.cancel();
    widget.windowVisible?.removeListener(_windowVisibilityChanged);
    _lifecycle?.dispose();
    super.dispose();
  }

  void _windowVisibilityChanged() {
    if (widget.windowVisible!.value) {
      _show();
    } else {
      _hide();
    }
  }

  void _hide() {
    _visible = false;
    _generation++;
    _timer?.cancel();
    _snapshot = null;
    _previous = null;
  }

  void _show() {
    if (_visible) return;
    _visible = true;
    unawaited(_poll());
  }

  Future<void> _poll() async {
    if (!_visible || _reading) return;
    _reading = true;
    final generation = _generation;
    bool current() => mounted && _visible && generation == _generation;
    try {
      final snapshot = await widget.read();
      if (current()) {
        setState(() {
          _previous = _snapshot;
          _snapshot = snapshot;
          _error = null;
        });
      }
    } catch (error) {
      if (current()) {
        setState(() {
          _snapshot = null;
          _previous = null;
          _error = advancedToolError(error);
        });
      }
    } finally {
      _reading = false;
      if (mounted && _visible) {
        _timer = Timer(
          generation != _generation
              ? Duration.zero
              : Duration(seconds: _error == null ? 3 : 5),
          _poll,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final sample = _snapshot;
    final previous = _previous;
    final elapsed = sample == null || previous == null
        ? 0
        : sample.collectedAt - previous.collectedAt;
    var cpu = '—';
    var down = '—';
    var up = '—';
    if (sample != null && previous != null && elapsed > 0) {
      final total = sample.cpuTotal - previous.cpuTotal;
      final idle = sample.cpuIdle - previous.cpuIdle;
      if (total > 0 && idle >= 0 && idle <= total) {
        cpu = '${((total - idle) / total * 100).toStringAsFixed(1)}%';
      }
      down = _rate(sample.received - previous.received, elapsed);
      up = _rate(sample.transmitted - previous.transmitted, elapsed);
    }
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      primary: false,
      child: Row(
        key: const ValueKey('ssh-monitor-metrics'),
        children: [
          if (_error case final message?)
            _MonitorItem(
              icon: Icons.monitor_heart_outlined,
              label: strings.monitorNotAvailable,
              hint: message,
              color: AckwrapTokens.of(context).error,
            )
          else if (sample == null)
            _MonitorItem(
              icon: Icons.monitor_heart_outlined,
              label: strings.readingRemoteMonitor,
            )
          else ...[
            _MonitorItem(
              icon: Icons.monitor_heart_outlined,
              label: sourceLabel(sample.hostName, widget.hostName),
              hint: strings.remoteSurveillanceRefreshEvery3Seconds,
            ),
            _MonitorItem(icon: Icons.memory_rounded, label: 'CPU $cpu'),
            _MonitorItem(
              icon: Icons.storage_rounded,
              label: strings.memory(
                (_bytes(sample.memoryUsed)).toString(),
                (_bytes(sample.memoryTotal)).toString(),
              ),
            ),
            _MonitorItem(
              icon: Icons.arrow_upward,
              label: up,
              hint: strings.realTimeUploadRate,
            ),
            _MonitorItem(
              icon: Icons.arrow_downward,
              label: down,
              hint: strings.realTimeDownloadRate,
            ),
            _MonitorItem(
              icon: Icons.schedule_rounded,
              label: _uptime(sample.uptimeSeconds),
              hint: strings.remoteHostRunTime,
            ),
            _MonitorItem(
              icon: Icons.person_outline_rounded,
              label: '${sourceLabel(sample.user, '—')} (${sample.logins})',
              hint: strings.loginUsersAndSessions,
            ),
            for (final disk in sample.disks)
              _MonitorItem(
                icon: Icons.sd_storage_outlined,
                label: '${disk.mount}: ${disk.percent}%',
                hint: strings.used(
                  disk.mount.toString(),
                  (_bytes(disk.usedBytes)).toString(),
                  (_bytes(disk.totalBytes)).toString(),
                ),
              ),
          ],
        ],
      ),
    );
  }
}

class _MonitorItem extends StatelessWidget {
  const _MonitorItem({
    required this.icon,
    required this.label,
    this.hint,
    this.color,
  });

  final IconData icon;
  final String label;
  final String? hint;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final tokens = AckwrapTokens.of(context);
    return Tooltip(
      message: hint ?? label,
      child: Container(
        decoration: BoxDecoration(
          border: Border(right: BorderSide(color: tokens.line)),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 9),
        height: 36,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 5,
          children: [
            Icon(icon, color: color ?? tokens.accent, size: 14),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: color),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String _bytes(num bytes) {
  const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return '${value.toStringAsFixed(unit == 0 ? 0 : 1)} ${units[unit]}';
}

String _rate(int bytes, int milliseconds) =>
    bytes < 0 ? '—' : '${_bytes(bytes * 1000.0 / milliseconds)}/s';

String _uptime(int seconds) {
  final time = Duration(seconds: seconds);
  if (time.inDays > 0) {
    return strings.daysHours(
      time.inDays.toString(),
      (time.inHours % 24).toString(),
    );
  }
  if (time.inHours > 0) {
    return strings.hoursMinutes(
      time.inHours.toString(),
      (time.inMinutes % 60).toString(),
    );
  }
  return strings.minutes(time.inMinutes.toString());
}
