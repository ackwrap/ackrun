part of 'configuration_page.dart';

enum _ModeKind {
  proxy('代理模式', {'rule': '规则', 'global': '全局', 'direct': '直连'}),
  inbound('入站模式', {'mixed': 'Mixed', 'tun': 'TUN', 'tun_mixed': '双入站'});

  const _ModeKind(this.label, this.options);

  final String label;
  final Map<String, String> options;

  String displayName(String mode) =>
      mode == 'tun_mixed' ? 'TUN + Mixed' : options[mode]!;

  String tooltip(String mode) => switch (mode) {
    'rule' => '按配置中的路由规则分流',
    'global' => '使用全局代理策略',
    'direct' => '使用直连策略',
    'mixed' => '启用 HTTP / SOCKS 混合入站',
    'tun' => '启用 TUN 虚拟网卡入站',
    _ => '同时启用 TUN 和 Mixed 入站',
  };
}

class _ModesPanel extends StatelessWidget {
  const _ModesPanel({
    required this.coreStopped,
    required this.enabled,
    required this.proxy,
    required this.inbound,
    required this.onModeChanged,
  });

  final bool coreStopped;
  final bool enabled;
  final _ConfigRead<String>? proxy;
  final _ConfigRead<String>? inbound;
  final void Function(_ModeKind, String) onModeChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return _ConfigCard(
      icon: Icons.alt_route_rounded,
      title: '模式设置',
      description: '服务的存储值，不代表核心实时生效的模式。',
      children: [
        _ConfigHint(
          icon: coreStopped ? Icons.lock_open_outlined : Icons.lock_outline,
          message: coreStopped ? '核心已停止，可以切换模式。' : '仅在确认核心已停止后才能切换模式。',
          highlight: coreStopped,
        ),
        const SizedBox(height: 12),
        _ModeSelector(
          kind: _ModeKind.proxy,
          read: proxy,
          enabled: enabled,
          onChanged: (mode) => onModeChanged(_ModeKind.proxy, mode),
        ),
        const SizedBox(height: 12),
        _ModeSelector(
          kind: _ModeKind.inbound,
          read: inbound,
          enabled: enabled,
          onChanged: (mode) => onModeChanged(_ModeKind.inbound, mode),
        ),
        const SizedBox(height: 10),
        Text(
          '双入站同时启用 TUN 和 Mixed。TUN 在 Windows 上可能需要管理员权限；切换模式不会启动核心或自动修改系统代理。',
          style: theme.textTheme.bodySmall?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

class _ModeSelector extends StatelessWidget {
  const _ModeSelector({
    required this.kind,
    required this.read,
    required this.enabled,
    required this.onChanged,
  });

  final _ModeKind kind;
  final _ConfigRead<String>? read;
  final bool enabled;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final stored = read?.value;
    final current = stored != null && kind.options.containsKey(stored)
        ? stored
        : null;
    final detail =
        read?.error ??
        (read == null
            ? '正在读取…'
            : current == null
            ? '未报告受支持的存储值，请刷新。'
            : '已存储：${kind.displayName(current)}');
    final failure = current == null && read != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 2,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(kind.label, style: theme.textTheme.labelLarge),
            Text(
              detail,
              style: theme.textTheme.bodySmall?.copyWith(
                color: failure ? colors.error : colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
        const SizedBox(height: 5),
        LayoutBuilder(
          builder: (context, constraints) {
            final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
            final stacked = constraints.maxWidth < 255 * textScale;
            return SegmentedButton<String>(
              key: ValueKey('config-mode-${kind.name}'),
              direction: stacked ? Axis.vertical : Axis.horizontal,
              // The vertical axis is unbounded inside the page's scroll view.
              expandedInsets: stacked ? null : EdgeInsets.zero,
              segments: [
                for (final MapEntry(key: mode, value: label)
                    in kind.options.entries)
                  ButtonSegment(
                    value: mode,
                    label: Text(label),
                    tooltip: kind.tooltip(mode),
                  ),
              ],
              selected: {?current},
              emptySelectionAllowed: current == null,
              onSelectionChanged: enabled && current != null
                  ? (selected) => onChanged(selected.single)
                  : null,
              style: SegmentedButton.styleFrom(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}

class _ConfirmInboundMode extends StatelessWidget {
  const _ConfirmInboundMode({required this.mode});

  final String mode;

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text('改用 $mode 入站？'),
    content: const Text(
      'Windows 上使用 TUN 可能需要管理员权限。此操作只切换服务保存的模式，不会启动核心，也不会自动修改系统代理。',
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(false),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: () => Navigator.of(context).pop(true),
        child: const Text('确认切换'),
      ),
    ],
  );
}
