import 'dart:async';

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ackwrap_api.dart';
import '../dashboard_probe_api.dart';
import '../desktop_settings_api.dart';
import '../management_api.dart';
import 'desktop_session.dart';
import 'mixed_auth_dialog.dart';
import 'proxy_groups_page.dart';
import 'restart_schedule_dialog.dart';
import 'settings_page.dart' show AppUpdateDialog;
import 'source_widgets.dart' show SourceDialogScope;
import 'traffic_panel.dart';

part 'overview_activity.dart';
part 'overview_probes.dart';
part 'overview_probe_texture.dart';
part 'overview_sections.dart';
part 'overview_status.dart';
part 'overview_toolbar.dart';

const _gap = 16.0;

class OverviewPage extends StatelessWidget {
  const OverviewPage({
    super.key,
    required this.session,
    this.settings,
    this.probe,
  });

  final DesktopSession session;
  final DesktopSettingsApi? settings;
  final DashboardProbe? probe;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final inset = width >= 1024
        ? 28.0
        : width >= 640
        ? 24.0
        : 16.0;
    // Let the dashboard fill the workspace as in the WebUI. These sections
    // retain live state when resizing; only their inner lists are lazy.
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
          _CoreControlPanel(
            key: ObjectKey(session.connectionIdentity),
            session: session,
            settings: settings,
          ),
          const SizedBox(height: _gap),
          _DashboardSections(
            session: session,
            probe: probe ?? const DashboardProbeApi().run,
          ),
        ],
      ),
    );
  }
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

class _UsageStrip extends StatelessWidget {
  const _UsageStrip({required this.session});

  final DesktopSession session;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final t = AckwrapTokens.of(context);
    final usage = session.usage;
    final remaining = usage?.nextExpiry?.difference(DateTime.now());
    final days = remaining == null
        ? null
        : (remaining.inMilliseconds / Duration.millisecondsPerDay).ceil();
    final expiryName = usage?.nextExpiryName;
    final expiry = usage == null
        ? '—'
        : days != null
        ? '${days <= 0 ? '已到期' : '$days 天'}'
              '${expiryName == null || expiryName.isEmpty ? '' : ' · $expiryName'}'
        : usage.expiredCount > 0
        ? '有已到期'
        : '暂无';
    final quota = usage?.subscriptionBytes;
    final ratio = usage != null && quota != null && quota > 0
        ? (usage.monthlyBytes / quota).clamp(0.0, 1.0).toDouble()
        : null;
    final caption = theme.textTheme.bodySmall?.copyWith(
      color: t.tertiary,
      height: 4 / 3,
    );
    final number = theme.textTheme.titleLarge?.copyWith(
      fontSize: t.dark ? 20 : 22,
      fontWeight: FontWeight.w700,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final bar = Container(
      height: t.dark ? 6 : 4,
      decoration: BoxDecoration(
        color: ratio == null || !t.dark
            ? t.inset
            : Color.alphaBlend(t.warning.withValues(alpha: .24), t.inset),
        borderRadius: BorderRadius.circular(999),
      ),
      child: ratio == null || ratio == 0
          ? null
          : FractionallySizedBox(
              alignment: AlignmentDirectional.centerStart,
              widthFactor: ratio,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      t.amber,
                      t.dark ? t.warning : const Color(0xfffbbf24),
                    ],
                  ),
                  borderRadius: BorderRadius.circular(999),
                  boxShadow: [
                    if (t.dark)
                      BoxShadow(
                        color: t.warning.withValues(alpha: .44),
                        blurRadius: 8,
                      ),
                  ],
                ),
              ),
            ),
    );
    final amounts = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 4,
      children: [
        Text('本月已用流量', style: caption),
        Wrap(
          spacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(formatDashboardBytes(usage?.monthlyBytes), style: number),
            if (quota != null && quota > 0)
              Tooltip(
                message: '订阅上报总额度',
                child: Text(
                  '/ ${formatDashboardBytes(quota)}',
                  style: number?.copyWith(
                    color: t.tertiary,
                    fontSize: t.dark ? 16 : 14,
                  ),
                ),
              ),
          ],
        ),
      ],
    );
    final expiryLabel = Tooltip(
      message: expiry,
      excludeFromSemantics: true,
      child: AckwrapFlagText(
        expiry,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.titleSmall?.copyWith(
          color: t.dark
              ? (days != null && days <= 7 ? t.warning : t.text)
              : (days == null ? t.secondary : t.accentHover),
          fontSize: t.dark ? null : 12,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        if (t.dark)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 8,
            children: [
              Expanded(flex: 2, child: amounts),
              Expanded(
                child: Container(
                  padding: const EdgeInsetsDirectional.only(start: 8),
                  decoration: BoxDecoration(
                    border: BorderDirectional(start: BorderSide(color: t.line)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 4,
                    children: [
                      Text('最近到期订阅', style: caption),
                      expiryLabel,
                    ],
                  ),
                ),
              ),
            ],
          )
        else
          Wrap(
            spacing: 10,
            runSpacing: 5,
            crossAxisAlignment: WrapCrossAlignment.end,
            children: [
              amounts,
              Semantics(
                label: '最近到期订阅',
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: days == null ? t.inset : t.amberSoft,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: expiryLabel,
                ),
              ),
            ],
          ),
        if (ratio == null)
          bar
        else
          Semantics(
            label: '本机已用流量相对订阅上报额度，仅供参考',
            value: '${(ratio * 100).round()}%',
            child: bar,
          ),
        Text(
          usage != null && (quota == null || quota == 0)
              ? '暂无订阅上报额度。'
              : '本机统计，订阅额度仅供参考。',
          style: caption,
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
