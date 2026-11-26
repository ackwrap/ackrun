part of 'dns_page.dart';

String _label(String value, {String empty = '—'}) {
  if (value.isEmpty) return empty;
  return dnsSafeLabel(value) ?? '已隐藏';
}

class _ServerList extends StatelessWidget {
  const _ServerList({
    required this.servers,
    required this.settings,
    required this.references,
    required this.onAdd,
    required this.onEdit,
    required this.onDelete,
  });

  final List<DnsServer> servers;
  final DnsGlobalSettings? settings;
  final Map<String, String>? references;
  final VoidCallback? onAdd;
  final void Function(DnsServer, String?)? onEdit;
  final ValueChanged<DnsServer>? onDelete;

  @override
  Widget build(BuildContext context) {
    final showFakeIp = settings?.fakeIpEnabled == true;
    return _DnsList(
      header: _SectionHeader(
        section: _DnsSection.servers,
        message: '仅从本机 Ackwrap 读取，不探测任何上游服务器。',
        action: OutlinedButton.icon(
          style: ackwrapButtonStyle(context, size: AckwrapButtonSize.action),
          onPressed: onAdd,
          icon: const Icon(Icons.add, size: 17),
          label: const Text('新增服务器'),
        ),
      ),
      count: servers.length + (showFakeIp ? 1 : 0),
      empty: '暂无 DNS 服务器。',
      itemBuilder: (context, index) {
        if (index == servers.length) {
          return _DnsRow(
            title: '系统 FakeIP',
            detail: '${settings!.fakeIpV4Label} · ${settings!.fakeIpV6Label}',
            status: '系统 · 只读',
            statusIcon: Icons.lock_outline,
          );
        }
        final server = servers[index];
        final reference = references == null
            ? '全局设置或规则未读取，无法核对引用'
            : references![server.tag];
        final editable = server.isEditable;
        final detail = [
          _label(server.type),
          if (!server.isFakeIp) server.addressLabel,
          if (server.detour.isNotEmpty) '出站：${_label(server.detour)}',
          if (editable && reference != null) reference,
        ].join(' · ');
        return _DnsRow(
          key: ValueKey('dns-server-${server.id}'),
          title: _label(server.tag),
          detail: detail,
          status: server.isFakeIp
              ? '旧版 · 不参与生成'
              : !editable
              ? '只读'
              : server.enabled
              ? '启用'
              : '停用',
          statusIcon: !editable
              ? Icons.lock_outline
              : server.enabled
              ? Icons.check_circle_outline
              : Icons.pause_circle_outline,
          highlight: editable && server.enabled,
          actions: [
            if (editable)
              _rowButton(
                'dns-edit-server-${server.id}',
                '编辑 DNS 服务器',
                Icons.edit_outlined,
                onEdit == null ? null : () => onEdit!(server, reference),
              ),
            if (editable && reference == null)
              _rowButton(
                'dns-delete-server-${server.id}',
                '删除 DNS 服务器',
                Icons.delete_outline,
                onDelete == null ? null : () => onDelete!(server),
              ),
          ],
        );
      },
    );
  }
}

class _HostList extends StatelessWidget {
  const _HostList({
    required this.hosts,
    required this.onAdd,
    required this.onEdit,
    required this.onDelete,
  });

  final List<DnsHost> hosts;
  final VoidCallback? onAdd;
  final ValueChanged<DnsHost>? onEdit, onDelete;

  @override
  Widget build(BuildContext context) => _DnsList(
    header: _SectionHeader(
      section: _DnsSection.hosts,
      message: '为精确域名返回固定 IPv4/IPv6，优先于普通 DNS 规则和 FakeIP。',
      action: OutlinedButton.icon(
        style: ackwrapButtonStyle(context, size: AckwrapButtonSize.action),
        onPressed: onAdd,
        icon: const Icon(Icons.add, size: 17),
        label: const Text('新增映射'),
      ),
    ),
    count: hosts.length,
    empty: '暂无 Hosts 静态映射。',
    itemBuilder: (context, index) {
      final host = hosts[index];
      return _DnsRow(
        key: ValueKey('dns-host-${host.id}'),
        title: host.domain,
        detail: [
          host.addresses.join('、'),
          if (host.comment.isNotEmpty) _label(host.comment),
        ].join(' · '),
        status: host.enabled ? '启用' : '停用',
        statusIcon: host.enabled
            ? Icons.check_circle_outline
            : Icons.pause_circle_outline,
        highlight: host.enabled,
        actions: [
          _rowButton(
            'dns-edit-host-${host.id}',
            '编辑 Hosts 映射',
            Icons.edit_outlined,
            onEdit == null ? null : () => onEdit!(host),
          ),
          _rowButton(
            'dns-delete-host-${host.id}',
            '删除 Hosts 映射',
            Icons.delete_outline,
            onDelete == null ? null : () => onDelete!(host),
          ),
        ],
      );
    },
  );
}

