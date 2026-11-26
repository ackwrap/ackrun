part of 'overview_page.dart';

enum _ExtraCoreAction { restart, schedule }

class _CoreControlPanel extends StatelessWidget {
  const _CoreControlPanel({required this.session, required this.settings});

  final DesktopSession session;
  final DesktopSettingsApi? settings;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final info = session.runtime;
    final running = info?.isRunning == true;
    final pending = session.pendingAction;
    final checking = session.status == ConnectionStatus.checking;
    final status = switch (info?.status) {
      'running' => '运行中',
      'starting' => '启动中',
      'stopping' => '停止中',
      'stopped' => '已停止',
      'no_config' => '等待配置',
      'error' => '核心异常',
      'not_installed' => '核心不可用',
      _ when checking => '连接中',
      _ => '未连接',
    };
    final statusColor = running
        ? colors.onSecondaryContainer
        : info?.status == 'error'
        ? colors.error
        : colors.outline;
    final action = running ? CoreAction.stop : CoreAction.start;
    final onPower = session.canRunCoreAction(action)
        ? () => session.runCoreAction(action)
        : null;
    final canRestart = session.canRunCoreAction(CoreAction.restart);
    final canSchedule = settings != null && session.isOnline && pending == null;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 16,
              runSpacing: 12,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 12,
                  children: [
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: colors.primaryContainer,
                        borderRadius: BorderRadius.circular(9),
                      ),
                      child: SizedBox.square(
                        dimension: 38,
                        child: Icon(
                          Icons.power_settings_new_rounded,
                          size: 20,
                          color: colors.onPrimaryContainer,
                        ),
                      ),
                    ),
                    Flexible(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 2,
                        children: [
                          Text(
                            '内嵌 sing-box',
                            style: theme.textTheme.titleLarge,
                          ),
                          Wrap(
                            spacing: 10,
                            runSpacing: 1,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                spacing: 5,
                                children: [
                                  Icon(
                                    Icons.circle,
                                    size: 7,
                                    color: statusColor,
                                  ),
                                  Text(
                                    status,
                                    style: theme.textTheme.labelMedium
                                        ?.copyWith(color: statusColor),
                                  ),
                                ],
                              ),
                              if (info case RuntimeInfo(
                                :final version,
                              ) when version.isNotEmpty)
                                Text(
                                  version,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: colors.outline,
                                  ),
                                ),
                              if (running && info?.coreUptimeSeconds != null)
                                _Uptime(
                                  key: ObjectKey(session.connectionIdentity),
                                  snapshot: info!,
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                Wrap(
                  spacing: 7,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    FilledButton.icon(
                      onPressed: onPower,
                      style: running
                          ? FilledButton.styleFrom(
                              backgroundColor: colors.surfaceContainerHigh,
                              foregroundColor: colors.onSurface,
                            )
                          : null,
                      icon: Icon(
                        running ? Icons.stop_rounded : Icons.play_arrow_rounded,
                        size: 17,
                      ),
                      label: Text(running ? '停止核心' : '启动核心'),
                    ),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: colors.onSurfaceVariant,
                      ),
                      onPressed: session.canRunCoreAction(CoreAction.reload)
                          ? () => session.runCoreAction(CoreAction.reload)
                          : null,
                      icon: const Icon(Icons.sync_rounded, size: 16),
                      label: const Text('重载配置'),
                    ),
                    PopupMenuButton<_ExtraCoreAction>(
                      tooltip: '更多核心操作',
                      icon: const Icon(Icons.more_horiz_rounded, size: 20),
                      style: IconButton.styleFrom(
                        minimumSize: const Size.square(36),
                        padding: const EdgeInsets.all(6),
                        side: BorderSide(color: colors.outlineVariant),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      enabled: canRestart || canSchedule,
                      itemBuilder: (_) => [
                        PopupMenuItem(
                          value: _ExtraCoreAction.restart,
                          height: 40,
                          enabled: session.canRunCoreAction(CoreAction.restart),
                          child: const Text('重启核心'),
                        ),
                        if (settings != null)
                          PopupMenuItem(
                            value: _ExtraCoreAction.schedule,
                            height: 40,
                            enabled: canSchedule,
                            child: const Text('定时重启'),
                          ),
                      ],
                      onSelected: (action) {
                        switch (action) {
                          case _ExtraCoreAction.restart:
                            session.runCoreAction(CoreAction.restart);
                          case _ExtraCoreAction.schedule:
                            if (settings case final api?
                                when session.isOnline &&
                                    session.pendingAction == null) {
                              showRestartSchedule(context, api);
                            }
                        }
                      },
                    ),
                  ],
                ),
              ],
            ),
            if (checking || pending != null) ...[
              const SizedBox(height: 8),
              LinearProgressIndicator(
                minHeight: 2,
                semanticsLabel: '正在${pending ?? '连接本机服务'}',
              ),
              if (pending != null)
                Text('正在$pending…', style: theme.textTheme.labelMedium),
            ],
            const Divider(height: 23),
            LayoutBuilder(
              builder: (context, constraints) {
                final children = [
                  _UsageStrip(session: session),
                  for (final mode in ManagedMode.values)
                    _ModeStrip(session: session, mode: mode),
                ];
                if (constraints.maxWidth >=
                    MediaQuery.textScalerOf(context).scale(670)) {
                  return Row(
                    spacing: 16,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final child in children) Expanded(child: child),
                    ],
                  );
                }
                return Column(
                  spacing: 12,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: children,
                );
              },
            ),
            if (running)
              Padding(
                padding: const EdgeInsets.only(top: 9),
                child: Text(
                  '停止核心后可修改模式。',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.outline,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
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
        builder: (context) => AlertDialog(
          title: Text('切换到 ${mode.options[value]}？'),
          content: const Text('只保存入站模式，不会启动核心。Windows 上启动 TUN 可能需要管理员权限。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('确认切换'),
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
    final colors = theme.colorScheme;
    final current = session.modeValue(mode);
    final canChange = session.canChangeMode(mode);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 6,
      children: [
        Text(
          mode.label,
          style: theme.textTheme.bodySmall?.copyWith(color: colors.outline),
        ),
        DecoratedBox(
          decoration: BoxDecoration(
            color: colors.surfaceContainer,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 4,
                children: [
                  for (final option in mode.options.entries)
                    Expanded(
                      flex: option.key == 'tun_mixed' ? 4 : 3,
                      child: Semantics(
                        selected: current == option.key,
                        child: TextButton(
                          key: ValueKey((mode, option.key)),
                          style: TextButton.styleFrom(
                            minimumSize: const Size(0, 32),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 3,
                              vertical: 4,
                            ),
                            textStyle: theme.textTheme.labelMedium,
                            foregroundColor: colors.onSurfaceVariant,
                            disabledForegroundColor: current == option.key
                                ? colors.onPrimaryContainer
                                : colors.outline,
                            disabledBackgroundColor: current == option.key
                                ? colors.primaryContainer
                                : Colors.transparent,
                            side: current == option.key
                                ? BorderSide(
                                    color: colors.primary.withValues(
                                      alpha: .45,
                                    ),
                                  )
                                : BorderSide.none,
                          ),
                          onPressed: canChange && current != option.key
                              ? () => _change(context, option.key)
                              : null,
                          child: Text(
                            option.value,
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _Uptime extends StatefulWidget {
  const _Uptime({super.key, required this.snapshot});

  final RuntimeInfo snapshot;

  @override
  State<_Uptime> createState() => _UptimeState();
}

class _UptimeState extends State<_Uptime> {
  final _clock = Stopwatch()..start();
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(
      const Duration(seconds: 1),
      (_) => setState(() {}),
    );
  }

  @override
  void didUpdateWidget(covariant _Uptime oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.snapshot, widget.snapshot)) _clock.reset();
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final time =
        Duration(seconds: widget.snapshot.coreUptimeSeconds!) + _clock.elapsed;
    String pad(int number) => number.toString().padLeft(2, '0');
    final display =
        '${pad(time.inHours)}:${pad(time.inMinutes % 60)}:${pad(time.inSeconds % 60)}';
    final theme = Theme.of(context);
    return Text(
      '运行时长 $display',
      style: theme.textTheme.bodySmall?.copyWith(
        color: theme.colorScheme.outline,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
  }
}
