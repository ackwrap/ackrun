part of 'dns_page.dart';

String _label(String value, {String empty = '—'}) =>
    value.isEmpty ? empty : dnsSafeLabel(value) ?? strings.hidden;

typedef _DnsPreset = (
  String label,
  String tag,
  String type,
  String address,
  String detour,
);

// Same built-in presets as DNSPage.vue. Selecting a preset pre-fills the
// editor; only its Save button sends a request.
List<_DnsPreset> get _dnsPresets => [
  (strings.aliDoh, 'dns_ali', 'https', 'https://dns.alidns.com/dns-query', ''),
  (strings.aliDnsUdp, 'dns_ali_udp', 'udp', '223.5.5.5', ''),
  (strings.aliDnsUdpStandby, 'dns_ali_udp_2', 'udp', '223.6.6.6', ''),
  (strings.dnppodDoh, 'dns_tencent', 'https', 'https://doh.pub/dns-query', ''),
  (strings.dnpspodUdp, 'dns_tencent_udp', 'udp', '119.29.29.29', ''),
  (
    strings.communicateDnppdUdpBackup,
    'dns_tencent_udp_2',
    'udp',
    '119.28.28.28',
    '',
  ),
  (
    'Cloudflare DoH',
    'dns_cloudflare',
    'https',
    'https://cloudflare-dns.com/dns-query',
    'proxy',
  ),
  (
    'Google DoH',
    'dns_google',
    'https',
    'https://dns.google/dns-query',
    'proxy',
  ),
  (
    'Quad9 DoH',
    'dns_quad9',
    'https',
    'https://dns.quad9.net/dns-query',
    'proxy',
  ),
  ('114 DNS UDP', 'dns_114', 'udp', '114.114.114.114', ''),
  (strings.text100DnsUdp, 'dns_baidu', 'udp', '180.76.76.76', ''),
  (strings.moveDnsUdp, 'dns_mobile', 'udp', '211.136.192.6', ''),
  (strings.chinaUnicomDnsUdp, 'dns_unicom', 'udp', '123.125.81.6', ''),
  (strings.telecommunicationsDnsUdp, 'dns_telecom', 'udp', '202.96.128.86', ''),
];

class _DnsCard extends StatelessWidget {
  const _DnsCard({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final mobile = SystemVpnScope.maybeOf(context) != null;
    return Card(
      margin: EdgeInsets.zero,
      shape: t.dark
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(t.radiusCard),
              side: BorderSide(color: Color.alphaBlend(t.cardBorder, t.card)),
            )
          : null,
      child: Padding(padding: EdgeInsets.all(mobile ? 12 : 21), child: child),
    );
  }
}

class _DnsTableSection extends StatelessWidget {
  const _DnsTableSection({
    super.key,
    required this.title,
    required this.table,
    this.action,
    this.message,
    this.icon,
    this.wrap = false,
  });

  final String title;
  final Widget table;
  final Widget? action;
  final String? message;
  final IconData? icon;
  final bool wrap;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final mobile = SystemVpnScope.maybeOf(context) != null;
    final text = Theme.of(context).textTheme;
    final heading = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 4,
      children: [
        Semantics(
          header: true,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 4,
            children: [
              if (icon case final item?) Icon(item, size: 17, color: t.text),
              Flexible(child: Text(title, style: text.titleSmall)),
            ],
          ),
        ),
        if (message case final hint?)
          Text(
            hint,
            style: text.bodySmall?.copyWith(color: t.tertiary, height: 4 / 3),
          ),
      ],
    );
    return _DnsCard(
      child: Column(
        spacing: mobile ? 10 : 16,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (wrap)
            OverflowBar(
              alignment: MainAxisAlignment.spaceBetween,
              overflowAlignment: OverflowBarAlignment.start,
              spacing: 12,
              overflowSpacing: 12,
              children: [heading, ?action],
            )
          else
            Row(
              spacing: 12,
              children: [
                Expanded(child: heading),
                ?action,
              ],
            ),
          table,
        ],
      ),
    );
  }
}

Widget _dnsTable({
  required Key key,
  required List<AckwrapTableColumn> columns,
  required int count,
  required String empty,
  required Key Function(int) rowKey,
  required List<Widget> Function(BuildContext, int) cells,
  required IndexedWidgetBuilder cards,
  Widget Function(BuildContext, int, Widget)? wrapRow,
}) => AckwrapTable(
  key: key,
  columns: columns,
  minimumWidth: 760,
  minimumRowHeight: 44,
  cardViewportWidth: 640,
  cellInset: 12,
  shrinkWrap: true,
  rowCount: count,
  rowKey: rowKey,
  wrapRow: wrapRow,
  empty: Padding(
    padding: const EdgeInsets.symmetric(vertical: 40),
    child: Text(empty, textAlign: TextAlign.center),
  ),
  cells: cells,
  compactRow: cards,
);

