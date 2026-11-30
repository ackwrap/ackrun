part of 'overview_page.dart';

typedef _CoreCommand = ({String label, IconData icon, VoidCallback? run});

class _CoreToolbar extends StatefulWidget {
  const _CoreToolbar({
    required this.session,
    required this.settings,
    required this.status,
  });

  final DesktopSession session;
  final DesktopSettingsApi? settings;
  final String status;

  @override
  State<_CoreToolbar> createState() => _CoreToolbarState();
}

class _CoreToolbarState extends State<_CoreToolbar> {
  static const _buttonSize = AckwrapButtonSize.small;
  static const _gap = 8.0;
  static const _icon = 14.0;
  static const _iconGap = 6.0;
  final _dialogs = SourceDialogScope();

  @override
  void dispose() {
    _dialogs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final settings = widget.settings;
    final runtime = session.runtime;
    final running = runtime?.isRunning ?? false;
    final owner = session.connectionIdentity;
    final theme = Theme.of(context);
    final t = AckwrapTokens.of(context);
    final status = widget.status;
    final title = MediaQuery.sizeOf(context).width < workspaceWideWidth
        ? strings.core
        : 'sing-box';
    final version = runtime?.version ?? '';
    final ready =
        settings != null && session.isOnline && session.pendingAction == null;
    bool current() =>
        mounted &&
        identical(owner, session.connectionIdentity) &&
        session.page == DesktopPage.overview;
    bool settingsReady() =>
        current() &&
        identical(widget.settings, settings) &&
        session.isOnline &&
        session.pendingAction == null;

    _CoreCommand core(CoreAction action, String label, IconData icon) => (
      label: label,
      icon: icon,
      run: session.canRunCoreAction(action)
          ? () {
              if (current()) session.runCoreAction(action);
            }
          : null,
    );
    final power = running
        ? core(CoreAction.stop, strings.stopCore, Icons.stop_rounded)
        : core(CoreAction.start, strings.startCore, Icons.play_arrow_rounded);
    final restart = core(
      CoreAction.restart,
      strings.restartCore,
      Icons.restart_alt_rounded,
    );
    final reload = core(
      CoreAction.reload,
      strings.reloadConfiguration,
      Icons.sync_rounded,
    );
    final secondary = <_CoreCommand>[
      (
        label: strings.checkForUpdates,
        icon: Icons.system_update_alt_rounded,
        run: ready
            ? () {
                if (!settingsReady()) return;
                _dialogs.show<void>(
                  context,
                  (_) => AppUpdateDialog(api: settings),
                );
              }
            : null,
      ),
      (
        label: strings.mixedAuthentication,
        icon: Icons.key_rounded,
        run: ready && runtime != null && session.inboundMode != null
            ? () {
                if (!settingsReady()) return;
                _dialogs.show<void>(
                  context,
                  (_) => MixedAuthDialog(
                    api: settings,
                    mixedEnabled: session.inboundMode != 'tun',
                    endpoint: session.endpoint,
                    port: session.runtime?.proxyPort,
                    canSave: settingsReady,
                    onSaved: () {
                      if (current()) session.refresh();
                    },
                  ),
                );
              }
            : null,
      ),
    ];
    final actions = [power, restart, reload, ...secondary];
    final primary = [if (!running) power, restart, reload];
    final schedule = (
      label: strings.rebootOnSchedule,
      icon: Icons.schedule_rounded,
      run: ready
          ? () {
              if (settingsReady() && !_dialogs.isOpen) {
                showRestartSchedule(context, settings);
              }
            }
          : null,
    );
    final shape = WidgetStatePropertyAll(
      RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    );
    final defaultStyle = ackwrapButtonStyle(context, size: _buttonSize)
        .copyWith(
          shape: shape,
          backgroundColor: WidgetStateProperty.resolveWith(
            (states) =>
                states.contains(WidgetState.hovered) ? t.rowHover : t.inset,
          ),
          side: WidgetStateProperty.resolveWith(
            (states) => BorderSide(
              color: states.contains(WidgetState.focused)
                  ? t.accent
                  : t.cardBorder,
            ),
          ),
        );
    double textWidth(String text, TextStyle? style) {
      final painter = TextPainter(
        text: TextSpan(
          text: text,
          style: DefaultTextStyle.of(context).style.merge(style),
        ),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout();
      final width = painter.width.ceilToDouble();
      painter.dispose();
      return width;
    }

    double buttonWidth(_CoreCommand command) =>
        textWidth(command.label, defaultStyle.textStyle?.resolve({})) +
        2 * _buttonSize.inset +
        _icon +
        _iconGap;
    final statusWidth =
        20 +
        textWidth(title, theme.textTheme.titleSmall) +
        textWidth(
          status,
          theme.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w600),
        ) +
        18 +
        buttonWidth(schedule) +
        (version.isEmpty
            ? 3 * _gap
            : 4 * _gap + textWidth(version, theme.textTheme.bodySmall));
    final actionsWidth =
        primary.fold(0.0, (width, command) => width + buttonWidth(command)) +
        (primary.length - 1) * _gap +
        32 +
        _gap;

    Widget button(_CoreCommand command, {bool primary = false}) =>
        OutlinedButton(
          style: primary
              ? ackwrapButtonStyle(
                  context,
                  size: _buttonSize,
                  variant: AckwrapButtonVariant.primary,
                ).copyWith(shape: shape)
              : defaultStyle,
          onPressed: command.run,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: _iconGap,
            children: [
              Icon(command.icon, size: _icon),
              Flexible(child: Text(command.label)),
            ],
          ),
        );

