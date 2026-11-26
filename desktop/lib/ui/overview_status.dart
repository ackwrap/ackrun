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
      'starting' => '启动中',
      'stopping' => '停止中',
      'stopped' => '已停止',
      'no_config' => '等待配置',
      'error' => '核心异常',
      'not_installed' => '核心不可用',
      _ when checking => '读取中',
      _ => '未连接',
    };
    final narrow = MediaQuery.sizeOf(context).width < 640;
    final canSchedule = settings != null && session.isOnline && pending == null;
    return Card(
      key: const ValueKey('dashboard-core'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(21),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              spacing: narrow ? 8 : 16,
              crossAxisAlignment: narrow
                  ? CrossAxisAlignment.start
                  : CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Wrap(
                    spacing: narrow ? 6 : 12,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Icon(
                        Icons.power_settings_new_rounded,
                        size: 20,
                        color: colors.primary,
                      ),
                      Text('内嵌 sing-box', style: theme.textTheme.titleSmall),
                      AckwrapStatusPill(
                        label: status,
                        highlight: running,
                        isError: info?.status == 'error',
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
                      OutlinedButton.icon(
                        style:
                            ackwrapButtonStyle(
                              context,
                              size: AckwrapButtonSize.small,
                            ).copyWith(
                              padding: WidgetStatePropertyAll(
                                EdgeInsets.symmetric(
                                  horizontal: narrow ? 8 : 12,
                                  vertical: 2,
                                ),
                              ),
                            ),
                        onPressed: canSchedule
                            ? () => showRestartSchedule(context, settings!)
                            : null,
                        icon: const Icon(Icons.schedule_rounded, size: 14),
                        label: const Text('定时重启'),
                      ),
                    ],
                  ),
                ),
                _CoreActions(session: session, running: running),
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
            const SizedBox(height: 20),
            const Divider(height: 1),
            const SizedBox(height: 16),
            LayoutBuilder(
              builder: (context, constraints) {
                final children = [
                  _UsageStrip(session: session),
                  for (final mode in ManagedMode.values)
                    _ModeStrip(session: session, mode: mode),
                ];
                if (MediaQuery.sizeOf(context).width >= 1024 &&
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
                  spacing: 16,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: children,
                );
              },
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 12,
              runSpacing: 4,
              children: [
                Text(
                  running
                      ? '停止核心后可修改模式。'
                      : 'TUN 用于透明代理；Mixed 供客户端设置 HTTP / SOCKS 代理。',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.outline,
                    height: 4 / 3,
                  ),
                ),
                Tooltip(
                  message: '请在 WebUI 中管理网络与防火墙',
                  child: Text(
                    '网络与防火墙',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.primary,
                      height: 4 / 3,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _CoreActions extends StatelessWidget {
  const _CoreActions({required this.session, required this.running});

  final DesktopSession session;
  final bool running;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final actions = [
      if (running)
        (CoreAction.stop, '停止核心', Icons.stop_rounded)
      else
        (CoreAction.start, '启动核心', Icons.play_arrow_rounded),
      (CoreAction.restart, '重启核心', Icons.restart_alt_rounded),
      (CoreAction.reload, '重载配置', Icons.sync_rounded),
    ];
    return PopupMenuButton<CoreAction>(
      tooltip: '更多核心操作',
      icon: const Icon(Icons.more_horiz_rounded, size: 16),
      style: ackwrapButtonStyle(context).copyWith(
        minimumSize: const WidgetStatePropertyAll(Size.square(32)),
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
        for (final (action, label, icon) in actions)
          PopupMenuItem(
            value: action,
            height: 32,
            enabled: session.canRunCoreAction(action),
            child: Row(
              spacing: 8,
              children: [Icon(icon, size: 14), Text(label)],
            ),
          ),
      ],
      onSelected: session.runCoreAction,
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
        builder: (context) => AckwrapDialog(
          size: AckwrapDialogSize.small,
          title: Text('切换到 ${mode.options[value]}？'),
          content: const Text('只保存入站模式，不会启动核心。Windows 上启动 TUN 可能需要管理员权限。'),
          actions: [
            OutlinedButton(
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
      spacing: 8,
      children: [
        Text(
          mode.label,
          style: theme.textTheme.bodySmall?.copyWith(
            color: colors.onSurfaceVariant,
            height: 4 / 3,
          ),
        ),
        AckwrapModeGroup(
          options: mode.options,
          value: current,
          onChanged: canChange ? (value) => _change(context, value) : null,
          optionKey: (value) => ValueKey((mode, value)),
          dimLocked: true,
        ),
      ],
    );
  }
}
