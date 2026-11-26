import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ackwrap_api.dart';
import 'desktop_session.dart';
import 'shared.dart';
import 'traffic_panel.dart';

part 'overview_status.dart';

const _gap = 12.0;

class OverviewPage extends StatelessWidget {
  const OverviewPage({super.key, required this.session});

  final DesktopSession session;

  @override
  Widget build(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context);
    final bannerHeight = math.max(162.0, 84 + scale.scale(78));
    final runtime = session.runtime;
    final config = session.config;
    final port = runtime?.proxyPort;
    final configure = session.configApi == null
        ? null
        : () => session.goTo(DesktopPage.configuration);

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1340),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth - 36;
            final wide = width >= 692 * math.min(1.25, scale.scale(14) / 14);
            final engine = SizedBox(
              height: bannerHeight,
              child: _EngineStatus(session: session),
            );
            final traffic = TrafficPanel(
              source: session.dashboardApi,
              running: runtime?.isRunning ?? false,
              tileHeight: bannerHeight,
            );
            final mode = _OutboundMode(
              value: session.proxyMode,
              onOpen: configure,
            );
            final actions = Row(
              children: [
                for (final (action, label, icon) in const [
                  (CoreAction.reload, '重载', Icons.sync_rounded),
                  (CoreAction.restart, '重启', Icons.restart_alt_rounded),
                ]) ...[
                  if (action == CoreAction.restart) const SizedBox(width: _gap),
                  Expanded(
                    child: _CommandCapsule(
                      label: label,
                      icon: icon,
                      onPressed: session.canRunCoreAction(action)
                          ? () => session.runCoreAction(action)
                          : null,
                    ),
                  ),
                ],
              ],
            );
            final metrics = [
              _InfoTile(
                icon: Icons.dns_outlined,
                label: 'Mixed 端口',
                value: port == null ? '—' : '$port',
                detail: 'HTTP / SOCKS 混合入站',
                trailing: port == null ? null : Icons.content_copy_rounded,
                onTap: port == null
                    ? null
                    : () async {
                        await Clipboard.setData(ClipboardData(text: '$port'));
                        if (!context.mounted) return;
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('已复制代理端口')),
                        );
                      },
              ),
              _InfoTile(
                icon: Icons.description_outlined,
                label: '当前配置',
                value:
                    config?.fileName ??
                    (config?.hasConfig == false ? '未配置' : '—'),
                detail: '选用后显式重载生效',
                trailing: configure == null
                    ? null
                    : Icons.chevron_right_rounded,
                onTap: configure,
              ),
              _InfoTile(
                icon: Icons.memory_outlined,
                label: '核心版本',
                value: _value(runtime?.version),
                detail: '内嵌 sing-box',
              ),
              _InfoTile(
                icon: Icons.lan_outlined,
                label: '入站模式',
                value: switch (session.inboundMode) {
                  'mixed' => 'Mixed',
                  'tun' => 'TUN',
                  'tun_mixed' => 'TUN + Mixed',
                  _ => '—',
                },
                detail: '服务已保存设置',
              ),
            ];
            return ListView(
              padding: const EdgeInsets.fromLTRB(18, 7, 18, 20),
              children: [
                _Split(wide: wide, first: engine, second: traffic),
                const SizedBox(height: _gap),
                _Split(wide: wide, first: mode, second: actions),
                const SizedBox(height: _gap),
                _TileGrid(
                  width: width,
                  columns: wide ? 4 : (width >= 300 ? 2 : 1),
                  tiles: metrics,
                ),
                if (session.configError case final error?) ...[
                  const SizedBox(height: _gap),
                  InlineNotice(message: error, isError: true),
                ],
                const SizedBox(height: _gap),
                _Split(
                  wide: wide,
                  firstFlex: 7,
                  secondFlex: 5,
                  first: _ServiceCard(session: session),
                  second: _PolicyCard(session: session),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

String _value(String? value) => value == null || value.isEmpty ? '—' : value;

class _Split extends StatelessWidget {
  const _Split({
    required this.wide,
    required this.first,
    required this.second,
    this.firstFlex = 1,
    this.secondFlex = 1,
  });

  final bool wide;
  final Widget first;
  final Widget second;
  final int firstFlex;
  final int secondFlex;

  @override
  Widget build(BuildContext context) => wide
      ? Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(flex: firstFlex, child: first),
            const SizedBox(width: _gap),
            Expanded(flex: secondFlex, child: second),
          ],
        )
      : Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            first,
            const SizedBox(height: _gap),
            second,
          ],
        );
}

class _TileGrid extends StatelessWidget {
  const _TileGrid({
    required this.width,
    required this.columns,
    required this.tiles,
  });

  final double width;
  final int columns;
  final List<Widget> tiles;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: _gap,
    runSpacing: _gap,
    children: [
      for (final tile in tiles)
        SizedBox(width: (width - (columns - 1) * _gap) / columns, child: tile),
    ],
  );
}

class _Caption extends StatelessWidget {
  const _Caption(this.icon, this.label);

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tone = theme.colorScheme.onSurfaceVariant;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 16, color: tone),
        const SizedBox(width: 7),
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelLarge?.copyWith(color: tone),
          ),
        ),
      ],
    );
  }
}

class _OutboundMode extends StatelessWidget {
  const _OutboundMode({required this.value, required this.onOpen});