class _RuleList extends StatelessWidget {
  const _RuleList({
    required this.rules,
    required this.servers,
    required this.settings,
    required this.onEdit,
    required this.onDelete,
  });

  final List<DnsRule> rules;
  final List<DnsServer>? servers;
  final DnsGlobalSettings? settings;
  final void Function(List<DnsServer>, [DnsRule?])? onEdit;
  final ValueChanged<DnsRule>? onDelete;

  @override
  Widget build(BuildContext context) {
    final available = <DnsServer>[];
    final knownServers = servers ?? const <DnsServer>[];
    final fakeIpTags = {
      'fakeip',
      for (final server in knownServers)
        if (server.isFakeIp) server.tag,
    };
    for (final server in knownServers) {
      if (server.enabled && !server.isFakeIp) available.add(server);
    }
    final showFakeIp = settings?.fakeIpEnabled == true;
    return _DnsList(
      header: _SectionHeader(
        section: _DnsSection.rules,
        message: available.isEmpty
            ? '从上到下匹配；启用非 FakeIP 服务器后可编辑简单域名规则。'
            : '从上到下匹配；设备 DNS 和静态 Hosts 可先于普通规则。复杂规则只读。',
        action: available.isEmpty
            ? null
            : OutlinedButton.icon(
                style: ackwrapButtonStyle(
                  context,
                  size: AckwrapButtonSize.action,
                ),
                onPressed: onEdit == null ? null : () => onEdit!(available),
                icon: const Icon(Icons.add, size: 17),
                label: const Text('新增规则'),
              ),
      ),
      count: rules.length + (showFakeIp ? 1 : 0),
      empty: '暂无 DNS 规则。',
      itemBuilder: (context, index) {
        if (index == rules.length) {
          return const _DnsRow(
            title: '系统 FakeIP 兜底',
            detail: 'A / AAAA · 未命中其他规则',
            status: '系统 · 只读',
            statusIcon: Icons.lock_outline,
          );
        }
        final rule = rules[index];
        final legacy =
            rule.hasLegacyOutbound || fakeIpTags.contains(rule.server);
        final supported =
            servers != null && !legacy && rule.domainMatch != null;
        return _DnsRow(
          key: ValueKey('dns-rule-${rule.id}'),
          title: '${index + 1}. ${rule.conditionsLabel}',
          detail: [
            '服务器：${_label(rule.server)}',
            if (rule.disableCache) '禁用缓存',
            if (rule.rewriteTtl > 0) 'TTL：${rule.rewriteTtl}',
            if (!legacy && !supported) '只读',
          ].join(' · '),
          status: legacy ? '旧版 · 不参与生成' : (rule.enabled ? '启用' : '停用'),
          statusIcon: legacy
              ? Icons.lock_outline
              : rule.enabled
              ? Icons.check_circle_outline
              : Icons.pause_circle_outline,
          highlight: rule.enabled && !legacy,
          actions: [
            if (supported && available.isNotEmpty)
              _rowButton(
                'dns-edit-rule-${rule.id}',
                '编辑 DNS 规则',
                Icons.edit_outlined,
                onEdit == null ? null : () => onEdit!(available, rule),
              ),
            if (supported)
              _rowButton(
                'dns-delete-rule-${rule.id}',
                '删除 DNS 规则',
                Icons.delete_outline,
                onDelete == null ? null : () => onDelete!(rule),
              ),
          ],
        );
      },
    );
  }
}

class _GlobalPanel extends StatelessWidget {
  const _GlobalPanel({required this.settings, required this.onEdit});

