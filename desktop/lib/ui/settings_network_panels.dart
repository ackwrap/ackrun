part of 'settings_page.dart';

TextStyle _networkBody(BuildContext context) =>
    _settingCaption(context).copyWith(height: 20 / 12);

class _NetworkHeading extends StatelessWidget {
  const _NetworkHeading({
    required this.platform,
    required this.isOpenWrt,
    required this.refreshing,
    required this.onRefresh,
  });

  final String? platform;
  final bool isOpenWrt, refreshing;
  final VoidCallback? onRefresh;

  @override
  Widget build(BuildContext context) => Wrap(
    key: const ValueKey('network-heading'),
    alignment: WrapAlignment.spaceBetween,
    spacing: 12,
    runSpacing: 12,
    children: [
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 4,
        children: [
          Semantics(
            header: true,
            child: Text(
              isOpenWrt
                  ? strings.openWrtNetworkAndFirewall
                  : switch (platform) {
                      'windows' => strings.windowsNetworkTakeover,
                      'darwin' => strings.macosNetworkTakeover,
                      'linux' => strings.linuxNetworkTakeover,
                      _ => strings.networkTakeover,
                    },
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ),
          Text(
            isOpenWrt
                ? strings.manageOpenWrtNetwork
                : strings.manageLocalNetwork,
            style: _settingCaption(context),
          ),
        ],
      ),
      ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 124),
        child: AckwrapActionButton(
          key: const ValueKey('network-refresh'),
          label: refreshing ? strings.refreshing : strings.refreshNetworkStatus,
          icon: Icons.refresh_rounded,
          size: AckwrapButtonSize.toolbar,
          onPressed: onRefresh,
        ),
      ),
    ],
  );
}

class _NetworkCardIntro extends StatelessWidget {
  const _NetworkCardIntro(this.icon, this.title, this.description);

  final IconData icon;
  final String title, description;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: 8,
    children: [
      _SettingsHeading(title: title, icon: icon),
      Text(description, style: _networkBody(context)),
    ],
  );
}

class _TunAndDnsCard extends StatelessWidget {
  const _TunAndDnsCard({
    required this.snapshot,
    required this.core,
    required this.coreBusy,
    required this.showObservation,
    required this.onOpenOverview,
    required this.onOpenCoreLogs,
    required this.onDns,
    required this.onPing,
  });

  final NetworkSnapshot? snapshot;
  final NetworkCoreStatus? core;
  final bool coreBusy, showObservation;
  final VoidCallback? onOpenOverview, onOpenCoreLogs;
  final ValueChanged<bool>? onDns, onPing;

  @override
  Widget build(BuildContext context) {
    final prefs = snapshot?.preferences;
    final isOpenWrt = snapshot?.isOpenWrt == true;
    final observed = showObservation ? snapshot?.observation : null;
    final tun = core == NetworkCoreStatus.error
        ? (label: strings.coreErrorTunUnverified, isError: true)
        : observed?.tun;
    final (actionLabel, action) = switch (core) {
      NetworkCoreStatus.error => (strings.viewCoreLogs, onOpenCoreLogs),
      NetworkCoreStatus.running => (
        strings.viewExitIpOnDashboard,
        onOpenOverview,
      ),
      _ => ('', null),
    };
    return _SettingsCard(
      key: const ValueKey('network-tun-card'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 16,
        children: [
          _NetworkCardIntro(
            Icons.route_outlined,
            strings.tunAndDnsTakeover,
            isOpenWrt ? strings.openWrtTunMixedHelp : strings.localTunMixedHelp,
          ),
          _NetworkInset(
            child: AckwrapFormColumns(
              columns: MediaQuery.sizeOf(context).width >= 640 ? 3 : 2,
              // At 1024px the sidebar and gutter still leave three 90px
              // tracks in this card at the default text scale.
              minColumnWidth: 88,
              minViewportWidth: 0,
              columnGap: 8,
              rowGap: 8,
              children: [
                _NetworkFact(
                  strings.configuredInbound,
                  ManagedMode.inbound.options[snapshot?.inbound] ??
                      strings.notLoaded,
                ),
                _NetworkFact(
                  strings.configuredProxyMode,
                  ManagedMode.proxy.options[snapshot?.proxy] ??
                      strings.notLoaded,
                ),
                _NetworkFact(
                  strings.coreStatus,
                  core?.label ?? strings.unverified,
                ),
              ],
            ),
          ),
          Semantics(
            liveRegion: true,
            child: AckwrapFormColumns(
              columns: 2,
              columnGap: 8,
              rowGap: 8,
              children: [
                _NetworkVerification(
                  isOpenWrt
                      ? strings.tunRoutesAndRedirect
                      : strings.tunInterfaceAndAddresses,
                  tun,
                ),
                if (isOpenWrt)
                  _NetworkVerification(
                    strings.dnsmasqVerificationOfThisMachine,
                    observed?.dnsmasq,
                  ),
                if (observed?.systemDns case final systemDns?)
                  _NetworkVerification(
                    snapshot?.platform == 'darwin'
                        ? strings.systemResolverVerification
                        : strings.tunDnsVerification,
                    systemDns,
                  ),
              ],
            ),
          ),
          if (action != null)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: _SettingsLink(actionLabel, onPressed: action),
            ),
          if (isOpenWrt)
            _NetworkToggle(
              label: strings.takeOverDnsmasq,
              description: strings.dnsmasqTakeoverHelp,
              value: prefs?.dnsmasqEnabled,
              fieldKey: const ValueKey('network-dnsmasq'),
              onChanged: onDns,
            ),
          _NetworkToggle(
            label: strings.bypassPingToRealIps,
            description: isOpenWrt
                ? strings.openWrtPingBypassHelp
                : strings.localPingBypassHelp,
            value: prefs?.pingEnabled,
            fieldKey: const ValueKey('network-ping'),
            onChanged: onPing,
          ),
          if (coreBusy && core != NetworkCoreStatus.error)
            Text(
              strings.stopCoreBeforeEditingTakeover,
              style: _settingCaption(context),
            ),
        ],
      ),
    );
  }
}