    return LayoutBuilder(
      builder: (context, constraints) {
        // Use the actual available width and scaled labels, not window presets.
        final fits =
            statusWidth + 2 * _gap + actionsWidth <= constraints.maxWidth;
        final overflow = fits ? [if (running) power, ...secondary] : actions;
        final puppyInline =
            statusWidth +
                (fits ? actionsWidth : 32) +
                4 * _gap +
                _RunningPuppy.minimumTrackWidth <=
            constraints.maxWidth;
        final puppy = LayoutBuilder(
          builder: (context, constraints) => _RunningPuppy(
            trackWidth: constraints.maxWidth,
            visible: session.windowVisible,
          ),
        );
        final statusGroup = Wrap(
          spacing: _gap,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Icon(
              Icons.power_settings_new_rounded,
              size: 20,
              color: theme.colorScheme.primary,
            ),
            Text(title, style: theme.textTheme.titleSmall),
            AckwrapStatusPill(
              label: status,
              highlight: running,
              isError: runtime?.status == 'error',
            ),
            if (version.isNotEmpty)
              Text(
                version,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.outline,
                ),
              ),
            button(schedule),
          ],
        );
        final toolbar = Row(
          spacing: 2 * _gap,
          children: [
            if (puppyInline) ...[
              statusGroup,
              Expanded(child: puppy),
            ] else
              Expanded(child: statusGroup),
            Row(
              spacing: _gap,
              children: [
                if (fits)
                  for (final command in primary)
                    button(command, primary: command == power && !running),
                if (overflow.isNotEmpty)
                  PopupMenuButton<int>(
                    tooltip: strings.moreCoreActions,
                    icon: const Icon(Icons.more_horiz_rounded, size: 16),
                    style: defaultStyle.copyWith(
                      minimumSize: const WidgetStatePropertyAll(
                        Size.square(32),
                      ),
                      padding: const WidgetStatePropertyAll(EdgeInsets.zero),
                    ),
                    enabled: session.pendingAction == null,
                    position: PopupMenuPosition.under,
                    offset: const Offset(0, 8),
                    color: t.elevated,
                    surfaceTintColor: Colors.transparent,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(t.radiusLarge),
                      side: BorderSide(color: t.border),
                    ),
                    itemBuilder: (_) => [
                      for (final (index, command) in overflow.indexed)
                        PopupMenuItem(
                          value: index,
                          height: 32,
                          enabled: command.run != null,
                          child: Row(
                            spacing: _gap,
                            children: [
                              Icon(
                                command.icon,
                                size: _icon,
                                color: running && command == power
                                    ? t.error
                                    : null,
                              ),
                              Flexible(
                                child: Text(
                                  command.label,
                                  style: running && command == power
                                      ? TextStyle(color: t.error)
                                      : null,
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                    onSelected: (index) => overflow[index].run?.call(),
                  ),
              ],
            ),
          ],
        );
        return puppyInline
            ? toolbar
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [toolbar, puppy],
              );
      },
    );
  }
}
