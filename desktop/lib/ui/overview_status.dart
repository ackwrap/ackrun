part of 'overview_page.dart';

class _CoreControlPanel extends StatelessWidget {
  const _CoreControlPanel({
    super.key,
    required this.session,
    required this.settings,
    this.onOpenNetwork,
  });

  final DesktopSession session;
  final DesktopSettingsApi? settings;
  final VoidCallback? onOpenNetwork;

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
    return Card(
      key: const ValueKey('dashboard-core'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(21),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _CoreToolbar(session: session, settings: settings, status: status),
            if (checking || pending != null) ...[
              const SizedBox(height: 8),
              LinearProgressIndicator(
                minHeight: 2,
                semanticsLabel: '正在${pending ?? '连接本机服务'}',
              ),
              if (pending != null)
                Text('正在$pending…', style: theme.textTheme.labelMedium),
            ],
            if (session.configError case final error?) ...[
              const SizedBox(height: 12),
              AckwrapNotice(message: error, isError: true),
            ] else if (session.isOnline &&
                session.config?.hasConfig == false) ...[
              const SizedBox(height: 12),
              AckwrapNotice(
                message: '当前没有配置文件，请生成配置后启动。',
                actionLabel: '生成默认配置',
                onAction: session.canGenerateDefault
                    ? () => _confirmDefaultConfig(context)
                    : null,
              ),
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
                if (onOpenNetwork != null)
                  TextButton(
                    onPressed: onOpenNetwork,
                    style: TextButton.styleFrom(
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      minimumSize: Size.zero,
                      padding: const EdgeInsets.symmetric(vertical: 2),
                    ),
                    child: Text(
                      '网络与防火墙',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.primary,
                        decoration: TextDecoration.underline,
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

  Future<void> _confirmDefaultConfig(BuildContext context) async {
    if (!session.canGenerateDefault) return;
    final owner = session.connectionIdentity;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AckwrapDialog(
        title: const Text('生成默认配置？'),
        size: AckwrapDialogSize.small,
        content: const Text(
          '后端会生成并选用最小配置，不会启动核心。默认 Mixed 监听所有网卡；'
          '若只需本机访问，请到配置生成页生成环回监听配置。',
        ),
        actions: [
          OutlinedButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('确认生成'),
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