class _NetworkFact extends StatelessWidget {
  const _NetworkFact(this.label, this.value);
  final String label, value;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: 4,
    children: [
      Text(label, style: _settingCaption(context)),
      Text(
        value,
        style: _settingLabel(context).copyWith(fontWeight: FontWeight.w500),
      ),
    ],
  );
}

class _NetworkVerification extends StatelessWidget {
  const _NetworkVerification(this.title, this.result);
  final String title;
  final NetworkCheck? result;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        title,
        style: _settingLabel(context).copyWith(fontWeight: FontWeight.w500),
      ),
      Text(
        result?.label ?? strings.networkNotVerified,
        style: _settingCaption(
          context,
          color: result?.isError == true
              ? AckwrapTokens.of(context).error
              : null,
        ),
      ),
    ],
  );
}

class _NetworkToggle extends StatefulWidget {
  const _NetworkToggle({
    required this.label,
    required this.description,
    required this.value,
    required this.fieldKey,
    required this.onChanged,
  });

  final String label, description;
  final bool? value;
  final Key fieldKey;
  final ValueChanged<bool>? onChanged;

  @override
  State<_NetworkToggle> createState() => _NetworkToggleState();
}

class _NetworkToggleState extends State<_NetworkToggle> {
  final _focus = FocusNode();

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final value = widget.value;
    final change = widget.onChanged;
    final status = switch (value) {
      true => strings.configuredOn,
      false => strings.configuredClosed,
      null => strings.notLoaded,
    };
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      onTap: change == null
          ? null
          : () {
              _focus.requestFocus();
              change(value != true);
            },
      child: _NetworkInset(
        outlined: true,
        child: Row(
          spacing: 16,
          children: [
            Expanded(
              child: ExcludeSemantics(
                excluding: value != null,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 4,
                  children: [
                    Text.rich(
                      TextSpan(
                        text: widget.label,
                        children: [
                          TextSpan(
                            text: '  $status',
                            style: _settingCaption(
                              context,
                            ).copyWith(fontWeight: FontWeight.w400),
                          ),
                        ],
                      ),
                      style: _settingLabel(
                        context,
                        large: true,
                      ).copyWith(fontWeight: FontWeight.w500),
                    ),
                    Text(widget.description, style: _networkBody(context)),
                  ],
                ),
              ),
            ),
            if (value != null)
              SizedBox.square(
                dimension: t.controlHeight(16),
                child: Transform.scale(
                  scale: t.compact ? 16 / Checkbox.width : 1,
                  transformHitTests: false,
                  child: Checkbox(
                    key: widget.fieldKey,
                    focusNode: _focus,
                    value: value,
                    onChanged: change == null
                        ? null
                        : (next) {
                            _focus.requestFocus();
                            change(next!);
                          },
                    visualDensity: t.compact
                        ? VisualDensity.compact
                        : VisualDensity.standard,
                    materialTapTargetSize: t.tapTargets,
                    semanticLabel:
                        '${widget.label}，$status。${widget.description}',
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _LocalTrafficProtectionCard extends StatelessWidget {
  const _LocalTrafficProtectionCard({
    required this.protection,
    required this.platform,
    required this.waiting,
    required this.onToggle,
    required this.onOpenBypass,
  });

  final LocalTrafficProtection? protection;
  final String? platform;
  final bool waiting;
  final ValueChanged<bool>? onToggle;
  final VoidCallback onOpenBypass;

  @override
  Widget build(BuildContext context) {
    final local = protection;
    final state = local?.state;
    final t = AckwrapTokens.of(context);
    final verification = waiting
        ? strings.verifying
        : state?.label ?? strings.featureUnavailableInBackend;
    return _SettingsCard(
      key: const ValueKey('network-local-protection-card'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          _NetworkToggle(
            label: strings.trafficLeakProtection,
            description: strings.trafficLeakProtectionHelp,
            value: local?.supported == true ? local!.enabled : null,
            fieldKey: const ValueKey('network-protection-toggle'),
            onChanged: onToggle,
          ),
          Semantics(
            liveRegion: true,
            child: Text(
              strings.systemState(verification.toString()),
              style: _settingCaption(
                context,
                color: state == LocalTrafficProtectionState.error
                    ? t.error
                    : null,
              ),
            ),
          ),
          if (local?.supported == true && !local!.enabled && !local.canEnable)
            Text(
              strings.startTunWithAutomaticRouting,
              style: _settingCaption(context, color: t.warning),
            ),
          if (platform == 'darwin')
            Text(
              strings.macOsPfRequiresStaticUpstream,
              style: _networkBody(context),
            ),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: _SettingsLink(
              strings.viewTrafficExclusions,
              onPressed: onOpenBypass,
            ),
          ),
        ],
      ),
    );
  }
}

class _NetworkInset extends StatelessWidget {
  const _NetworkInset({required this.child, this.outlined = false});
  final Widget child;
  final bool outlined;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    return Container(
      constraints: outlined ? const BoxConstraints(minHeight: 48) : null,
      decoration: BoxDecoration(
        color: t.base,
        borderRadius: BorderRadius.circular(t.radiusLarge),
        border: outlined ? Border.all(color: t.border) : null,
      ),
      padding: outlined
          ? const EdgeInsets.symmetric(horizontal: 12, vertical: 8)
          : const EdgeInsets.all(12),
      child: child,
    );
  }
}

class _ProtectionConfirmation extends StatelessWidget {
  const _ProtectionConfirmation({
    required this.title,
    required this.enabled,
    required this.canConfirm,
  });

  final String title;
  final bool enabled;
  final ValueListenable<bool> canConfirm;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final close = Navigator.of(context).pop<bool>;
    final text = _settingLabel(
      context,
      large: true,
    ).copyWith(height: 24 / 14, color: t.secondary);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () => close(false),
      },
      child: Dialog(
        constraints: const BoxConstraints(maxWidth: 448),
        insetPadding: const EdgeInsets.all(AckwrapTokens.dialogInset),
        backgroundColor: t.elevated,
        elevation: 16,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(t.radiusDialog),
          side: BorderSide(color: t.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          key: const ValueKey('network-confirmation'),
          width: 448,
          child: Padding(
            padding: const EdgeInsets.all(21),
            child: ValueListenableBuilder(
              valueListenable: canConfirm,
              builder: (context, allowed, _) => Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Semantics(
                    namesRoute: true,
                    header: true,
                    child: Text(
                      title,
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Flexible(
                    child: SingleChildScrollView(
                      primary: false,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 8,
                        children: [
                          Text(
                            enabled
                                ? strings.confirmEnableTrafficProtection
                                : strings.confirmDisableTrafficProtection,
                            style: text,
                          ),
                          if (!allowed)
                            Semantics(
                              liveRegion: true,
                              child: Text(
                                strings.networkChangedBeforeSave,
                                style: _settingCaption(
                                  context,
                                  color: t.warning,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  OverflowBar(
                    alignment: MainAxisAlignment.end,
                    overflowAlignment: OverflowBarAlignment.end,
                    spacing: 8,
                    overflowSpacing: 8,
                    children: [
                      OutlinedButton(
                        key: const ValueKey('network-confirm-cancel'),
                        autofocus: true,
                        style:
                            ackwrapButtonStyle(
                              context,
                              size: AckwrapButtonSize.regular,
                            ).copyWith(
                              minimumSize: WidgetStatePropertyAll(
                                Size(56, t.controlHeight(32)),
                              ),
                            ),
                        onPressed: () => close(false),
                        child: Text(strings.cancel),
                      ),
                      AckwrapActionButton(
                        key: const ValueKey('network-confirm-apply'),
                        label: strings.confirm(title.toString()),
                        variant: enabled
                            ? AckwrapButtonVariant.primary
                            : AckwrapButtonVariant.danger,
                        size: AckwrapButtonSize.regular,
                        onPressed: allowed ? () => close(true) : null,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
