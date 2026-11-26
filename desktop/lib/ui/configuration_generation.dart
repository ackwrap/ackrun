part of 'configuration_page.dart';

class _GenerationHeader extends StatelessWidget {
  const _GenerationHeader({
    required this.generating,
    required this.onGenerate,
    required this.onSave,
  });

  final bool generating;
  final VoidCallback? onGenerate, onSave;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final text = Theme.of(context).textTheme;
    final narrow = MediaQuery.sizeOf(context).width < 640;
    final heading = Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 4,
        children: [
          Semantics(
            header: true,
            child: Text(
              '配置生成',
              style: text.headlineSmall?.copyWith(fontSize: narrow ? 23 : 26),
            ),
          ),
          Text(
            '从当前订阅、节点、策略组、路由规则、DNS、Geo 和运行设置生成完整 sing-box 配置',
            style: text.bodySmall?.copyWith(
              height: 5 / 3,
              letterSpacing: 0,
              color: t.secondary,
            ),
          ),
        ],
      ),
    );
    final actions = Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 133),
          child: AckwrapActionButton(
            key: const ValueKey('config-generate'),
            label: generating ? '生成中…' : '生成完整配置',
            icon: Icons.play_arrow_outlined,
            size: AckwrapButtonSize.large,
            variant: AckwrapButtonVariant.primary,
            onPressed: onGenerate,
          ),
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 159),
          child: AckwrapActionButton(
            key: const ValueKey('config-save'),
            label: '保存当前生成结果',
            icon: Icons.save_outlined,
            size: AckwrapButtonSize.large,
            variant: AckwrapButtonVariant.primary,
            onPressed: onSave,
          ),
        ),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final scale = MediaQuery.textScalerOf(context);
        if (constraints.maxWidth < scale.scale(776)) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 12,
            children: [heading, actions],
          );
        }
        return Row(
          spacing: 12,
          children: [
            Expanded(child: heading),
            actions,
          ],
        );
      },
    );
  }
}

class _GeneratePanel extends StatelessWidget {
  const _GeneratePanel({
    required this.formKey,
    required this.port,
    required this.tunIpv4,
    required this.tunIpv6,
    required this.outbound,
    required this.level,
    required this.defaults,
    required this.busy,
    required this.onRetry,
    required this.onParametersChanged,
    required this.onOutbound,
    required this.onLevel,
  });

