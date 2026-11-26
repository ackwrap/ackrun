part of 'settings_page.dart';

TextStyle _networkBody(BuildContext context) =>
    _settingCaption(context).copyWith(height: 20 / 12);

class _NetworkHeading extends StatelessWidget {
  const _NetworkHeading({required this.refreshing, required this.onRefresh});

  final bool refreshing;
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
              'OpenWrt 网络与防火墙',
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ),
          Text(
            '管理 Ackwrap 的透明代理与设备防护。防火墙区域、端口放行等系统规则仍在 LuCI 管理。',
            style: _settingCaption(context),
          ),
        ],
      ),
      ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 124),
        child: AckwrapActionButton(
          key: const ValueKey('network-refresh'),
          label: refreshing ? '正在刷新…' : '刷新网络状态',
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
    required this.onDns,
    required this.onPing,
  });

  final NetworkSnapshot? snapshot;
  final NetworkCoreStatus? core;
  final bool coreBusy, showObservation;
  final VoidCallback? onOpenOverview;
  final ValueChanged<bool>? onDns, onPing;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final prefs = snapshot?.preferences;
    final observed = showObservation ? snapshot?.observation : null;
    return _SettingsCard(
      key: const ValueKey('network-tun-card'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 16,
        children: [
          const _NetworkCardIntro(
            Icons.route_outlined,
            'TUN 与 DNS 接管',
            'Mixed 只提供 HTTP/SOCKS 代理，不接管 LAN。TUN 自动重定向规则由核心按活动配置管理。',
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
                  '配置的入站',
                  ManagedMode.inbound.options[snapshot?.inbound] ?? '未读取',
                ),
                _NetworkFact(
                  '配置的代理模式',
                  ManagedMode.proxy.options[snapshot?.proxy] ?? '未读取',
                ),
                _NetworkFact('核心状态', core?.label ?? '未核验'),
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
                _NetworkVerification('TUN 本机核验', observed?.tun),
                _NetworkVerification('dnsmasq 本机核验', observed?.dnsmasq),
              ],
            ),
          ),
          Text.rich(
            TextSpan(
              text: '核验仅覆盖本机的 TUN 接口、重定向规则及 dnsmasq 转发设置；LAN 实际转发仍需从客户端验证。 ',
              children: [
                if (onOpenOverview case final open?)
                  WidgetSpan(
                    alignment: PlaceholderAlignment.baseline,
                    baseline: TextBaseline.alphabetic,
                    child: _NetworkLink('去控制面板', onPressed: open),
                  ),
              ],
            ),
            style: _settingCaption(context, color: t.tertiary),
          ),
          _NetworkToggle(
            label: '接管 dnsmasq',
            description:
                '只在 TUN 入站且启用 DNS 管理时接管；停止核心会还原 dnsmasq，常驻设备防护不随之解除。'
                '${prefs?.dnsmasqSupported == false ? ' 当前环境不支持 dnsmasq 接管。' : ''}',
            value: prefs?.dnsmasqEnabled,
            fieldKey: const ValueKey('network-dnsmasq'),
            onChanged: onDns,
          ),
          _NetworkToggle(
            label: '真实 IP Ping 直连',
            description: '在 TUN 下绕过真实 IP 的 IPv4/IPv6 Ping；设备规则优先，FakeIP 除外。',
            value: prefs?.pingEnabled,
            fieldKey: const ValueKey('network-ping'),
            onChanged: onPing,
          ),
          if (core == NetworkCoreStatus.error)
            Text(
              '核心异常不代表网络资源已清理；若无法正常停止，请查看下方网络恢复说明。',
              style: _settingCaption(context, color: t.warning),
            )
          else if (coreBusy)
            Text('请先停止核心，再修改接管或防火墙设置。', style: _settingCaption(context)),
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
        result?.label ?? '未核验，可刷新网络状态',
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
      true => '已配置开启',
      false => '已配置关闭',
      null => '未读取',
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
                    onChanged: change == null ? null : (next) => change(next!),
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

class _DeviceProtectionCard extends StatelessWidget {
  const _DeviceProtectionCard({
    required this.snapshot,
    required this.waitingForCore,
    required this.busy,
    required this.writing,
    required this.onToggle,
    required this.onRetry,
    required this.onOpenRules,
    required this.onOpenBypass,
  });

  final NetworkSnapshot? snapshot;
  final bool waitingForCore, busy, writing;
  final VoidCallback? onToggle, onRetry, onOpenRules;
  final VoidCallback onOpenBypass;

