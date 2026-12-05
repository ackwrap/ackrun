part of 'configuration_page.dart';

class _GenerationActions extends StatelessWidget {
  const _GenerationActions({
    required this.generating,
    required this.onGenerate,
    required this.onSave,
  });

  final bool generating;
  final VoidCallback? onGenerate, onSave;

  @override
  Widget build(BuildContext context) => Wrap(
    alignment: WrapAlignment.end,
    spacing: 8,
    runSpacing: 8,
    children: [
      ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 133),
        child: AckwrapActionButton(
          key: const ValueKey('config-generate'),
          label: generating
              ? strings.generating
              : strings.generateFullConfiguration,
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
          label: strings.saveCurrentGeneration,
          icon: Icons.save_outlined,
          size: AckwrapButtonSize.large,
          variant: AckwrapButtonVariant.primary,
          onPressed: onSave,
        ),
      ),
    ],
  );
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
          Semantics(
            header: true,
            child: Text(strings.generateParameters, style: text.titleSmall),
          ),
          const SizedBox(height: 4),
          _ConfigCaption(
            strings.candidateConfigurationGeneratedWithEmbeddedCore,
          ),
          const SizedBox(height: 16),
          if (defaults?.error case final error?)
            AckwrapNotice(
              message: error,
              isError: true,
              actionLabel: strings.tryAgain,
              onAction: onRetry,
            )
          else if (previous == null)
            _ConfigCaption(strings.loadingConfigurationToGenerateParametersFrom)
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
                      label: strings.defaultOutbound,
                      labelStyle: label,
                      child: AckwrapSelect<String>(
                        fieldKey: const ValueKey('generation-outbound'),
                        value: selectedOutbound ?? '',
                        items: [
                          if (previous.outbound == null)
                            DropdownMenuItem(
                              value: '',
                              child: Text(strings.continueServiceSettings),
                            ),
                          DropdownMenuItem(
                            value: 'proxy',
                            child: Text(strings.proxyStrategy),
                          ),
                          DropdownMenuItem(
                            value: 'direct',
                            child: Text(strings.direct2),
                          ),
                        ],
                        onChanged: busy
                            ? null
                            : (value) => onOutbound(value == '' ? null : value),
                      ),
                    ),
                    AckwrapField(
                      label: strings.logLevel,
                      labelStyle: label,
                      child: AckwrapSelect<String>(
                        fieldKey: const ValueKey('generation-log-level'),
                        value: selectedLevel ?? '',
                        items: [
                          if (previous.logLevel == null)
                            DropdownMenuItem(
                              value: '',
                              child: Text(strings.continueServiceSettings),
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
                      label: strings.mixedListeningAddress,
                      labelStyle: label,
                      child: Tooltip(
                        message: strings.desktopsOnlyUseRingbackAddresses,
                        child: TextFormField(
                          key: const ValueKey('generation-mixed-listen'),
                          initialValue: '127.0.0.1',
                          readOnly: true,
                          enabled: !busy,
                        ),
                      ),
                    ),
                    AckwrapField(
                      label: strings.mixedListeningPort,
                      labelStyle: label,
                      child: TextFormField(
                        key: const ValueKey('generation-mixed-port'),
                        controller: port,
                        enabled: !busy,
                        onChanged: (_) => onParametersChanged(),
                        keyboardType: TextInputType.number,
                        decoration: InputDecoration(
                          hintText:
                              previous.mixedPort?.toString() ??
                              strings.continueServiceSettings,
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
                        strings.usingCidrYouNeedToAvoid,
                      ),
                      (
                        true,
                        tunIpv6,
                        previous.tunIpv6 ?? 'fdfe:dcba:9875::1/126',
                        strings.useIpv6CidrModifiedToRegenerate,
                      ),
                    ])
                      AckwrapField(
                        label: strings.tunAddress(
                          (ipv6 ? 'IPv6' : 'IPv4').toString(),
                        ),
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
                                    : strings
                                          .enterCidrOfCorrespondingAddressFamily;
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
      : strings.enterPortBetween165535;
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
