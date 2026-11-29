import 'dart:async';
import 'dart:math' as math;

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
import 'workspace_page_insets.dart';
import '../l10n/desktop_language.dart';

part 'overview_activity.dart';
part 'overview_probes.dart';
part 'overview_puppy.dart';
part 'overview_sections.dart';
part 'overview_status.dart';
part 'overview_toolbar.dart';

const _gap = 13.0;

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
    // Let the dashboard fill the workspace as in the WebUI. These sections
    // retain live state when resizing; only their inner lists are lazy.
    return SingleChildScrollView(
      key: const ValueKey('overview-scroll'),
      padding:
          WorkspacePageInsets.maybeOf(context) ??
          WorkspacePageInsets.forWidth(MediaQuery.sizeOf(context).width),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LayoutBuilder(
            builder: (context, constraints) => _WalkingPuppy(
              trackWidth: constraints.maxWidth,
              visible: session.windowVisible,
            ),
          ),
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
    final t = AckwrapTokens.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 16, color: t.accent),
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
        ? '${days <= 0 ? strings.due : strings.days(days.toString())}'
              '${expiryName == null || expiryName.isEmpty ? '' : ' · $expiryName'}'
        : usage.expiredCount > 0
        ? strings.due2
        : strings.notYet2;
    final quota = usage?.subscriptionBytes;
    final ratio = usage != null && quota != null && quota > 0
        ? (usage.monthlyBytes / quota).clamp(0.0, 1.0).toDouble()
        : null;
    final caption = theme.textTheme.bodySmall?.copyWith(
      color: t.tertiary,
      height: 4 / 3,
    );
    final number = theme.textTheme.titleLarge?.copyWith(
      fontSize: 28,
      height: 1.12,
      fontWeight: FontWeight.w700,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final bar = Container(
      height: 6,
      decoration: BoxDecoration(
        color: t.inset,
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
                      t.dark ? t.warning : const Color(0xfff0ba51),
                    ],
                  ),
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
            ),
    );
    final meter = ratio == null
        ? bar
        : Semantics(
            label: strings.localTrafficComparedWithQuota,
            value: '${(ratio * 100).round()}%',
            child: bar,
          );
    final amounts = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 3,
      children: [
        Text(strings.monthlyTrafficUsed, style: caption),
        Wrap(
          spacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(formatDashboardBytes(usage?.monthlyBytes), style: number),
            if (quota != null && quota > 0)
              Tooltip(
                message: strings.subscriptionTotal,
                child: Text(
                  '/ ${formatDashboardBytes(quota)}',
                  style: number?.copyWith(
                    color: t.tertiary,
                    fontSize: 16,
                    fontWeight: FontWeight.w500,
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
          color: days == null ? t.secondary : t.accentHover,
          fontSize: 12,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 4,
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 5,
          crossAxisAlignment: WrapCrossAlignment.end,
          children: [
            amounts,
            Semantics(
              label: strings.nextSubscriptionExpiry,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: days == null ? t.inset : t.amberSoft,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: expiryLabel,
              ),
            ),
          ],
        ),
        LayoutBuilder(
          builder: (context, size) => Stack(
            fit: StackFit.passthrough,
            clipBehavior: Clip.none,
            children: [
              meter,
              if (size.maxWidth >= MediaQuery.textScalerOf(context).scale(326))
                const PositionedDirectional(
                  bottom: -9,
                  end: 21,
                  child: AckwrapCreamSticker(CreamSticker.squirrel, width: 36),
                ),
            ],
          ),
        ),
        Text(
          usage != null && (quota == null || quota == 0)
              ? strings.noSubscriptionsAvailable
              : strings.subscriptionsCountedForReferencePurposesOnly,
          style: caption,
        ),
        if (session.usageUnavailable || usage?.recordingError == true)
          Text(
            session.usageUnavailable
                ? strings.subscriptionsNotAvailableForTimeBeing
                : strings.trafficRecordsAbnormalShowingCumulativeUsage,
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
