part of 'configuration_page.dart';

enum _ModeKind {
  proxy,
  inbound;

  const _ModeKind();

  String displayName(String mode) =>
      mode == 'tun_mixed' ? 'TUN + Mixed' : options[mode]!;

  String tooltip(String mode) => switch (mode) {
    'rule' => strings.disperseByRoutingRulesInConfiguration,
    'global' => strings.useGlobalProxyPolicy,
    'direct' => strings.useStraightLinkPolicy,
    'mixed' => strings.enableHttpSonksMixedAccess,
    'tun' => strings.enableTunVirtualWebCardEntry,
    _ => strings.enableTunAndMixedAccessSimultaneously,
  };

  String get label => switch (this) {
    proxy => strings.proxyMode,
    inbound => strings.inboundMode,
  };

  Map<String, String> get options => switch (this) {
    proxy => {
      'rule': strings.rule,
      'global': strings.global,
      'direct': strings.direct,
    },
    inbound => {
      'mixed': 'Mixed',
      'tun': 'TUN',
      'tun_mixed': strings.dualInbound,
    },
  };
}

class _ModesPanel extends StatelessWidget {
  const _ModesPanel({
    required this.coreStopped,
    required this.blockedReason,
    required this.enabled,
    required this.proxy,
    required this.inbound,
    required this.onModeChanged,
  });

  final bool coreStopped;
  final String? blockedReason;
  final bool enabled;
  final _ConfigRead<String>? proxy;
  final _ConfigRead<String>? inbound;
  final void Function(_ModeKind, String) onModeChanged;

  @override
  Widget build(BuildContext context) {
    final mobile = SystemVpnScope.maybeOf(context) != null;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return _ConfigCard(
      icon: Icons.alt_route_rounded,
      title: strings.modeSettings,
      description: strings.storageValueOfServiceDoesNot,
      children: [
        if (blockedReason case final reason?)
          AckwrapNotice(message: reason, isError: true)
        else
          _ConfigHint(
            icon: coreStopped ? Icons.lock_open_outlined : Icons.lock_outline,
            message: coreStopped
                ? strings.coreHasBeenStoppedAndMode
                : strings.modeCanBeChangedOnlyAfter,
            highlight: coreStopped,
          ),
        SizedBox(height: mobile ? 10 : 12),
        _ModeSelector(
          kind: _ModeKind.proxy,
          read: proxy,
          enabled: enabled,
          onChanged: (mode) => onModeChanged(_ModeKind.proxy, mode),
        ),
        SizedBox(height: mobile ? 10 : 12),
        _ModeSelector(
          kind: _ModeKind.inbound,
          read: inbound,
          enabled: enabled,
          onChanged: (mode) => onModeChanged(_ModeKind.inbound, mode),
        ),
        SizedBox(height: mobile ? 8 : 10),
        Text(
          strings.doubleEntrySitesEnableTunAnd,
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
    final mobile = SystemVpnScope.maybeOf(context) != null;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final stored = read?.value;
    final current = stored != null && kind.options.containsKey(stored)
        ? stored
        : null;
    final detail =
        read?.error ??
        (read == null
            ? strings.reading
            : current == null
            ? strings.supportedStoreValueNotReported
            : strings.stored((kind.displayName(current)).toString()));
    final failure = current == null && read != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: mobile ? 8 : 10,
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
        SizedBox(height: mobile ? 3 : 5),
        AckwrapModeGroup(
          key: ValueKey('config-mode-${kind.name}'),
          options: kind.options,
          value: current,
          tooltip: kind.tooltip,
          onChanged: enabled && current != null
              ? (value) {
                  if (mobile && kind == _ModeKind.inbound && value == 'mixed') {
                    AckwrapToastHost.show(
                      context,
                      desktopLocale.languageCode == 'zh'
                          ? '系统 VPN 需要 TUN 或 TUN + Mixed'
                          : 'System VPN requires TUN or TUN + Mixed.',
                    );
                    return;
                  }
                  onChanged(value);
                }
              : null,
        ),
      ],
    );
  }
}

class _ConfirmInboundMode extends StatelessWidget {
  const _ConfirmInboundMode({required this.mode});

  final String mode;

  @override
  Widget build(BuildContext context) {
    final mobile = SystemVpnScope.maybeOf(context) != null;
    return AckwrapDialog(
      size: AckwrapDialogSize.small,
      title: Text(strings.switchToForAccess(mode.toString())),
      content: Text(
        mobile
            ? strings.savesStationAccessOnlyCoreNot
            : strings.usingTunsOnWindowsMayRequire,
      ),
      actions: [
        OutlinedButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(strings.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(strings.confirmSwitch),
        ),
      ],
    );
  }
}