Widget _dnsPairs(Widget first, Widget second, {bool mobile = false}) =>
    AckwrapFormColumns(
      columns: 2,
      minViewportWidth: 0,
      minColumnWidth: 98,
      columnGap: mobile ? 10 : 16,
      rowGap: mobile ? 8 : 12,
      children: [first, second],
    );

Widget _dnsStatus(
  BuildContext context,
  bool enabled, {
  Key? key,
  VoidCallback? onToggle,
}) => Align(
  alignment: AlignmentDirectional.centerStart,
  child: AckwrapActionButton(
    key: key,
    label: enabled ? strings.enable : strings.disable,
    size: MediaQuery.sizeOf(context).width < 640
        ? AckwrapButtonSize.table
        : AckwrapButtonSize.row,
    variant: enabled
        ? AckwrapButtonVariant.successAction
        : AckwrapButtonVariant.secondary,
    onPressed: onToggle,
  ),
);

Widget _dnsBadge(BuildContext context, String text, {bool highlight = false}) {
  final t = AckwrapTokens.of(context);
  return DecoratedBox(
    decoration: ShapeDecoration(
      color: highlight ? t.buttonPrimary : t.buttonFill,
      shape: const StadiumBorder(),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 10,
          height: 1.3,
          color: highlight ? t.buttonText : t.secondary,
        ),
      ),
    ),
  );
}

Widget _dnsRowAction(
  BuildContext context,
  String id,
  String label,
  VoidCallback? onPressed, {
  IconData? icon,
  bool destructive = false,
}) => AckwrapActionButton(
  key: ValueKey(id),
  label: label,
  icon: icon,
  size: MediaQuery.sizeOf(context).width < 640
      ? AckwrapButtonSize.table
      : AckwrapButtonSize.row,
  variant: destructive
      ? AckwrapButtonVariant.dangerAction
      : AckwrapButtonVariant.secondary,
  onPressed: onPressed,
);

class _ServerList extends StatefulWidget {
  const _ServerList({
    required this.servers,
    required this.settings,
    required this.references,
    this.onAdd,
    this.onEdit,
    this.onDelete,
    this.onToggle,
    this.onReorder,
  });

  final List<DnsServer> servers;
  final DnsGlobalSettings? settings;
  final Map<String, String>? references;
  final ValueChanged<_DnsPreset?>? onAdd;
  final void Function(DnsServer, String?)? onEdit;
  final ValueChanged<DnsServer>? onDelete, onToggle;
  final ValueChanged<List<int>>? onReorder;

  @override
  State<_ServerList> createState() => _ServerListState();
}

class _ServerListState extends State<_ServerList> {
  static List<AckwrapTableColumn> get _columns => [
    (strings.sort, 82),
    (strings.dnsTag, 164),
    (strings.typeLabel, 88),
    (strings.address, 330),
    (strings.detour, 97),
    (strings.status, 132),
    (strings.operation, 212),
  ];
  _DnsPreset _preset = _dnsPresets.first;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final mobile = SystemVpnScope.maybeOf(context) != null;
    final servers = widget.servers;
    final sort = TableRowReorder(
      snapshot: servers,
      ids: [for (final server in servers) server.id],
      locked: {
        for (final server in servers)
          if (server.isFakeIp) server.id,
      },
      onSave: widget.onReorder,
    );
    final settings = widget.settings;
    final showFakeIp = settings?.fakeIpEnabled == true;
    Key rowKey(int index) => ValueKey(
      index < servers.length
          ? 'dns-server-${servers[index].id}'
          : 'dns-system-server',
    );

