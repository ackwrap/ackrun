part of 'ssh_hosts_page.dart';

class _SshHostTable extends StatelessWidget {
  const _SshHostTable({
    required this.hosts,
    required this.emptyMessage,
    required this.hidden,
    required this.selected,
    required this.onToggle,
    required this.onShowKey,
    required this.actions,
  });

  final List<SshHost> hosts;
  final String emptyMessage;
  final bool hidden;
  final Set<int> selected;
  final void Function(Iterable<int> ids, bool select)? onToggle;
  final ValueChanged<SshHost>? onShowKey;
  final List<Widget> Function(SshHost) actions;

  @override
  Widget build(BuildContext context) {
    if (hosts.isEmpty) {
      return _SshTableEmpty(
        message: emptyMessage,
        icon: Icons.computer_rounded,
      );
    }
    final count = hosts.where((host) => selected.contains(host.id)).length;
    final all = count == hosts.length;
    final toggle = onToggle;
    final selectAll = AckwrapTableCheckbox(
      density: AckwrapCheckboxDensity.native,
      value: count == 0
          ? false
          : all
          ? true
          : null,
      label: strings.selectSshHostForAllDisplays,
      onChanged: toggle == null
          ? null
          : (_) => toggle(hosts.map((host) => host.id), !all),
    );
    Widget selectHost(SshHost host) => Checkbox(
      key: ValueKey('ssh-host-select-${host.id}'),
      semanticLabel: strings.selection2(host.name.toString()),
      value: selected.contains(host.id),
      onChanged: toggle == null ? null : (value) => toggle([host.id], value!),
    );
    String address(SshHost host) => hidden || host.addressHidden
        ? strings.addressHidden
        : '${host.username}@${host.address}';
    Widget credential(SshHost host, {bool compact = false}) {
      final fingerprint = host.keyTrusted
          ? Tooltip(
              message: strings.checkHostSFingerprints,
              child: AckwrapActionButton(
                label: strings.fingerprintTrusted,
                icon: Icons.fingerprint_rounded,
                size: AckwrapButtonSize.row,
                variant: AckwrapButtonVariant.ghost,
                onPressed: onShowKey == null ? null : () => onShowKey!(host),
              ),
            )
          : AckwrapTableText(strings.fingerprintToBeConfirmed);
      if (compact) {
        return Wrap(
          spacing: 6,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [AckwrapTableText(host.credentialName), fingerprint],
        );
      }
      return Row(
        spacing: 6,
        children: [
          Flexible(child: AckwrapTableText(host.credentialName)),
          fingerprint,
        ],
      );
    }

    Widget tags(SshHost host) => Wrap(
      spacing: 4,
      runSpacing: 4,
      children: [for (final tag in host.tags) AckwrapStatusPill(label: tag)],
    );
    final t = AckwrapTokens.of(context);
    final compactTable =
        t.mobile ||
        SystemVpnScope.maybeOf(context) != null ||
        MediaQuery.sizeOf(context).width < 640;
    if (compactTable) {
      return SingleChildScrollView(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: t.card,
            borderRadius: BorderRadius.circular(t.radiusMedium),
          ),
          child: AckwrapMobileTable(
            rowCount: hosts.length,
            rowKey: (index) => ValueKey(hosts[index].id),
            selected: (index) => selected.contains(hosts[index].id),
            columns: [
              AckwrapMobileColumn(
                '',
                width: 34,
                heading: SizedBox(height: 24, child: selectAll),
                cellAlignment: Alignment.center,
                scaleWidth: false,
              ),
              AckwrapMobileColumn(strings.host2),
              AckwrapMobileColumn(
                strings.status,
                width: 82,
                align: TextAlign.center,
                cellAlignment: Alignment.center,
              ),
              AckwrapMobileColumn(
                strings.operation,
                width: 30,
                align: TextAlign.center,
                cellAlignment: Alignment.center,
                scaleWidth: false,
              ),
            ],
            cells: (context, index, scope) {
              final host = hosts[index];
              return [
                selectHost(host),
                AckwrapMobileTitleCell(
                  title: host.name,
                  dimmed: !host.enabled,
                  subtitle: '${address(host)} · ${host.connectionLabel}',
                ),
                _status(host),
                AckwrapMobileChevron(
                  expanded: scope.expanded,
                  onTap: scope.toggleExpanded,
                  label: strings.operation,
                ),
              ];
            },
            expandedBuilder: (context, index) {
              final host = hosts[index];
              return AckwrapMobileDetailDrawer(
                items: [
                  AckwrapMobileDetailItem(
                    strings.address,
                    Text(address(host)),
                    fullWidth: true,
                  ),
                  if (host.group.isNotEmpty)
                    AckwrapMobileDetailItem(strings.group, Text(host.group)),
                  if (host.tags.isNotEmpty)
                    AckwrapMobileDetailItem(
                      strings.dnsTag2,
                      tags(host),
                      fullWidth: true,
                    ),
                  AckwrapMobileDetailItem(
                    strings.connectionPath,
                    Text(host.connectionLabel),
                  ),
                  AckwrapMobileDetailItem(
                    strings.recentInspection,
                    Text(_sshTimestamp(context, host.checkedAt)),
                  ),
                  AckwrapMobileDetailItem(
                    strings.credentialsAndFingerprint,
                    credential(host, compact: true),
                    fullWidth: true,
                  ),
                ],
                actions: actions(host),
              );
            },
          ),
        ),
      );
    }
    final table = AckwrapTable(
      columns: [
        ('', 3),
        (strings.host2, 15),
        (strings.connectionPath, 6),
        (strings.credentialsAndFingerprint, 14),
        (strings.status, 12),
        (strings.recentInspection, 12),
        (strings.operation, 34),
      ],
      firstHeading: SizedBox(height: 28, child: selectAll),
      cardHeading: Row(children: [selectAll, Text(strings.selectAllHosts)]),
      rowCount: hosts.length,
      rowKey: (index) => ValueKey(hosts[index].id),
      minimumWidth: 930,
      shrinkWrap: true,
      selected: (index) => selected.contains(hosts[index].id),
      cells: (context, index) {
        final host = hosts[index];
        return [
          selectHost(host),
          Row(
            spacing: 8,
            children: [
              Flexible(
                flex: 2,
                child: AckwrapTableText(host.name, strong: true),
              ),
              Flexible(
                flex: 3,
                child: AckwrapTableText(
                  [
                    address(host),
                    if (host.group.isNotEmpty) host.group,
                    ...host.tags,
                  ].join(' · '),
                ),
              ),
            ],
          ),
          AckwrapTableText(host.connectionLabel),
          credential(host),
          _status(host),
          AckwrapTableText(_sshTimestamp(context, host.checkedAt)),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 4,
            runSpacing: 4,
            children: actions(host),
          ),
        ];
      },
      compactRow: (context, index) {
        final host = hosts[index];
        return AckwrapTableCard(
          key: ValueKey(host.id),
          title: host.name,
          leading: selectHost(host),
          trailing: _status(host),
          selected: selected.contains(host.id),
          fields: [
            AckwrapTableField(strings.address, Text(address(host))),
            if (host.group.isNotEmpty)
              AckwrapTableField(strings.group, Text(host.group)),
            if (host.tags.isNotEmpty)
              AckwrapTableField(strings.dnsTag2, tags(host)),
            AckwrapTableField(
              strings.connectionPath,
              Text(host.connectionLabel),
            ),
            AckwrapTableField(
              strings.credentialsAndFingerprint,
              credential(host, compact: true),
            ),
            AckwrapTableField(
              strings.recentInspection,
              Text(_sshTimestamp(context, host.checkedAt)),
            ),
          ],
          actions: actions(host),
        );
      },
    );
    return _SshTableFrame(table: table);
  }

  Widget _status(SshHost host) {
    final label = !host.enabled
        ? strings.disabled
        : switch (host.status) {
            'available' => strings.availableMs(host.latency.toString()),
            'unavailable' => strings.connectionFailed,
            'host_key_pending' => strings.toBeConfirmed,
            _ => strings.notTested,
          };
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Tooltip(
        message: label,
        excludeFromSemantics: true,
        child: DefaultTextStyle.merge(
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          child: AckwrapStatusPill(
            label: label,
            highlight: host.enabled && host.status == 'available',
            isError: host.enabled && host.status == 'unavailable',
          ),
        ),
      ),
    );
  }
}

