part of 'overview_page.dart';

class _CoreControlPanel extends StatelessWidget {
  const _CoreControlPanel({
    super.key,
    required this.session,
    required this.settings,
  });

  final DesktopSession session;
  final DesktopSettingsApi? settings;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final t = AckwrapTokens.of(context);
    final info = session.runtime;
    final vpn = SystemVpnScope.maybeOf(context);
    final pending = session.pendingAction;
    final checking = session.status == ConnectionStatus.checking;
    final starting = info?.status == 'starting';
    final chase =
        vpn?.pending == true ||
        checking ||
        starting ||
        switch (session.pendingCoreAction) {
          CoreAction.start || CoreAction.restart || CoreAction.reload => true,
          _ => false,
        };
    final progressLabel = strings.inProgress(
      pending ?? (starting ? strings.startCore : strings.connectLocalService),
    );
    final status = switch (info?.status) {
      'running' => strings.running,
      'starting' => strings.starting,
      'stopping' => strings.stopping,
      'stopped' => strings.stopped,
      'no_config' => vpn == null ? strings.waitingForConfig : strings.stopped,
      'error' => strings.coreAnomaly,
      'not_installed' => strings.coreNotAvailable,
      _ when checking => strings.reading4,
      _ => strings.notConnected,
    };
    return Card(
      key: const ValueKey('dashboard-core'),
      margin: EdgeInsets.zero,
      child: Container(
        constraints: BoxConstraints(minHeight: vpn != null ? 0 : 166),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(t.radiusCard),
          gradient: RadialGradient(
            center: Alignment.topLeft,
            radius: 1.5,
            colors: [
              t.amberSoft.withValues(alpha: t.dark ? .09 : .20),
              t.amberSoft.withValues(alpha: 0),
            ],
          ),
        ),
        padding: vpn != null
            ? const EdgeInsets.fromLTRB(12, 10, 12, 10)
            : const EdgeInsets.fromLTRB(16, 14, 16, 7),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _CoreToolbar(
              session: session,
              settings: settings,
              status: status,
              chaseProgressLabel: chase ? progressLabel : null,
            ),
            if (pending != null) ...[
              const SizedBox(height: 8),
              if (!chase && !MediaQuery.disableAnimationsOf(context))
                LinearProgressIndicator(
                  minHeight: 2,
                  semanticsLabel: progressLabel,
                ),
              Text(
                strings.iMWorkingOn(pending),
                style: theme.textTheme.labelMedium,
              ),
            ],
            if (session.configError case final error?) ...[
              SizedBox(height: vpn != null ? 8 : 12),
              AckwrapNotice(message: error, isError: true),
            ] else if (vpn == null && session.isOnline &&
                session.config?.hasConfig == false) ...[
              const SizedBox(height: 12),
              AckwrapNotice(
                message: strings.noConfigurationFileCurrentlyAvailableStart,
                actionLabel: strings.generateDefaultConfig,
                onAction: session.canGenerateDefault
                    ? () => _confirmDefaultConfig(context)
                    : null,
              ),
            ],
            if (session.modeChangeBlockReason case final reason?) ...[
              SizedBox(height: vpn != null ? 8 : 12),
              AckwrapNotice(
                message: reason,
                isError: true,
                actionLabel: strings.settings,
                onAction: () => session.goTo(DesktopPage.settings),
              ),
            ],
            SizedBox(height: vpn != null ? 7 : 12),
            const Divider(height: 1),
            SizedBox(height: vpn != null ? 7 : 10),
            LayoutBuilder(
              builder: (context, constraints) {
                final children = [
                  _UsageStrip(session: session),
                  for (final mode in ManagedMode.values)
                    _ModeStrip(session: session, mode: mode),
                ];
                if (MediaQuery.sizeOf(context).width >= workspaceWideWidth &&
                    constraints.maxWidth >=
                        MediaQuery.textScalerOf(context).scale(640)) {
                  return Row(
                    spacing: 16,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final child in children) Expanded(child: child),
                    ],
                  );
                }
                return Column(
                  spacing: vpn != null ? 8 : 16,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: children,
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmDefaultConfig(BuildContext context) async {
    if (!session.canGenerateDefault) return;
    final owner = session.connectionIdentity;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AckwrapDialog(
        title: Text(strings.generateDefaultConfiguration),
        size: AckwrapDialogSize.small,
        content: Text(strings.backendGeneratesAndSelectsMinimumConfiguration),
        actions: [
          OutlinedButton(
            onPressed: () => Navigator.pop(context),
            child: Text(strings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(strings.confirmGenerate),
          ),
        ],
      ),
    );
    if (context.mounted && confirmed == true) session.generateDefault(owner);
  }
}

class _ModeStrip extends StatelessWidget {
  const _ModeStrip({required this.session, required this.mode});

  final DesktopSession session;
  final ManagedMode mode;

  Future<void> _change(BuildContext context, String value) async {
    if (!session.canChangeMode(mode) || session.modeValue(mode) == value) {
      return;
    }
    final owner = session.connectionIdentity;
    if (mode == ManagedMode.inbound && value != 'mixed') {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AckwrapDialog(
          size: AckwrapDialogSize.small,
          title: Text(strings.switchTo((mode.options[value]).toString())),
          content: Text(strings.savesStationAccessOnlyCoreNot),
          actions: [
            OutlinedButton(
              onPressed: () => Navigator.pop(context),
              child: Text(strings.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(strings.confirmSwitch),
            ),
          ],
        ),
      );
      if (!context.mounted || confirmed != true) return;
    }
    session.changeMode(owner, mode, value);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final t = AckwrapTokens.of(context);
    final current = session.modeValue(mode);
    final vpn = SystemVpnScope.maybeOf(context);
    final canChange = session.canChangeMode(mode) &&
        vpn?.pending != true && vpn?.connected != true;
    final group = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: vpn != null ? 2 : 4,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              mode.label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: t.text,
                height: 4 / 3,
                fontWeight: FontWeight.w600,
              ),
            ),
            if (session.runtime?.isRunning == true ||
                session.modeChangeBlockReason != null)
              Tooltip(
                message:
                    session.modeChangeBlockReason ??
                    strings.modeCanBeModifiedWhenCore,
                child: Icon(
                  Icons.lock_outline_rounded,
                  size: 12,
                  color: t.tertiary,
                ),
              ),
          ],
        ),
        AckwrapModeGroup(
          options: mode.options,
          value: current,
          onChanged: !canChange ? null : (value) {
            if (vpn != null && mode == ManagedMode.inbound && value == 'mixed') {
              AckwrapToastHost.show(context, desktopLocale.languageCode == 'zh'
                  ? '系统 VPN 需要 TUN 或 TUN + Mixed'
                  : 'System VPN requires TUN or TUN + Mixed.');
              return;
            }
            _change(context, value);
          },
          optionKey: (value) => ValueKey((mode, value)),
          outlinedPill: true,
          slideDuration: DesktopMotion.durationOf(
            context,
            DesktopMotion.transition,
          ),
          slideCurve: DesktopMotion.rebound,
        ),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) => Stack(
        clipBehavior: Clip.none,
        children: [
          group,
          if ((vpn == null ||
                  mode != ManagedMode.inbound ||
                  desktopLocale.languageCode == 'zh') &&
              constraints.maxWidth >=
                  MediaQuery.textScalerOf(context).scale(202))
            PositionedDirectional(
              top: vpn != null ? -6 : -4,
              start: mode == ManagedMode.inbound
                  ? (vpn == null
                        ? 53
                        : MediaQuery.textScalerOf(context).scale(53))
                  : null,
              end: mode == ManagedMode.inbound ? null : 22,
              child: DesktopMotionCue(
                key: ValueKey(('dashboard-mode-reaction', mode)),
                trigger: current,
                builder: (_, phase, child) => Transform.translate(
                  offset: Offset(0, -4 * math.sin(math.pi * phase)),
                  child: child,
                ),
                child: AckwrapCreamSticker(
                  mode == ManagedMode.inbound
                      ? CreamSticker.puppy
                      : CreamSticker.wavingCat,
                  width: 34,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
