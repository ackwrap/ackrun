import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ackwrap_api.dart';
import 'desktop_session.dart';
import 'desktop_theme.dart';
import 'shared.dart';
import 'traffic_panel.dart';

class OverviewPage extends StatelessWidget {
  const OverviewPage({super.key, required this.session});

  final DesktopSession session;

  @override
  Widget build(BuildContext context) {
    final info = session.runtime;
    final port = info?.proxyPort;
    final config = session.config;
    return ListView(
      padding: const EdgeInsets.fromLTRB(18, 4, 18, 18),
      children: [
        _CorePanel(session: session),
        const SizedBox(height: 12),
        LayoutBuilder(
          builder: (context, constraints) {
            const gap = 10.0;
            final columns = constraints.maxWidth >= 535 ? 3 : 1;
            final width =
                (constraints.maxWidth - (columns - 1) * gap) / columns;
            final hasConfig = config?.hasConfig == true;
            return Wrap(
              spacing: gap,
              runSpacing: gap,
              children: [
                SizedBox(
                  width: width,
                  child: _Metric(
                    icon: Icons.memory_outlined,
                    title: '内嵌核心',
                    value: _present(info?.version),
                    detail: info?.platform == null
                        ? 'sing-box'
                        : 'sing-box · ${info!.platform}',
                  ),
                ),
                SizedBox(
                  width: width,
                  child: _Metric(
                    icon: Icons.lan_outlined,
                    title: '混合代理端口',
                    value: port == null ? '—' : '$port',
                    detail: _inboundMode(session.inboundMode),
                    action: port == null
                        ? null
                        : IconButton(
                            tooltip: '复制代理端口',
                            icon: const Icon(Icons.copy_rounded, size: 16),
                            onPressed: () async {
                              await Clipboard.setData(
                                ClipboardData(text: '$port'),
                              );
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('已复制代理端口')),
                                );
                              }
                            },
                          ),
                  ),
                ),
                SizedBox(
                  width: width,
                  child: _Metric(
                    icon: Icons.description_outlined,
                    title: '活跃配置',
                    value: hasConfig
                        ? _present(config?.fileName)
                        : config?.hasConfig == false
                        ? '未配置'
                        : '—',
                    detail: hasConfig ? '候选文件 · 显式重载生效' : '先选择或生成配置',
                    action: session.configApi == null
                        ? null
                        : IconButton(
                            tooltip: '打开配置管理',
                            onPressed: () =>
                                session.goTo(DesktopPage.configuration),
                            icon: const Icon(Icons.chevron_right_rounded),
                          ),
                  ),
                ),
              ],
            );
          },
        ),
        if (session.configError case final error?) ...[
          const SizedBox(height: 10),
          InlineNotice(message: error, isError: true),
        ],
        const SizedBox(height: 12),
        LayoutBuilder(
          builder: (context, constraints) {
            final traffic = TrafficPanel(
              source: session.dashboardApi,
              running: info?.isRunning ?? false,
            );
            final policies = _PolicyPanel(session: session);
            if (constraints.maxWidth < 710) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [traffic, const SizedBox(height: 12), policies],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(flex: 7, child: traffic),
                const SizedBox(width: 12),
                Expanded(flex: 4, child: policies),
              ],
            );
          },
        ),
      ],
    );
  }
}

String _present(String? value) => value == null || value.isEmpty ? '—' : value;

String _inboundMode(String? mode) => switch (mode) {
  'mixed' => '已保存入口：Mixed',
  'tun' => '已保存入口：TUN',
  'tun_mixed' => '已保存入口：TUN + Mixed',
  _ => '本机 HTTP / SOCKS',
};

class _CorePanel extends StatelessWidget {
  const _CorePanel({required this.session});

  final DesktopSession session;