  final DnsGlobalSettings settings;
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    final values = [
      ('DNS 管理', settings.enabled ? '启用' : '停用'),
      ('返回模式', settings.fakeIpEnabled ? 'FakeIP' : '真实 IP（redir-host）'),
      ('默认服务器', _label(settings.finalServer, empty: '自动回退')),
      ('代理 DNS Final', _label(settings.proxyFinalServer, empty: '自动选择')),
      ('IP 返回策略', _label(settings.strategy)),
      ('缓存容量', '${settings.cacheCapacity}'),
      ('客户端子网', settings.clientSubnetLabel),
      ('禁用缓存', settings.disableCache ? '是' : '否'),
      ('禁用过期', settings.disableExpire ? '是' : '否'),
      (
        '独立缓存',
        !settings.independentCacheSupported
            ? '由核心自动隔离'
            : settings.independentCache
            ? '启用'
            : '停用',
      ),
      ('反向映射', settings.reverseMapping ? '启用' : '停用'),
      ('FakeIP IPv4 地址池', settings.fakeIpV4Label),
      ('FakeIP IPv6 地址池', settings.fakeIpV6Label),
    ];
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SectionHeader(
          section: _DnsSection.global,
          message: '返回模式与 TUN / Mixed 入站独立；真实 IP 模式不代表直连。',
          action: OutlinedButton.icon(
            style: ackwrapButtonStyle(context, size: AckwrapButtonSize.action),
            onPressed: onEdit,
            icon: const Icon(Icons.edit_outlined, size: 17),
            label: const Text('编辑全局设置'),
          ),
        ),
        const SizedBox(height: 10),
        Expanded(
          child: SingleChildScrollView(
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final (title, value) in values)
                  Container(
                    width: 178,
                    padding: const EdgeInsets.all(10),
                    decoration: _rowDecoration(theme.colorScheme),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                        Text(
                          value,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({
    required this.section,
    required this.message,
    this.action,
  });

  final _DnsSection section;
  final String message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Row(
      children: [
        Container(
          width: 31,
          height: 31,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: colors.primaryContainer,
            borderRadius: BorderRadius.circular(9),
          ),
          child: Icon(section.icon, color: colors.onPrimaryContainer, size: 18),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(section.title, style: theme.textTheme.titleSmall),
              Text(
                message,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        if (action case final action?) ...[const SizedBox(width: 8), action],
      ],
    );
  }
}

class _DnsList extends StatelessWidget {
  const _DnsList({
    required this.header,
    required this.count,
    required this.empty,
    required this.itemBuilder,
  });

  final _SectionHeader header;
  final int count;
  final String empty;
  final _DnsRow Function(BuildContext, int) itemBuilder;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      header,
      const SizedBox(height: 10),
      Expanded(
        child: AckwrapTable(
          columns: const [('名称', 25), ('值 / 配置', 45), ('状态', 18), ('操作', 12)],
          rowCount: count,
          cells: (context, index) => itemBuilder(context, index).cells(),
          rowKey: (index) => itemBuilder(context, index).key ?? ValueKey(index),
          compactRow: itemBuilder,
          empty: AckwrapEmptyState(message: empty, icon: header.section.icon),
        ),
      ),
    ],
  );
}

class _DnsRow extends StatelessWidget {
  const _DnsRow({
    super.key,
    required this.title,
    required this.detail,
    required this.status,
    required this.statusIcon,
    this.highlight = false,
    this.actions = const [],
  });

  final String title, detail, status;
  final IconData statusIcon;
  final bool highlight;
  final List<Widget> actions;

  List<Widget> cells() => [
    AckwrapTableText(title, strong: true),
    AckwrapTableText(detail),
    Align(
      alignment: Alignment.centerLeft,
      child: AckwrapStatusPill(
        label: status,
        icon: statusIcon,
        highlight: highlight,
      ),
    ),
    Wrap(spacing: 4, runSpacing: 4, children: actions),
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final info = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: theme.textTheme.labelLarge?.copyWith(
            fontWeight: FontWeight.w700,
          ),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        Text(
          detail,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
        ),
      ],
    );
    final trailing = Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 4,
      children: [
        AckwrapStatusPill(
          label: status,
          icon: statusIcon,
          highlight: highlight,
        ),
        ...actions,
      ],
    );
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 10),
      decoration: _rowDecoration(theme.colorScheme),
      child: LayoutBuilder(
        builder: (context, constraints) => constraints.maxWidth < 365
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [info, const SizedBox(height: 4), trailing],
              )
            : Row(
                children: [
                  Expanded(child: info),
                  const SizedBox(width: 8),
                  trailing,
                ],
              ),
      ),
    );
  }
}

BoxDecoration _rowDecoration(ColorScheme colors) => BoxDecoration(
  color: colors.surfaceContainer,
  borderRadius: BorderRadius.circular(10),
);

Widget _rowButton(
  String key,
  String tooltip,
  IconData icon,
  VoidCallback? act,
) => AckwrapIconAction(
  key: ValueKey(key),
  label: tooltip,
  onPressed: act,
  icon: icon,
  size: AckwrapButtonSize.row,
  variant: icon == Icons.delete_outline
      ? AckwrapButtonVariant.dangerAction
      : AckwrapButtonVariant.secondary,
);