  final GlobalKey<FormState> formKey;
  final TextEditingController port, tunIpv4, tunIpv6;
  final String? outbound, level;
  final _ConfigRead<ConfigGenerationDefaults>? defaults;
  final bool busy;
  final VoidCallback? onRetry;
  final VoidCallback onParametersChanged;
  final ValueChanged<String?> onOutbound, onLevel;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final label = text.bodySmall?.copyWith(height: 1.6, letterSpacing: 0);
    final previous = defaults?.value;
    final selectedOutbound = outbound ?? previous?.outbound;
    final selectedLevel = level ?? previous?.logLevel;
    return _ConfigSurface(
      key: const ValueKey('config-parameters'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(header: true, child: Text('生成参数', style: text.titleSmall)),
          const SizedBox(height: 4),
          const _ConfigCaption('生成时由内嵌核心校验候选配置，不会修改活动配置。'),
          const SizedBox(height: 16),
          if (defaults?.error case final error?)
            AckwrapNotice(
              message: error,
              isError: true,
              actionLabel: '重试',
              onAction: onRetry,
            )
          else if (previous == null)
            const _ConfigCaption('正在从后端加载配置生成参数…')
          else
            Form(
              key: formKey,
              child: FocusTraversalGroup(
                policy: WidgetOrderTraversalPolicy(),
                child: AckwrapFormColumns(
                  columns: 2,
                  minViewportWidth: 640,
                  minColumnWidth: 192,
                  children: [
                    AckwrapField(
                      label: '默认出站',
                      labelStyle: label,
                      child: AckwrapSelect<String>(
                        fieldKey: const ValueKey('generation-outbound'),
                        value: selectedOutbound ?? '',
                        items: [
                          if (previous.outbound == null)
                            const DropdownMenuItem(
                              value: '',
                              child: Text('沿用服务设置'),
                            ),
                          const DropdownMenuItem(
                            value: 'proxy',
                            child: Text('proxy（策略）'),
                          ),
                          const DropdownMenuItem(
                            value: 'direct',
                            child: Text('direct（直连）'),
                          ),
                        ],
                        onChanged: busy
                            ? null
                            : (value) => onOutbound(value == '' ? null : value),
                      ),
                    ),
                    AckwrapField(
                      label: '日志级别',
                      labelStyle: label,
                      child: AckwrapSelect<String>(
                        fieldKey: const ValueKey('generation-log-level'),
                        value: selectedLevel ?? '',
                        items: [
                          if (previous.logLevel == null)
                            const DropdownMenuItem(
                              value: '',
                              child: Text('沿用服务设置'),
                            ),
                          for (final level in configLogLevels)
                            DropdownMenuItem(value: level, child: Text(level)),
                        ],
                        onChanged: busy
                            ? null
                            : (value) => onLevel(value == '' ? null : value),
                      ),
                    ),
                    AckwrapField(
                      label: 'Mixed 监听地址',
                      labelStyle: label,
                      child: Tooltip(
                        message: '桌面端仅使用环回地址。',
                        child: TextFormField(
                          key: const ValueKey('generation-mixed-listen'),
                          initialValue: '127.0.0.1',
                          readOnly: true,
                          enabled: !busy,
                        ),
                      ),
                    ),
                    AckwrapField(
                      label: 'Mixed 监听端口',
                      labelStyle: label,
                      child: TextFormField(
                        key: const ValueKey('generation-mixed-port'),
                        controller: port,
                        enabled: !busy,
                        onChanged: (_) => onParametersChanged(),
                        keyboardType: TextInputType.number,
                        decoration: InputDecoration(
                          hintText: previous.mixedPort?.toString() ?? '沿用服务设置',
                          errorMaxLines: 2,
                        ),
                        validator: _validateMixedPort,
                      ),
                    ),
                    for (final (ipv6, controller, hint, help) in [
                      (
                        false,
                        tunIpv4,
                        previous.tunIpv4 ?? '172.31.255.1/30',
                        '使用 CIDR，需避开 LAN、Docker 和 VPN 已占用网段。',
                      ),
                      (
                        true,
                        tunIpv6,
                        previous.tunIpv6 ?? 'fdfe:dcba:9875::1/126',
                        '使用 IPv6 CIDR；修改后需重新生成、保存并重载配置。',
                      ),
                    ])
                      AckwrapField(
                        label: 'TUN ${ipv6 ? 'IPv6' : 'IPv4'} 地址',
                        labelStyle: label,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          spacing: 4,
                          children: [
                            TextFormField(
                              key: ValueKey(
                                'generation-tun-${ipv6 ? 'ipv6' : 'ipv4'}',
                              ),
                              controller: controller,
                              enabled: !busy,
                              autocorrect: false,
                              enableSuggestions: false,
                              onChanged: (_) => onParametersChanged(),
                              decoration: InputDecoration(
                                hintText: hint,
                                errorMaxLines: 2,
                              ),
                              validator: (input) {
                                final value = input?.trim() ?? '';
                                return value.isEmpty ||
                                        isConfigCidr(value, ipv6: ipv6)
                                    ? null
                                    : '请输入相应地址族的 CIDR。';
                              },
                            ),
                            _ConfigCaption(help, small: true),
                          ],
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

String? _validateMixedPort(String? input) {
  final value = input?.trim() ?? '';
  if (value.isEmpty) return null;
  final port = int.tryParse(value, radix: 10);
  return port != null &&
          RegExp(r'^[0-9]{1,5}$').hasMatch(value) &&
          port >= 1 &&
          port <= 65535
      ? null
      : '请输入 1–65535 之间的端口。';
}

class _ConfigCaption extends StatelessWidget {
  const _ConfigCaption(this.label, {this.small = false});

  final String label;
  final bool small;

  @override
  Widget build(BuildContext context) => Text(
    label,
    style: Theme.of(context).textTheme.bodySmall?.copyWith(
      fontSize: small ? 10.4 : 12,
      height: small ? 1.5 : 4 / 3,
      letterSpacing: 0,
      color: AckwrapTokens.of(context).tertiary,
    ),
  );
}

class _ConfigSurface extends StatelessWidget {
  const _ConfigSurface({super.key, required this.child, this.padding = 20});

  final Widget child;
  final double padding;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(t.radiusCard),
        color: t.card,
        border: Border.all(color: t.cardBorder),
        boxShadow: t.dark
            ? null
            : const [
                BoxShadow(
                  color: Color(0x10000000),
                  blurRadius: 8,
                  offset: Offset(0, 3),
                ),
              ],
      ),
      padding: EdgeInsets.all(padding),
      child: child,
    );
  }
}