  @override
  Widget build(BuildContext context) {
    final info = session.runtime;
    final running = info?.isRunning ?? false;
    final uptime = info?.coreUptimeSeconds;
    final pending = session.pendingAction;
    final status = switch (info?.status) {
      'running' => '运行中',
      'stopped' => '已停止',
      'no_config' => '等待配置',
      'error' => '核心异常',
      'not_installed' => '核心不可用',
      null when session.status == ConnectionStatus.checking => '正在读取状态',
      _ => '未连接核心',
    };
    final detail = switch (info?.status) {
      'running' when uptime != null => '本机 sing-box · 已运行 ${_duration(uptime)}',
      'running' => '本机 sing-box 已就绪',
      'stopped' => '启动核心以处理代理流量。重载不会唤醒核心。',
      'no_config' => '先生成或选择一份配置，再启动核心。',
      'error' => '核心未就绪，可在日志中查看原因。',
      _ => '连接本机服务后，可在这里控制内嵌核心。',
    };
    final action = running ? CoreAction.stop : CoreAction.start;
    final signal = running ? desktopMint : const Color(0xff9cb1cf);
    final theme = Theme.of(context);
    return ClipRRect(
      borderRadius: BorderRadius.circular(20),
      child: Stack(
        children: [
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.centerLeft,
                  end: Alignment.topRight,
                  colors: [
                    const Color(0xff172a40),
                    running ? const Color(0xff244e6b) : const Color(0xff314660),
                    running ? const Color(0xff164b4b) : const Color(0xff273953),
                  ],
                  stops: const [0, .63, 1],
                ),
              ),
              child: IgnorePointer(
                child: CustomPaint(painter: _NetworkRings(signal)),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 19, 19, 17),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.circle, size: 8, color: signal),
                    const SizedBox(width: 7),
                    const Text(
                      '本机代理引擎',
                      style: TextStyle(
                        color: Color(0xffc7d8ea),
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        letterSpacing: .9,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 7),
                Text(
                  status,
                  style: theme.textTheme.headlineMedium?.copyWith(
                    color: Colors.white,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  detail,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: const Color(0xffd1deed),
                  ),
                ),
                if (session.status == ConnectionStatus.checking) ...[
                  const SizedBox(height: 8),
                  LinearProgressIndicator(
                    color: signal,
                    backgroundColor: const Color(0xff2a4058),
                    semanticsLabel: '正在连接本机服务',
                  ),
                ],
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 7,
                  children: [
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: signal,
                        foregroundColor: const Color(0xff132c35),
                        disabledBackgroundColor: const Color(0xff3b526a),
                        disabledForegroundColor: const Color(0xffcedbed),
                      ),
                      onPressed: session.canRunCoreAction(action)
                          ? () => session.runCoreAction(action)
                          : null,
                      icon: Icon(
                        running ? Icons.stop_rounded : Icons.play_arrow_rounded,
                      ),
                      label: Text(running ? '停止' : '启动'),
                    ),
                    for (final (action, label, icon) in const [
                      (CoreAction.reload, '重载', Icons.sync_rounded),
                      (CoreAction.restart, '重启', Icons.restart_alt_rounded),
                    ])
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: desktopNavText,
                          disabledForegroundColor: const Color(0xffa0aec3),
                          side: const BorderSide(color: Color(0xff7189a3)),
                        ),
                        onPressed: session.canRunCoreAction(action)
                            ? () => session.runCoreAction(action)
                            : null,
                        icon: Icon(icon, size: 18),
                        label: Text(label),
                      ),
                  ],
                ),
                if (pending != null) ...[
                  const SizedBox(height: 7),
                  Text(
                    '正在$pending…',
                    style: TextStyle(color: signal, fontSize: 12),
                    semanticsLabel: '正在$pending…',
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

String _duration(int seconds) {
  final duration = Duration(seconds: seconds);
  return [
    if (duration.inDays > 0) '${duration.inDays} 天',
    if (duration.inHours > 0) '${duration.inHours.remainder(24)} 小时',
    if (duration.inMinutes > 0) '${duration.inMinutes.remainder(60)} 分',
    if (duration.inHours == 0) '${duration.inSeconds.remainder(60)} 秒',
  ].join(' ');
}

class _NetworkRings extends CustomPainter {
  const _NetworkRings(this.tint);

  final Color tint;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width < 440) return;
    final center = Offset(size.width - 118, size.height * .49);
    final radius = size.height * .34;
    final ring = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1
      ..color = tint.withValues(alpha: .25);
    for (final scale in [.75, 1.17, 1.59, 2.02]) {
      canvas.drawCircle(center, radius * scale, ring);
    }
    for (final (turn, distance) in [
      (-.55, 1.17),
      (.76, 1.59),
      (2.28, 1.17),
      (-2.44, 2.02),
    ]) {
      final point =
          center + Offset(math.cos(turn), math.sin(turn)) * (radius * distance);
      canvas.drawCircle(point, 3, Paint()..color = tint.withValues(alpha: .76));
    }
    canvas.drawCircle(
      center,
      radius * .34,
      Paint()..color = tint.withValues(alpha: .16),
    );
    canvas.drawCircle(
      center,
      radius * .12,
      Paint()..color = tint.withValues(alpha: .9),
    );
  }

  @override
  bool shouldRepaint(_NetworkRings oldDelegate) => tint != oldDelegate.tint;
}

class _Metric extends StatelessWidget {
  const _Metric({
    required this.icon,
    required this.title,
    required this.value,
    required this.detail,
    this.action,
  });

  final IconData icon;
  final String title;
  final String value;
  final String detail;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 7, 12),
        child: Row(
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                color: colors.primaryContainer,
                borderRadius: BorderRadius.circular(11),
              ),
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Icon(icon, size: 19, color: colors.onPrimaryContainer),
              ),
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                  Tooltip(
                    message: value,
                    child: Text(
                      value,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Text(
                    detail,
                    overflow: TextOverflow.ellipsis,
                    maxLines: 1,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            ?action,
          ],
        ),
      ),
    );
  }
}

class _PolicyPanel extends StatelessWidget {
  const _PolicyPanel({required this.session});

  final DesktopSession session;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final groups = session.groups;
    final hasGroups = groups != null && groups.isNotEmpty;
    final policy = switch (session.proxyMode) {
      'rule' => '规则分流',
      'global' => '全局代理',
      'direct' => '全局直连',
      _ => null,
    };
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 15),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '当前策略',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: session.runtime?.isRunning == true
                      ? () => session.goTo(DesktopPage.groups)
                      : null,
                  child: const Text('查看全部'),
                ),
              ],
            ),
            if (policy != null)
              Text(
                '已保存模式 · $policy',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            if (hasGroups)
              for (final group in groups.take(3))
                Padding(
                  padding: const EdgeInsets.only(top: 9),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: colors.surfaceContainer,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 7,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.alt_route_rounded,
                            color: colors.primary,
                            size: 17,
                          ),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(
                              group.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              group.selected ?? '未选择',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: colors.primary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                )
            else
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 13),
                child: Text(
                  session.runtime?.isRunning != true
                      ? '启动核心后查看可用策略。'
                      : session.groupsError != null
                      ? '策略读取失败，可进入策略页重试。'
                      : groups == null && session.dashboardApi != null
                      ? '正在读取运行中的策略…'
                      : '当前配置未提供策略组。',
                  style: TextStyle(color: colors.onSurfaceVariant),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