  @override
  Widget build(BuildContext context) {
    final prefs = snapshot?.preferences;
    final enabled = prefs?.protectionEnabled == true;
    final status = prefs?.protectionStatus;
    final count = prefs?.protectionCount ?? 0;
    final t = AckwrapTokens.of(context);
    final summary = _settingLabel(context, large: true);
    final verification = waitingForCore
        ? '等待核心操作完成'
        : busy
        ? '正在核验…'
        : status == DeviceProtectionStatus.disabled &&
              prefs?.protectionSupported == false
        ? '环境不支持'
        : status?.label ?? '未核验';
    return _SettingsCard(
      key: const ValueKey('network-protection-card'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 16,
        children: [
          const _NetworkCardIntro(
            Icons.verified_user_outlined,
            '设备常驻防泄漏',
            '核心停止后，独立的 fw4 规则仍阻断受保护设备外网，保留局域网和已配置的 IP/CIDR 接口直连例外。',
          ),
          _NetworkInset(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 4,
              children: [
                Text(
                  '防泄漏设置：${prefs == null
                      ? '未读取'
                      : enabled
                      ? '已开启'
                      : '已关闭'}',
                  style: summary,
                ),
                Semantics(
                  liveRegion: true,
                  child: Text.rich(
                    TextSpan(
                      text: '后端核验：$verification',
                      children: [
                        if (count > 0)
                          TextSpan(
                            text: ' · 已记录 $count 个 MAC / 地址范围',
                            style: _settingCaption(context),
                          ),
                      ],
                    ),
                    style: summary,
                  ),
                ),
                if (status == DeviceProtectionStatus.error)
                  Text(
                    '无法核验防火墙规则，请查看后端日志。',
                    style: _settingCaption(context, color: t.error),
                  ),
              ],
            ),
          ),
          Text(
            '开启前请关闭软硬件流量卸载，并启用至少一条已绑定固定节点的设备规则。MAC 绑定必须开启此保护。',
            style: _networkBody(context),
          ),
          if (prefs?.protectionSupported == false)
            Text(
              '当前环境缺少 OpenWrt/fw4 防护集成，无法开启。',
              style: _settingCaption(context, color: t.warning),
            )
          else if (snapshot != null && !snapshot!.hasProtectionMode)
            Text(
              '开启需要选择规则模式与 TUN（或 TUN + Mixed）。',
              style: _settingCaption(context, color: t.warning),
            ),
          if (status == DeviceProtectionStatus.protected)
            Text('核验的是防火墙规则，不是设备流量是否经过代理。', style: _settingCaption(context)),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ConstrainedBox(
                constraints: BoxConstraints(minWidth: enabled ? 119 : 121),
                child: AckwrapActionButton(
                  key: const ValueKey('network-protection-toggle'),
                  label: writing ? '正在核验…' : (enabled ? '关闭常驻防泄漏' : '开启常驻防泄漏'),
                  variant: enabled
                      ? AckwrapButtonVariant.danger
                      : AckwrapButtonVariant.primary,
                  size: AckwrapButtonSize.regular,
                  onPressed: onToggle,
                ),
              ),
              if (status == DeviceProtectionStatus.error)
                AckwrapActionButton(
                  key: const ValueKey('network-protection-retry'),
                  label: enabled ? '重新应用防护' : '解除残留保护',
                  size: AckwrapButtonSize.regular,
                  onPressed: onRetry,
                ),
            ],
          ),
          Wrap(
            spacing: 12,
            runSpacing: 8,
            children: [
              Tooltip(
                message: '前往规则管理；设备规则仍需在 WebUI 编辑。',
                child: _NetworkLink('管理设备规则', onPressed: onOpenRules),
              ),
              _NetworkLink('查看流量排除', onPressed: onOpenBypass),
            ],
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

class _NetworkLink extends StatelessWidget {
  const _NetworkLink(this.label, {required this.onPressed});
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final style = _settingCaption(context, color: t.accent);
    return Semantics(
      link: true,
      child: TextButton(
        style: ackwrapButtonStyle(context, variant: AckwrapButtonVariant.ghost)
            .copyWith(
              minimumSize: WidgetStatePropertyAll(Size(0, t.controlHeight(16))),
              padding: const WidgetStatePropertyAll(EdgeInsets.zero),
              foregroundColor: WidgetStatePropertyAll(
                onPressed == null ? t.disabled : t.accent,
              ),
              textStyle: WidgetStatePropertyAll(
                style.copyWith(decoration: TextDecoration.underline),
              ),
            ),
        onPressed: onPressed,
        child: Text(label),
      ),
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
                                ? '这会立即对受保护设备应用外网阻断规则。请确认仍可从局域网管理路由器。'
                                : '解除常驻阻断后，设备可能恢复外网直连。若仍有启用的 MAC 规则，须先停用这些规则或恢复防护，核心才能启动。',
                            style: text,
                          ),
                          if (!allowed)
                            Semantics(
                              liveRegion: true,
                              child: Text(
                                '当前网络状态不允许提交，请取消后重新核验。',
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
                        child: const Text('取消'),
                      ),
                      AckwrapActionButton(
                        key: const ValueKey('network-confirm-apply'),
                        label: '确认$title',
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