    (List<Widget>, List<Widget>) row(BuildContext context, int index) {
      if (index == servers.length) {
        return (
          [
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TableOrderLock(strings.systemFakeipStretchToLast),
            ),
            Wrap(
              spacing: 6,
              children: [
                const AckwrapTableText('fakeip', strong: true),
                _dnsBadge(context, strings.system, highlight: true),
              ],
            ),
            const Text('fakeip'),
            AckwrapTableText(
              '${settings!.fakeIpV4Label} / ${settings.fakeIpV6Label}',
            ),
            const Text('—'),
            Text(strings.enableByMode, style: TextStyle(color: t.success)),
          ],
          [Text(strings.readOnly, style: TextStyle(color: t.tertiary))],
        );
      }
      final server = servers[index];
      final reference = widget.references == null
          ? strings.globalSettingsOrRulesNotRead
          : widget.references![server.tag];
      final edit = server.isEditable && widget.onEdit != null;
      final canToggle =
          server.isEditable &&
          (!server.enabled || reference == null) &&
          widget.references != null &&
          widget.onToggle != null;
      return (
        [
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: server.isFakeIp
                ? TableOrderLock(strings.oldVersionFakeipDoesNotParticipate)
                : TableOrderGrip(
                    key: ValueKey('dns-server-order:${server.id}'),
                    sort: sort,
                    id: server.id,
                    label: _label(server.tag),
                  ),
          ),
          Wrap(
            spacing: 6,
            children: [
              AckwrapTableText(_label(server.tag), strong: true),
              if (server.isFakeIp) _dnsBadge(context, strings.oldEdition),
            ],
          ),
          AckwrapTableText(_label(server.type)),
          AckwrapTableText(server.isFakeIp ? '—' : server.addressLabel),
          AckwrapTableText(_label(server.detour)),
          server.isFakeIp
              ? Text(
                  strings.doNotParticipateInGeneration,
                  style: TextStyle(color: t.warning),
                )
              : _dnsStatus(
                  context,
                  server.enabled,
                  key: ValueKey('dns-toggle-server-${server.id}'),
                  onToggle: canToggle ? () => widget.onToggle!(server) : null,
                ),
        ],
        [
          if (server.isEditable)
            _dnsRowAction(
              context,
              'dns-edit-server-${server.id}',
              strings.edit,
              edit ? () => widget.onEdit!(server, reference) : null,
            ),
          if (server.isEditable && reference == null)
            _dnsRowAction(
              context,
              'dns-delete-server-${server.id}',
              strings.delete,
              widget.onDelete == null ? null : () => widget.onDelete!(server),
              icon: Icons.delete_outline,
              destructive: true,
            )
          else if (!server.isEditable)
            Text(strings.readOnly, style: TextStyle(color: t.tertiary)),
        ],
      );
    }

    return _DnsTableSection(
      key: const ValueKey('dns-servers-section'),
      title: strings.dnsServers,
      wrap: true,
      action: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          SizedBox(
            width: 186,
            child: _dropdown<_DnsPreset>(
              key: const ValueKey('dns-server-preset'),
              label: strings.internalDnsServers,
              showLabel: false,
              value: _preset,
              choices: {for (final preset in _dnsPresets) preset: preset.$1},
              onChanged: widget.onAdd == null
                  ? null
                  : (value) => setState(() => _preset = value),
            ),
          ),
          AckwrapActionButton(
            label: strings.addBuiltupServer,
            onPressed: widget.onAdd == null
                ? null
                : () => widget.onAdd!(_preset),
          ),
          AckwrapActionButton(
            label: strings.newServer,
            icon: Icons.add,
            onPressed: widget.onAdd == null ? null : () => widget.onAdd!(null),
          ),
        ],
      ),
      table: _dnsTable(
        key: const ValueKey('dns-servers-table'),
        columns: _columns,
        count: servers.length + (showFakeIp ? 1 : 0),
        rowKey: rowKey,
        wrapRow: (_, index, row) => index == servers.length
            ? row
            : sort.dropTarget(servers[index].id, row),
        empty: strings.noDnsServerAvailable,
        cells: (context, index) {
          final (fields, actions) = row(context, index);
          return [
            ...fields,
            Wrap(spacing: 8, runSpacing: 4, children: actions),
          ];
        },
        cards: (context, index) {
          final (fields, actions) = row(context, index);
          Widget field(int i) => AckwrapTableField(_columns[i].$1, fields[i]);
          if (mobile) {
            return AckwrapTableCard(
              key: rowKey(index),
              fields: [
                _dnsPairs(field(0), field(1), mobile: true),
                _dnsPairs(field(2), field(3), mobile: true),
                _dnsPairs(field(4), field(5), mobile: true),
              ],
              actions: actions,
            );
          }
          return AckwrapTableCard(
            key: rowKey(index),
            fields: [
              _dnsPairs(field(0), field(1)),
              field(2),
              field(3),
              _dnsPairs(field(4), field(5)),
            ],
            actions: actions,
          );
        },
      ),
    );
  }
}

