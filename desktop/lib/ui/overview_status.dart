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
      child: Container(
        constraints: BoxConstraints(minHeight: t.dark ? 0 : 166),
        decoration: t.dark
            ? null
            : BoxDecoration(
                borderRadius: BorderRadius.circular(t.radiusCard),
                gradient: RadialGradient(
                  center: Alignment.topLeft,
                  radius: 1.5,
                  colors: [
                    t.amberSoft.withValues(alpha: .20),
                    t.amberSoft.withValues(alpha: 0),
                  ],
                ),
              ),
        padding: t.dark
            ? const EdgeInsets.all(21)
            : const EdgeInsets.fromLTRB(16, 14, 16, 7),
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
            SizedBox(height: t.dark ? 20 : 12),
            const Divider(height: 1),
            SizedBox(height: t.dark ? 16 : 10),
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
    final t = AckwrapTokens.of(context);
    final current = session.modeValue(mode);
    final canChange = session.canChangeMode(mode);
    final group = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: t.dark ? 8 : 4,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              mode.label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: t.dark ? colors.onSurfaceVariant : t.text,
                height: 4 / 3,
                fontWeight: t.dark ? null : FontWeight.w600,
              ),
            ),
            if (!t.dark && session.runtime?.isRunning == true)
              Tooltip(
                message: '停止核心后可修改模式',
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
          onChanged: canChange ? (value) => _change(context, value) : null,
          optionKey: (value) => ValueKey((mode, value)),
          outlinedPill: !t.dark,
          dimLocked: true,
        ),
      ],
    );
    if (t.dark) return group;
    return LayoutBuilder(
      builder: (context, constraints) => Stack(
        clipBehavior: Clip.none,
        children: [
          group,
          if (constraints.maxWidth >=
              MediaQuery.textScalerOf(context).scale(202))
            PositionedDirectional(
              top: -4,
              start: mode == ManagedMode.inbound ? 53 : null,
              end: mode == ManagedMode.inbound ? null : 22,
              child: AckwrapCreamSticker(
                mode == ManagedMode.inbound
                    ? CreamSticker.puppy
                    : CreamSticker.wavingCat,
                width: 34,
              ),
            ),
        ],
      ),
    );
  }
}
