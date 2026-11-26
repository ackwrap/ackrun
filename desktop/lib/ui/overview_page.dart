import 'package:flutter/material.dart';

import '../ackwrap_api.dart';
import 'desktop_session.dart';
import 'shared.dart';

class OverviewPage extends StatelessWidget {
  const OverviewPage({super.key, required this.session});

  final DesktopSession session;

  @override
  Widget build(BuildContext context) {
    final runtime = session.runtime;
    final config = session.config;
    final port = runtime?.proxyPort;
    final mode = switch (runtime?.coreMode) {
      'embedded' => '内嵌核心',
      'external' => '独立核心',
      _ => 'sing-box',
    };
    final platform = runtime?.platform;
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
      children: [
        _CoreCard(session: session),
        const SizedBox(height: 14),
        LayoutBuilder(
          builder: (context, constraints) {
            const gap = 12.0;
            final columns = constraints.maxWidth >= 710
                ? 3
                : constraints.maxWidth >= 440
                ? 2
                : 1;
            final width =
                (constraints.maxWidth - (columns - 1) * gap) / columns;
            return Wrap(
              spacing: gap,
              runSpacing: gap,
              children: [
                SizedBox(
                  width: width,
                  child: _InfoCard(
                    icon: Icons.memory_outlined,
                    label: '核心版本',
                    value: _value(runtime?.version),
                    caption: platform == null || platform.isEmpty
                        ? mode
                        : '$mode · $platform',
                  ),
                ),
                SizedBox(
                  width: width,
                  child: _InfoCard(
                    icon: Icons.lan_outlined,
                    label: '混合代理端口',
                    value: port != null && port > 0
                        ? '$port'
                        : (runtime == null ? '—' : '未报告'),
                    caption: '不是管理端口',
                  ),
                ),
                SizedBox(
                  width: width,
                  child: _InfoCard(
                    icon: Icons.description_outlined,
                    label: '活跃配置',
                    value: switch (config?.hasConfig) {
                      true => _value(config?.fileName, fallback: '已配置'),
                      false => '未配置',
                      null => '—',
                    },
                    caption: switch (config?.hasConfig) {
                      false => '请先在本机服务中设置活跃配置',
                      null
                          when session.isOnline &&
                              session.configError == null =>
                        '正在读取',
                      _ => '由 Ackwrap 服务管理',
                    },
                  ),
                ),
              ],
            );
          },
        ),
        if (session.configError case final error?) ...[
          const SizedBox(height: 12),
          InlineNotice(message: error, isError: true),
        ],
      ],
    );
  }
}

String _value(String? value, {String fallback = '—'}) =>
    value == null || value.isEmpty ? fallback : value;

class _CoreCard extends StatelessWidget {
  const _CoreCard({required this.session});

  final DesktopSession session;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final runtime = session.runtime;
    final status = switch (runtime?.status) {
      'running' => '运行中',
      'stopped' => '已停止',
      'starting' => '正在启动',
      'stopping' => '正在停止',
      'no_config' => '等待配置',
      'error' => '核心异常',
      'not_installed' => '核心不可用',
      null when session.status == ConnectionStatus.checking => '正在读取状态',
      null => '状态未知',
      _ => '状态未知',
    };
    final started = runtime?.isRunning ?? false;
    final error = runtime?.status == 'error';
    final uptime = runtime?.coreUptimeSeconds;
    return Card.filled(
      margin: EdgeInsets.zero,
      color: Color.lerp(colors.surfaceContainer, colors.primaryContainer, .55),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 8,
              children: [
                Icon(Icons.monitor_heart_outlined, color: colors.primary),
                Text(
                  'sing-box 核心',
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                StatusPill(
                  label: status,
                  icon: started ? Icons.circle : Icons.circle_outlined,
                  highlight: started,
                  isError: error,
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (session.status == ConnectionStatus.checking)
              const LinearProgressIndicator(semanticsLabel: '正在连接本机服务')
            else
              Text(
                started && uptime != null
                    ? '运行时长 ${_formatDuration(uptime)} · 最近一次状态快照'
                    : runtime?.status == 'stopped' &&
                          session.config?.hasConfig == true
                    ? '重载会确认当前配置，不会启动已停止的核心。'
                    : session.isOnline
                    ? '在这里启停核心，或重新载入当前配置。'
                    : '连接本机服务后可控制核心。',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: session.canRunCoreAction(CoreAction.start)
                      ? () => session.runCoreAction(CoreAction.start)
                      : null,
                  icon: const Icon(Icons.play_arrow),
                  label: const Text('启动'),
                ),
                OutlinedButton.icon(
                  onPressed: session.canRunCoreAction(CoreAction.stop)
                      ? () => session.runCoreAction(CoreAction.stop)
                      : null,
                  icon: const Icon(Icons.stop_outlined),
                  label: const Text('停止'),
                ),
                OutlinedButton.icon(
                  onPressed: session.canRunCoreAction(CoreAction.reload)
                      ? () => session.runCoreAction(CoreAction.reload)
                      : null,
                  icon: const Icon(Icons.restart_alt),
                  label: const Text('重载'),
                ),
              ],
            ),
            if (session.pendingAction case final action?) ...[
              const SizedBox(height: 12),
              const LinearProgressIndicator(semanticsLabel: '核心操作进行中'),
              const SizedBox(height: 6),
              Text('正在$action…', style: theme.textTheme.labelMedium),
            ],
          ],
        ),
      ),
    );
  }
}

String _formatDuration(int seconds) {
  final duration = Duration(seconds: seconds);
  return [
    if (duration.inDays > 0) '${duration.inDays} 天',
    if (duration.inHours > 0) '${duration.inHours.remainder(24)} 小时',
    if (duration.inMinutes > 0) '${duration.inMinutes.remainder(60)} 分',
    if (duration.inHours == 0) '${duration.inSeconds.remainder(60)} 秒',
  ].join(' ');
}

class _InfoCard extends StatelessWidget {
  const _InfoCard({
    required this.icon,
    required this.label,
    required this.value,
    required this.caption,
  });

  final IconData icon;
  final String label;
  final String value;
  final String caption;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card.filled(
      margin: EdgeInsets.zero,
      color: colors.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 20, color: colors.primary),
                const SizedBox(width: 8),
                Flexible(child: Text(label, style: theme.textTheme.labelLarge)),
              ],
            ),
            const SizedBox(height: 10),
            Tooltip(
              message: value,
              child: Text(
                value,
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
                overflow: TextOverflow.ellipsis,
                maxLines: 1,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              caption,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
