import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ackwrap_api.dart';
import '../desktop_settings_api.dart';
import '../management_api.dart';
import 'desktop_session.dart';
import 'proxy_groups_page.dart';
import 'restart_schedule_dialog.dart';
import 'shared.dart';
import 'traffic_panel.dart';

part 'overview_activity.dart';
part 'overview_status.dart';

const _gap = 14.0;

class OverviewPage extends StatelessWidget {
  const OverviewPage({super.key, required this.session, this.settings});

  final DesktopSession session;
  final DesktopSettingsApi? settings;

  @override
  Widget build(BuildContext context) {
    final runtime = session.runtime;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1560),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
            final wide = constraints.maxWidth >= 670 * math.min(1.3, scale);
            return ListView(
              padding: const EdgeInsets.fromLTRB(18, 7, 18, 22),
              children: [
                _CoreControlPanel(session: session, settings: settings),
                const SizedBox(height: _gap),
                _PanelPair(
                  wide: wide,
                  firstFlex: 5,
                  secondFlex: 3,
                  first: TrafficPanel(
                    source: session.dashboardApi,
                    running: runtime?.isRunning == true,
                    snapshot: session.activity,
                    snapshotUnavailable: session.activityUnavailable,
                    groupCount: session.groups?.length,
                    proxyPort: runtime?.proxyPort,
                  ),
                  second: _LocalConfigPanel(session: session),
                ),
                const SizedBox(height: _gap),
                _PanelPair(
                  wide: wide,
                  firstFlex: 7,
                  secondFlex: 5,
                  first: _ActivityPanel(
                    key: ObjectKey(session.connectionIdentity),
                    session: session,
                  ),
                  second: _PolicyPanel(session: session),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _PanelPair extends StatelessWidget {
  const _PanelPair({
    required this.wide,
    required this.first,
    required this.second,
    required this.firstFlex,
    required this.secondFlex,
  });

  final bool wide;
  final Widget first, second;
  final int firstFlex, secondFlex;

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

class _PanelLabel extends StatelessWidget {
  const _PanelLabel(this.icon, this.label);

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 17, color: theme.colorScheme.onSurfaceVariant),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ],
    );
  }
}

class _LocalConfigPanel extends StatelessWidget {
  const _LocalConfigPanel({required this.session});

  final DesktopSession session;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final config = session.config;
    final endpoint = session.endpoint;
    final port = session.runtime?.proxyPort;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 7, 14, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Expanded(
                  child: _PanelLabel(Icons.description_outlined, '本机配置'),
                ),
                IconButton(
                  tooltip: '打开配置管理',
                  icon: const Icon(Icons.chevron_right_rounded, size: 20),
                  onPressed: session.configApi == null
                      ? null
                      : () => session.goTo(DesktopPage.configuration),
                ),
              ],
            ),
            _InfoRow(
              '当前配置',
              config?.fileName ?? (config?.hasConfig == false ? '暂无配置' : '—'),
            ),
            const SizedBox(height: 6),
            _InfoRow(
              '管理地址',
              endpoint == null ? '—' : describeEndpoint(endpoint),
            ),
            const SizedBox(height: 6),
            _InfoRow(
              '代理端口',
              port == null ? '—' : '$port',
              copy: port == null
                  ? null
                  : () async {
                      await Clipboard.setData(ClipboardData(text: '$port'));
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('已复制代理端口')),
                        );
                      }
                    },
            ),
            const SizedBox(height: 7),
            if (session.configError case final error?)
              Text(
                error,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: colors.error,
                ),
              )
            else
              Text(
                '选用配置后，显式重载才会应用到运行中的核心。',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow(this.label, this.value, {this.copy});

  final String label, value;
  final VoidCallback? copy;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surfaceContainer,
        borderRadius: BorderRadius.circular(10),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 35),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
          child: Row(
            children: [
              Text(
                label,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Tooltip(
                  message: value,
                  child: Text(
                    value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.end,
                    style: theme.textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
              if (copy case final action?)
                IconButton(
                  icon: const Icon(Icons.content_copy_rounded, size: 14),
                  tooltip: '复制代理端口',
                  onPressed: action,
                  visualDensity: VisualDensity.compact,
                  style: IconButton.styleFrom(
                    minimumSize: const Size(27, 25),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