class _HostList extends StatelessWidget {
  const _HostList({
    required this.hosts,
    this.onAdd,
    this.onEdit,
    this.onDelete,
    this.onToggle,
  });

  final List<DnsHost> hosts;
  final VoidCallback? onAdd;
  final ValueChanged<DnsHost>? onEdit, onDelete, onToggle;
  static List<AckwrapTableColumn> get _columns => [
    (strings.accurateDomainName, 226),
    (strings.returnToAddress, 355),
    (strings.remarks, 128),
    (strings.status, 118),
    (strings.operation, 275),
  ];

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final mobile = SystemVpnScope.maybeOf(context) != null;
    Key rowKey(int index) => ValueKey('dns-host-${hosts[index].id}');

    (List<Widget>, List<Widget>) row(BuildContext context, int index) {
      final host = hosts[index];
      return (
        [
          AckwrapTableText(host.domain, strong: true),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              for (final address in host.addresses)
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: t.sidebarHover,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    child: Text(
                      address,
                      style: const TextStyle(fontFamily: 'monospace'),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
            ],
          ),
          AckwrapTableText(_label(host.comment)),
          _dnsStatus(
            context,
            host.enabled,
            key: ValueKey('dns-toggle-host-${host.id}'),
            onToggle: onToggle == null ? null : () => onToggle!(host),
          ),
        ],
        [
          _dnsRowAction(
            context,
            'dns-edit-host-${host.id}',
            strings.edit,
            onEdit == null ? null : () => onEdit!(host),
            icon: Icons.edit_outlined,
          ),
          _dnsRowAction(
            context,
            'dns-delete-host-${host.id}',
            strings.delete,
            onDelete == null ? null : () => onDelete!(host),
            icon: Icons.delete_outline,
            destructive: true,
          ),
        ],
      );
    }

    return _DnsTableSection(
      key: const ValueKey('dns-hosts-section'),
      title: strings.hostsStaticMap,
      message: strings.forAccurateDomainNamesReturnTo,
      icon: Icons.menu_book_outlined,
      wrap: true,
      action: AckwrapActionButton(
        label: strings.addMap,
        icon: Icons.add,
        onPressed: onAdd,
      ),
      table: _dnsTable(
        key: const ValueKey('dns-hosts-table'),
        columns: _columns,
        count: hosts.length,
        rowKey: rowKey,
        empty: strings.notAvailableHostsStaticMap,
        cells: (context, index) {
          final (fields, actions) = row(context, index);
          return [
            ...fields,
            Wrap(spacing: 8, runSpacing: 4, children: actions),
          ];
        },
        cards: (context, index) {
          final (fields, actions) = row(context, index);
          if (mobile) {
            return AckwrapTableCard(
              key: rowKey(index),
              title: hosts[index].domain,
              trailing: fields[3],
              fields: [
                AckwrapTableField(strings.returnToAddress, fields[1]),
                AckwrapTableField(strings.remarks, fields[2]),
              ],
              actions: actions,
            );
          }
          return AckwrapTableCard(
            key: rowKey(index),
            title: hosts[index].domain,
            fields: [
              AckwrapTableField(strings.returnToAddress, fields[1]),
              _dnsPairs(
                AckwrapTableField(strings.remarks, fields[2]),
                AckwrapTableField(strings.status, fields[3]),
              ),
            ],
            actions: actions,
          );
        },
      ),
    );
  }
}

class _RuleList extends StatelessWidget {
  const _RuleList({
    required this.rules,
    required this.servers,
    required this.settings,
    this.onEdit,
    this.onDelete,
    this.onToggle,
    this.onMove,
  });

  final List<DnsRule> rules;
  final List<DnsServer>? servers;
  final DnsGlobalSettings? settings;
  final void Function(List<DnsServer>, [DnsRule?])? onEdit;
  final ValueChanged<DnsRule>? onDelete;
  final void Function(DnsRule, DnsServer)? onToggle;
  final void Function(int id, int delta)? onMove;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final mobile = SystemVpnScope.maybeOf(context) != null;
    final columns = [
      (strings.sort, 122),
      (strings.matchingConditions, 462),
      (strings.dnsServers, 132),
      (strings.disableCache, 102),
      (strings.status, 119),
      (strings.operation, 165),
    ];
    final available = [
      for (final server in servers ?? const <DnsServer>[])
        if (server.enabled && !server.isFakeIp) server,
    ];
    final fakeTags = dnsFakeIpTags(servers ?? const []);
    final visible = [
      for (final rule in rules)
        if (!rule.hasLegacyOutbound) rule,
    ];
    final showFakeIp = settings?.fakeIpEnabled == true;
    Key rowKey(int index) => ValueKey(
      index < visible.length
          ? 'dns-rule-${visible[index].id}'
          : 'dns-system-rule',
    );