class _SshCredentialTable extends StatelessWidget {
  const _SshCredentialTable({
    required this.credentials,
    required this.onRevealPassword,
    required this.actions,
  });

  final List<SshCredential> credentials;
  final ValueChanged<SshCredential>? onRevealPassword;
  final List<Widget> Function(SshCredential) actions;

  Widget? _revealButton(SshCredential item) {
    if (item.authType != SshAuthType.password || !item.hasSecret) return null;
    final reveal = onRevealPassword;
    return AckwrapActionButton(
      label: strings.viewPassword,
      icon: Icons.visibility_outlined,
      size: AckwrapButtonSize.table,
      onPressed: reveal == null ? null : () => reveal(item),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (credentials.isEmpty) {
      return _SshTableEmpty(
        message: strings.sshNotAvailablePasswordsAndPrivate,
        icon: Icons.key_outlined,
      );
    }
    final t = AckwrapTokens.of(context);
    final compactTable =
        t.mobile ||
        SystemVpnScope.maybeOf(context) != null ||
        MediaQuery.sizeOf(context).width < 640;
    if (compactTable) {
      return SingleChildScrollView(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: t.card,
            borderRadius: BorderRadius.circular(t.radiusMedium),
          ),
          child: AckwrapMobileTable(
            rowCount: credentials.length,
            rowKey: (index) => ValueKey(credentials[index].id),
            columns: [
              AckwrapMobileColumn(strings.name, horizontalPadding: 8),
              AckwrapMobileColumn(
                strings.authenticationType,
                width: 96,
                align: TextAlign.center,
                cellAlignment: Alignment.center,
              ),
              AckwrapMobileColumn(
                strings.operation,
                width: 30,
                align: TextAlign.center,
                cellAlignment: Alignment.center,
                scaleWidth: false,
              ),
            ],
            cells: (context, index, scope) {
              final item = credentials[index];
              final reveal = _revealButton(item);
              return [
                AckwrapMobileTitleCell(
                  title: item.name,
                  badge: AckwrapMobilePill(item.authType.label),
                  subtitle:
                      item.fingerprint ??
                      _sshTimestamp(context, item.updatedAt),
                ),
                reveal ??
                    Text(
                      item.authType.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 11),
                    ),
                AckwrapMobileChevron(
                  expanded: scope.expanded,
                  onTap: scope.toggleExpanded,
                  label: strings.operation,
                ),
              ];
            },
            expandedBuilder: (context, index) {
              final item = credentials[index];
              return AckwrapMobileDetailDrawer(
                items: [
                  if (item.fingerprint case final fingerprint?)
                    AckwrapMobileDetailItem(
                      strings.publicKeyFingerprints,
                      Text(fingerprint),
                      fullWidth: true,
                    ),
                  AckwrapMobileDetailItem(
                    strings.updateTime,
                    Text(_sshTimestamp(context, item.updatedAt)),
                  ),
                ],
                actions: actions(item),
              );
            },
          ),
        ),
      );
    }
    final table = AckwrapTable(
      columns: [
        (strings.name, 3),
        (strings.authenticationType, 4),
        (strings.publicKeyFingerprints, 6),
        (strings.updateTime, 3),
        (strings.operation, 2),
      ],
      rowCount: credentials.length,
      rowKey: (index) => ValueKey(credentials[index].id),
      minimumWidth: 700,
      shrinkWrap: true,
      cells: (context, index) {
        final item = credentials[index];
        final reveal = _revealButton(item);
        return [
          AckwrapTableText(item.name, strong: true),
          if (reveal == null)
            AckwrapTableText(item.authType.label)
          else
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 4,
              children: [AckwrapTableText(item.authType.label), reveal],
            ),
          AckwrapTableText(item.fingerprint ?? '—'),
          AckwrapTableText(_sshTimestamp(context, item.updatedAt)),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 4,
            runSpacing: 4,
            children: actions(item),
          ),
        ];
      },
      compactRow: (context, index) {
        final item = credentials[index];
        return AckwrapTableCard(
          key: ValueKey(item.id),
          title: item.name,
          trailing: Text(item.authType.label),
          fields: [
            if (item.fingerprint case final fingerprint?)
              AckwrapTableField(
                strings.publicKeyFingerprints,
                Text(fingerprint),
              ),
            AckwrapTableField(
              strings.updateTime,
              Text(_sshTimestamp(context, item.updatedAt)),
            ),
          ],
          actions: [?(_revealButton(item)), ...actions(item)],
        );
      },
    );
    return _SshTableFrame(table: table);
  }
}

class _SshTableFrame extends StatelessWidget {
  const _SshTableFrame({required this.table});

  final AckwrapTable table;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final minimumWidth = MediaQuery.textScalerOf(context)
          .scale(table.minimumWidth);
      return SingleChildScrollView(
        child: constraints.maxWidth < minimumWidth
            ? table
            : Card(
                margin: EdgeInsets.zero,
                clipBehavior: Clip.antiAlias,
                child: table,
              ),
      );
    },
  );
}

class _SshTableEmpty extends StatelessWidget {
  const _SshTableEmpty({required this.message, required this.icon});

  final String message;
  final IconData icon;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: Card(
      margin: EdgeInsets.zero,
      child: SizedBox(
        width: double.infinity,
        height: 174,
        child: AckwrapEmptyState(message: message, icon: icon),
      ),
    ),
  );
}

String _sshTimestamp(BuildContext context, DateTime? time) {
  if (time == null) return '—';
  final local = time.toLocal();
  final format = MaterialLocalizations.of(context);
  return '${format.formatCompactDate(local)} '
      '${format.formatTimeOfDay(TimeOfDay.fromDateTime(local), alwaysUse24HourFormat: true)}';
}