  final String? value;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Tooltip(
        message: onOpen == null ? '服务保存的出站模式' : '服务保存的模式，点击打开配置',
        child: InkWell(
          onTap: onOpen,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 50),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              child: Wrap(
                spacing: 9,
                runSpacing: 6,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  const _Caption(Icons.alt_route_rounded, '出站模式'),
                  Wrap(
                    spacing: 3,
                    runSpacing: 4,
                    children: [
                      for (final (mode, title, icon) in const [
                        ('rule', '规则', Icons.rule_rounded),
                        ('global', '全局', Icons.language_rounded),
                        ('direct', '直连', Icons.adjust_rounded),
                      ])
                        Semantics(
                          selected: value == mode,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: value == mode
                                  ? colors.primary
                                  : colors.surfaceContainer,
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 6,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    icon,
                                    size: 15,
                                    color: value == mode
                                        ? colors.onPrimary
                                        : colors.onSurfaceVariant,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    title,
                                    style: theme.textTheme.labelMedium
                                        ?.copyWith(
                                          color: value == mode
                                              ? colors.onPrimary
                                              : colors.onSurfaceVariant,
                                          fontWeight: FontWeight.w600,
                                        ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CommandCapsule extends StatelessWidget {
  const _CommandCapsule({
    required this.label,
    required this.icon,
    required this.onPressed,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Card(
    margin: EdgeInsets.zero,
    shape: const StadiumBorder(),
    child: TextButton.icon(
      style: TextButton.styleFrom(
        minimumSize: const Size(0, 50),
        shape: const StadiumBorder(),
      ),
      onPressed: onPressed,
      icon: Icon(icon, size: 19),
      label: Text(label),
    ),
  );
}

class _InfoTile extends StatelessWidget {
  const _InfoTile({
    required this.icon,
    required this.label,
    required this.value,
    required this.detail,
    this.trailing,
    this.onTap,
  });

  final IconData icon;
  final String label;
  final String value;
  final String detail;
  final IconData? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 109),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 13, 14, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(child: _Caption(icon, label)),
                    if (trailing case final glyph?)
                      Icon(glyph, size: 16, color: colors.onSurfaceVariant),
                  ],
                ),
                const SizedBox(height: 9),
                Tooltip(
                  message: value,
                  child: Text(
                    value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style:
                        (value.length > 16
                                ? theme.textTheme.titleMedium
                                : theme.textTheme.titleLarge)
                            ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ServiceCard extends StatelessWidget {
  const _ServiceCard({required this.session});

  final DesktopSession session;

  @override
  Widget build(BuildContext context) {
    final endpoint = session.endpoint;
    return _DetailCard(
      icon: Icons.computer_rounded,
      label: '本机服务',
      action: IconButton(
        tooltip: '查看诊断日志',
        onPressed: () => session.goTo(DesktopPage.logs),
        icon: const Icon(Icons.chevron_right_rounded),
      ),
      children: [
        _DetailRow(
          icon: Icons.link_rounded,
          title: '管理地址',
          value: endpoint == null ? '未设置' : describeEndpoint(endpoint),
        ),
        _DetailRow(
          icon: Icons.sensors_rounded,
          title: '实时事件',
          value: session.realtimeLive
              ? '已订阅'
              : session.isOnline
              ? '定时刷新'
              : '未连接',
        ),
        _DetailRow(icon: Icons.shield_outlined, title: '访问范围', value: '仅本机环回'),
      ],
    );
  }
}

class _PolicyCard extends StatelessWidget {
  const _PolicyCard({required this.session});

  final DesktopSession session;

  @override
  Widget build(BuildContext context) {
    final groups = session.groups;
    final running = session.runtime?.isRunning == true;
    return _DetailCard(
      icon: Icons.layers_outlined,
      label: '当前策略',
      count: groups?.length,
      action: IconButton(
        tooltip: '查看全部策略组',
        onPressed: running ? () => session.goTo(DesktopPage.groups) : null,
        icon: const Icon(Icons.chevron_right_rounded),
      ),
      children: groups != null && groups.isNotEmpty
          ? [
              for (final group in groups.take(3))
                _DetailRow(
                  icon: group.isSelectable
                      ? Icons.tune_rounded
                      : Icons.route_outlined,
                  title: group.name,
                  value: group.selected ?? '未选择',
                ),
            ]
          : [
              Padding(
                padding: const EdgeInsets.all(10),
                child: Text(
                  !running
                      ? '启动核心后查看策略组'
                      : session.groupsError != null
                      ? '读取失败，点击右上角重试'
                      : groups == null && session.dashboardApi != null
                      ? '正在读取策略组…'
                      : '当前配置没有策略组',
                ),
              ),
            ],
    );
  }
}

class _DetailCard extends StatelessWidget {
  const _DetailCard({
    required this.icon,
    required this.label,
    required this.action,
    required this.children,
    this.count,
  });

  final IconData icon;
  final String label;
  final Widget action;
  final List<Widget> children;
  final int? count;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(13, 5, 13, 13),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(child: _Caption(icon, label)),
                if (count case final number?)
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: colors.surfaceContainer,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      child: Text('$number'),
                    ),
                  ),
                action,
              ],
            ),
            for (final (index, child) in children.indexed) ...[
              if (index > 0) const SizedBox(height: 5),
              child,
            ],
          ],
        ),
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  const _DetailRow({
    required this.icon,
    required this.title,
    required this.value,
  });

  final IconData icon;
  final String title;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surfaceContainer,
        borderRadius: BorderRadius.circular(13),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
        child: Row(
          children: [
            Icon(icon, color: colors.onSurfaceVariant, size: 16),
            const SizedBox(width: 8),
            Expanded(
              flex: 3,
              child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 4,
              child: Tooltip(
                message: value,
                child: Text(
                  value,
                  textAlign: TextAlign.end,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: colors.onSurfaceVariant,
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