    (List<Widget>, List<Widget>) row(BuildContext context, int index) {
      if (index == visible.length) {
        return (
          [
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: _dnsBadge(context, strings.system, highlight: true),
            ),
            AckwrapTableText(strings.fieldValue(strings.queryType, 'A, AAAA')),
            const Text('fakeip'),
            Text(strings.no),
            Text(strings.enableByMode, style: TextStyle(color: t.success)),
          ],
          [Text(strings.readOnly, style: TextStyle(color: t.tertiary))],
        );
      }
      final rule = visible[index];
      final legacy = fakeTags.contains(rule.server);
      final editable =
          servers != null && !legacy && rule.editableMatches != null;
      final server = available
          .where((item) => item.tag == rule.server)
          .firstOrNull;
      return (
        [
          Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [
              for (final (delta, label, icon) in [
                (-1, strings.moveUp, Icons.arrow_upward_rounded),
                (1, strings.moveDown, Icons.arrow_downward_rounded),
              ])
                AckwrapIconAction(
                  key: ValueKey('dns-rule-order:${rule.id}:$delta'),
                  label: label,
                  icon: icon,
                  size: AckwrapButtonSize.row,
                  onPressed:
                      legacy ||
                          onMove == null ||
                          index + delta < 0 ||
                          index + delta >= visible.length ||
                          fakeTags.contains(visible[index + delta].server)
                      ? null
                      : () => onMove!(rule.id, delta),
                ),
            ],
          ),
          AckwrapTableText(rule.conditionsLabel),
          AckwrapTableText(_label(rule.server)),
          Text(rule.disableCache ? strings.yes : strings.no),
          legacy
              ? Text(
                  strings.doNotParticipateInGeneration,
                  style: TextStyle(color: t.warning),
                )
              : _dnsStatus(
                  context,
                  rule.enabled,
                  key: ValueKey('dns-toggle-rule-${rule.id}'),
                  onToggle: !editable || server == null || onToggle == null
                      ? null
                      : () => onToggle!(rule, server),
                ),
        ],
        [
          if (editable && available.isNotEmpty)
            _dnsRowAction(
              context,
              'dns-edit-rule-${rule.id}',
              strings.edit,
              onEdit == null ? null : () => onEdit!(available, rule),
            ),
          if (editable)
            _dnsRowAction(
              context,
              'dns-delete-rule-${rule.id}',
              strings.delete,
              onDelete == null ? null : () => onDelete!(rule),
              destructive: true,
            )
          else
            Text(strings.readOnly, style: TextStyle(color: t.tertiary)),
        ],
      );
    }

    return _DnsTableSection(
      key: const ValueKey('dns-rules-section'),
      title: strings.dnsRules2,
      message: strings.topDownMatchingAppropriateToConfigure,
      action: AckwrapActionButton(
        label: strings.newRule,
        icon: Icons.add,
        onPressed: available.isEmpty || onEdit == null
            ? null
            : () => onEdit!(available),
      ),
      table: _dnsTable(
        key: const ValueKey('dns-rules-table'),
        columns: columns,
        count: visible.length + (showFakeIp ? 1 : 0),
        rowKey: rowKey,
        empty: strings.noDnsRulesAvailable,
        cells: (context, index) {
          final (fields, actions) = row(context, index);
          return [
            ...fields,
            Wrap(spacing: 8, runSpacing: 4, children: actions),
          ];
        },
        cards: (context, index) {
          final (fields, actions) = row(context, index);
          Widget field(int i) => AckwrapTableField(columns[i].$1, fields[i]);
          if (mobile) {
            return AckwrapTableCard(
              key: rowKey(index),
              fields: [
                _dnsPairs(field(0), field(4), mobile: true),
                field(1),
                _dnsPairs(field(2), field(3), mobile: true),
              ],
              actions: actions,
            );
          }
          return AckwrapTableCard(
            key: rowKey(index),
            fields: [
              field(0),
              field(1),
              _dnsPairs(field(2), field(3)),
              field(4),
            ],
            actions: actions,
          );
        },
      ),
    );
  }
}
