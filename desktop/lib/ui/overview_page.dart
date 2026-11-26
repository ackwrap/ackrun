import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ackwrap_api.dart';
import '../desktop_settings_api.dart';
import '../management_api.dart';
import 'desktop_session.dart';
import 'proxy_groups_page.dart';
import 'restart_schedule_dialog.dart';
import 'traffic_panel.dart';

part 'overview_activity.dart';
part 'overview_sections.dart';
part 'overview_status.dart';

const _gap = 16.0;

class OverviewPage extends StatelessWidget {
  const OverviewPage({super.key, required this.session, this.settings});

  final DesktopSession session;
  final DesktopSettingsApi? settings;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 1380),
      child: Builder(
        builder: (context) {
          final width = MediaQuery.sizeOf(context).width;
          final inset = width >= 1024
              ? 28.0
              : width >= 640
              ? 24.0
              : 16.0;
          // These two sections hold live state even when resizing moves the
          // second section below the viewport. Only their inner lists are lazy.
          return SingleChildScrollView(
            key: const ValueKey('overview-scroll'),
            padding: EdgeInsets.fromLTRB(
              inset,
              width >= 640 ? 20 : 16,
              inset + 15,
              24,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  key: const ValueKey('dashboard-heading'),
                  spacing: 8,
                  children: [
                    Expanded(
                      child: Text(
                        '控制面板',
                        style: Theme.of(context).textTheme.headlineSmall
                            ?.copyWith(fontSize: width < 640 ? 23 : 26),
                      ),
                    ),
                    OutlinedButton.icon(
                      onPressed:
                          session.endpoint == null ||
                              session.pendingAction != null
                          ? null
                          : session.refresh,
                      icon: const Icon(Icons.refresh_rounded, size: 14),
                      label: const Text('刷新'),
                    ),
                  ],
                ),
                const SizedBox(height: 24),
                _CoreControlPanel(session: session, settings: settings),
                const SizedBox(height: _gap),
                _DashboardSections(session: session),
              ],
            ),
          );
        },
      ),
    ),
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
        Icon(icon, size: 16, color: theme.colorScheme.outline),
        const SizedBox(width: 7),
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleSmall,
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
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 4,
          children: [
            Row(
              children: [
                const Expanded(
                  child: _PanelLabel(Icons.description_outlined, '本机配置'),
                ),
                IconButton(
                  tooltip: '打开配置管理',
                  icon: const Icon(Icons.arrow_outward_rounded, size: 16),
                  onPressed: session.configApi == null
                      ? null
                      : () => session.goTo(DesktopPage.configuration),
                  style: _panelIconStyle,
                ),
              ],
            ),
            _SummaryLine(
              '当前配置',
              config?.fileName ?? (config?.hasConfig == false ? '暂无配置' : '—'),
            ),
            _SummaryLine(
              '管理地址',
              endpoint == null ? '—' : describeEndpoint(endpoint),
            ),
            _SummaryLine(
              '代理端口',
              port?.toString() ?? '—',
              trailing: port == null
                  ? null
                  : IconButton(
                      tooltip: '复制代理端口',
                      icon: const Icon(Icons.content_copy_rounded, size: 14),
                      style: _panelIconStyle,
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(text: '$port'));
                        if (context.mounted) {
                          AckwrapToastHost.show(context, '已复制代理端口');
                        }
                      },
                    ),
            ),
            if (session.configError case final error?)
              Text(
                error,
                style: theme.textTheme.bodySmall?.copyWith(color: colors.error),
              ),
          ],
        ),
      ),
    );
  }
}

class _UsageStrip extends StatelessWidget {
  const _UsageStrip({required this.session});

  final DesktopSession session;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final t = AckwrapTokens.of(context);
    final usage = session.usage;
    final hours = usage?.nextExpiry?.difference(DateTime.now()).inHours;
    final expiry = usage == null
        ? '—'
        : hours != null
        ? (hours < 24 ? '不足 1 天' : '${hours ~/ 24} 天')
        : usage.expiredCount > 0
        ? '有已到期'
        : '暂无';
    final items = [
      ('本月已用流量', formatDashboardBytes(usage?.monthlyBytes)),
      (
        '订阅总流量',
        usage == null
            ? '—'
            : usage.subscriptionBytes == null
            ? '未提供'
            : formatDashboardBytes(usage.subscriptionBytes),
      ),
      ('最近到期订阅', expiry),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 6,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 5,
          children: [
            for (final (index, (label, value)) in items.indexed)
              Expanded(
                child: Container(
                  padding: EdgeInsets.only(left: index == 0 ? 0 : 8),
                  decoration: index == 0
                      ? null
                      : BoxDecoration(
                          border: Border(left: BorderSide(color: t.line)),
                        ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 8,
                    children: [
                      Tooltip(
                        message: label,
                        excludeFromSemantics: true,
                        child: Text(
                          label,
                          maxLines: 1,
                          softWrap: false,
                          overflow:
                              MediaQuery.textScalerOf(context).scale(12) > 12
                              ? TextOverflow.ellipsis
                              : TextOverflow.visible,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                            height: 4 / 3,
                            letterSpacing: 0,
                          ),
                        ),
                      ),
                      ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 44),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            value,
                            style: theme.textTheme.titleLarge?.copyWith(
                              fontWeight: FontWeight.w600,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
        if (session.usageUnavailable || usage?.recordingError == true)
          Text(
            session.usageUnavailable ? '订阅用量暂不可用，可手动刷新。' : '流量记录异常，显示已累计的用量。',
            style: theme.textTheme.bodySmall?.copyWith(color: colors.error),
          ),
      ],
    );
  }
}

final _panelIconStyle = IconButton.styleFrom(
  minimumSize: const Size.square(30),
  padding: const EdgeInsets.all(5),
  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
);

class _SummaryLine extends StatelessWidget {
  const _SummaryLine(this.label, this.value, {this.trailing});

  final String label, value;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 26),
      child: Row(
        spacing: 8,
        children: [
          Expanded(
            flex: 3,
            child: Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(
            flex: 5,
            child: Tooltip(
              message: value,
              excludeFromSemantics: true,
              child: Text(
                value,
                textAlign: TextAlign.end,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}
