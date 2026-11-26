part of 'configuration_page.dart';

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
    required this.candidateReady,
    required this.onParametersChanged,
    required this.onOutbound,
    required this.onLevel,
    required this.onGenerate,
    required this.onSave,
  });

  final GlobalKey<FormState> formKey;
  final TextEditingController port, tunIpv4, tunIpv6;
  final String? outbound, level;
  final _ConfigRead<ConfigGenerationDefaults>? defaults;
  final bool busy, candidateReady;
  final VoidCallback onParametersChanged, onGenerate, onSave;
  final ValueChanged<String?> onOutbound, onLevel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final previous = defaults?.value;
    final enabled = !busy && previous != null;
    String savedLabel(String? value) =>
        value == null ? '沿用服务设置' : '沿用 ($value)';
    final portHint = previous?.mixedPort?.toString() ?? '沿用服务设置';
    return _ConfigCard(
      icon: Icons.tune_rounded,
      title: '生成参数',
      description: '从当前节点、规则和 DNS 生成完整配置。Mixed 只监听 127.0.0.1。',
      children: [
        if (defaults?.error case final error?)
          _ConfigHint(icon: Icons.error_outline, message: error, isError: true),
        Form(
          key: formKey,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final twoColumns =
                  constraints.maxWidth >=
                  MediaQuery.textScalerOf(context).scale(360);
              final width = twoColumns
                  ? (constraints.maxWidth - 10) / 2
                  : constraints.maxWidth;
              return Wrap(
                spacing: 10,
                runSpacing: 9,
                children: [
                  for (final field in [
                    AckwrapSelect<String>(
                      fieldKey: const ValueKey('generation-outbound'),
                      value: outbound ?? '',
                      label: '默认出站',
                      items: [
                        DropdownMenuItem(
                          value: '',
                          child: Text(savedLabel(previous?.outbound)),
                        ),
                        const DropdownMenuItem(
                          value: 'proxy',
                          child: Text('策略（proxy）'),
                        ),
                        const DropdownMenuItem(
                          value: 'direct',
                          child: Text('直连（direct）'),
                        ),
                      ],
                      onChanged: enabled
                          ? (value) => onOutbound(value == '' ? null : value)
                          : null,
                    ),
                    AckwrapSelect<String>(
                      value: level ?? '',
                      label: '日志级别',
                      items: [
                        DropdownMenuItem(
                          value: '',
                          child: Text(savedLabel(previous?.logLevel)),
                        ),
                        for (final level in configLogLevels)
                          DropdownMenuItem(value: level, child: Text(level)),
                      ],
                      onChanged: enabled
                          ? (value) => onLevel(value == '' ? null : value)
                          : null,
                    ),
                    AckwrapField(
                      label: 'Mixed 监听端口',
                      child: TextFormField(
                        key: const ValueKey('generation-mixed-port'),
                        controller: port,
                        enabled: enabled,
                        onChanged: (_) => onParametersChanged(),
                        keyboardType: TextInputType.number,
                        decoration: InputDecoration(hintText: portHint),
                        validator: _validateMixedPort,
                      ),
                    ),
                    for (final (ipv6, controller, hint) in [
                      (false, tunIpv4, previous?.tunIpv4),
                      (true, tunIpv6, previous?.tunIpv6),
                    ])
                      AckwrapField(
                        label: 'TUN ${ipv6 ? 'IPv6' : 'IPv4'} (CIDR)',
                        child: TextFormField(
                          key: ValueKey(
                            'generation-tun-${ipv6 ? 'ipv6' : 'ipv4'}',
                          ),
                          controller: controller,
                          enabled: enabled,
                          onChanged: (_) => onParametersChanged(),
                          decoration: InputDecoration(
                            hintText: hint ?? '沿用服务设置',
                          ),
                          validator: (input) {
                            final value = input?.trim() ?? '';
                            return value.isEmpty ||
                                    isConfigCidr(value, ipv6: ipv6)
                                ? null
                                : '请输入相应地址族的 CIDR。';
                          },
                        ),
                      ),
                  ])
                    SizedBox(width: width, child: field),
                ],
              );
            },
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            FilledButton.icon(
              style: ackwrapButtonStyle(
                context,
                variant: AckwrapButtonVariant.primary,
                size: AckwrapButtonSize.large,
              ),
              onPressed: enabled ? onGenerate : null,
              icon: const Icon(Icons.fact_check_outlined, size: 18),
              label: const Text('生成并校验'),
            ),
            OutlinedButton.icon(
              style: ackwrapButtonStyle(
                context,
                variant: AckwrapButtonVariant.primary,
                size: AckwrapButtonSize.large,
              ),
              onPressed: enabled && candidateReady ? onSave : null,
              icon: const Icon(Icons.save_outlined, size: 18),
              label: const Text('保存为 JSON'),
            ),
          ],
        ),
        const SizedBox(height: 12),
        _ConfigHint(
          icon: candidateReady ? Icons.verified_outlined : Icons.edit_document,
          message: candidateReady ? '候选已校验，可保存' : '等待校验通过的候选配置',
          highlight: candidateReady,
        ),
        const SizedBox(height: 8),
        Text(
          '留空沿用服务设置。保存会选用新文件，但不重载。候选由服务共享，请勿同时在网页生成配置。',
          style: theme.textTheme.bodySmall?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

String? _validateMixedPort(String? input) {
  final value = input?.trim() ?? '';
  if (value.isEmpty) return null;
  if (!RegExp(r'^[0-9]{1,5}$').hasMatch(value)) {
    return '请输入 1–65535 之间的端口。';
  }
  final port = int.parse(value);
  return port < 1 || port > 65535 ? '请输入 1–65535 之间的端口。' : null;
}

class _ConfigPreviewPanel extends StatelessWidget {
  const _ConfigPreviewPanel({required this.counts});

  final Map<ConfigModule, int> counts;

  @override
  Widget build(BuildContext context) => _ConfigCard(
    icon: Icons.view_module_outlined,
    title: '模块化配置预览',
    description: '显示内嵌核心校验通过的模块摘要，不显示原始节点、口令或配置路径。',
    children: [
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final (module, label) in const [
            (ConfigModule.inbounds, '入站'),
            (ConfigModule.outbounds, '出站'),
            (ConfigModule.endpoints, '端点'),
            (ConfigModule.routingRules, '路由规则'),
            (ConfigModule.ruleSets, '规则集'),
            (ConfigModule.dnsServers, 'DNS 服务器'),
            (ConfigModule.dnsRules, 'DNS 规则'),
            (ConfigModule.log, '日志'),
            (ConfigModule.ntp, 'NTP'),
            (ConfigModule.experimental, '实验功能'),
          ])
            Chip(label: Text('$label ${counts[module] ?? 0}')),
        ],
      ),
    ],
  );
}
