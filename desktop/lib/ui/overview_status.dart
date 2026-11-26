part of 'overview_page.dart';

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
      'stopped' => '已停止',
      'no_config' => '等待配置',
      'error' => '核心异常',
      'not_installed' => '核心不可用',
      _ when checking => '连接中',
      _ => '未连接',
    };
    final action = running ? CoreAction.stop : CoreAction.start;
    final onPower = session.canRunCoreAction(action)
        ? () => session.runCoreAction(action)
        : null;
    final powerLabel = Text(running ? '停止核心' : '启动核心');
    final usage = _UsageRow(summary: session.usage);
    final modes = [
      for (final mode in ManagedMode.values)
        _ModeStrip(session: session, mode: mode),
    ];
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(15, 12, 15, 13),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 7,
              children: [
                Wrap(
                  spacing: 9,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Icon(
                      Icons.power_settings_new_rounded,
                      size: 19,
                      color: colors.primary,
                    ),
                    Text(
                      '内嵌 sing-box',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    StatusPill(
                      label: status,
                      icon: running ? Icons.circle : Icons.circle_outlined,
                      highlight: running,
                      isError: info?.status == 'error',
                    ),
                    if (info case RuntimeInfo(
                      :final version,
                    ) when version.isNotEmpty)
                      Text(
                        version,
                        style: theme.textTheme.labelMedium?.copyWith(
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
                Wrap(
                  spacing: 7,
                  runSpacing: 4,
                  children: [
                    if (running)
                      OutlinedButton.icon(
                        onPressed: onPower,
                        icon: const Icon(Icons.stop_rounded, size: 16),
                        label: powerLabel,
                      )
                    else
                      FilledButton.icon(
                        onPressed: onPower,
                        icon: const Icon(Icons.play_arrow_rounded, size: 19),
                        label: powerLabel,
                      ),
                    for (final (command, label, icon) in const [
                      (CoreAction.restart, '重启核心', Icons.restart_alt_rounded),
                      (CoreAction.reload, '重载配置', Icons.sync_rounded),
                    ])
                      OutlinedButton.icon(
                        onPressed: session.canRunCoreAction(command)
                            ? () => session.runCoreAction(command)
                            : null,
                        icon: Icon(icon, size: 16),
                        label: Text(label),
                      ),
                    if (settings case final api?)
                      OutlinedButton.icon(
                        onPressed: pending == null
                            ? () => showRestartSchedule(context, api)
                            : null,
                        icon: const Icon(Icons.schedule_outlined, size: 16),
                        label: const Text('定时重启'),
                      ),
                  ],
                ),
              ],
            ),
            if (checking || pending != null) ...[
              const SizedBox(height: 6),
              LinearProgressIndicator(
                minHeight: 2,
                semanticsLabel: '正在${pending ?? '连接本机服务'}',
              ),
              if (pending != null)
                Text('正在$pending…', style: theme.textTheme.labelMedium),
            ],
            const Divider(height: 21),
            LayoutBuilder(
              builder: (context, constraints) {
                final textScale =
                    MediaQuery.textScalerOf(context).scale(13) / 13;
                final scale = math.min(1.35, textScale);
                final modeGroup = _PanelPair(
                  wide: constraints.maxWidth >= 465 * scale,
                  first: modes[0],
                  second: modes[1],
                  firstFlex: 1,
                  secondFlex: 1,
                );
                return _PanelPair(
                  wide: constraints.maxWidth >= 810 * scale,
                  first: usage,
                  second: modeGroup,
                  firstFlex: 4,
                  secondFlex: 6,
                );
              },
            ),
            if (session.usageUnavailable ||
                session.usage?.recordingError == true)
              Padding(
                padding: const EdgeInsets.only(top: 7),
                child: Text(
                  session.usageUnavailable
                      ? '订阅用量暂不可用，可手动刷新。'
                      : '流量记录异常，显示已累计的用量。',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: colors.error,
                  ),
                ),
              ),
            if (running)
              Padding(
                padding: const EdgeInsets.only(top: 7),
                child: Text(
                  '停止核心后可修改模式',
                  style: theme.textTheme.labelSmall?.copyWith(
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

class _UsageRow extends StatelessWidget {
  const _UsageRow({required this.summary});

  final DashboardUsage? summary;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final usage = summary;
    final days = usage?.nextExpiry?.difference(DateTime.now()).inHours;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        color: colors.surfaceContainer,
      ),
      child: Row(
        children: [
          for (final (label, value) in [
            ('本月已用流量', formatDashboardBytes(usage?.monthlyBytes)),
            (
              '订阅总流量',
              usage == null
                  ? '—'
                  : usage.subscriptionBytes == null
                  ? '未提供'
                  : formatDashboardBytes(usage.subscriptionBytes),
            ),
            (
              '最近到期',
              usage == null
                  ? '—'
                  : days != null
                  ? (days < 24 ? '不足 1 天' : '${days ~/ 24} 天')
                  : usage.expiredCount > 0
                  ? '有已到期'
                  : '暂无',
            ),
          ])
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(9, 8, 4, 9),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      overflow: TextOverflow.ellipsis,
                      maxLines: 1,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      value,
                      overflow: TextOverflow.ellipsis,
                      maxLines: 1,
                      style: theme.textTheme.labelLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _ModeStrip extends StatelessWidget {
  const _ModeStrip({required this.session, required this.mode});

  final DesktopSession session;
  final ManagedMode mode;

  Future<void> _change(BuildContext context, String value) async {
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
      children: [
        Text(
          mode.label,
          style: theme.textTheme.labelMedium?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 5),
        DecoratedBox(
          decoration: BoxDecoration(
            color: colors.surfaceContainer,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Padding(
            padding: const EdgeInsets.all(3),
            child: Row(
              children: [
                for (final option in mode.options.entries)
                  Expanded(
                    flex: option.key == 'tun_mixed' ? 4 : 3,
                    child: Semantics(
                      selected: current == option.key,
                      child: Tooltip(
                        message: option.value,
                        excludeFromSemantics: true,
                        child: Material(
                          color: current == option.key
                              ? colors.primaryContainer
                              : Colors.transparent,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                            side: current == option.key
                                ? BorderSide(
                                    color: colors.primary.withValues(
                                      alpha: .45,
                                    ),
                                  )
                                : BorderSide.none,
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            key: ValueKey((mode, option.key)),
                            onTap: canChange && current != option.key
                                ? () => _change(context, option.key)
                                : null,
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(minHeight: 33),
                              child: Center(
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 2,
                                    vertical: 4,
                                  ),
                                  child: Text(
                                    option.value,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: current == option.key
                                          ? colors.onPrimaryContainer
                                          : canChange
                                          ? colors.onSurface
                                          : colors.outline,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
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
      '核心运行 $display',
      style: theme.textTheme.labelSmall?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
  }
}
