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
    final selectAll = Checkbox(
      value: count == 0
          ? false
          : all
          ? true
          : null,
      tristate: true,
      semanticLabel: '选择全部显示的 SSH 主机',
      onChanged: toggle == null
          ? null
          : (_) => toggle(hosts.map((host) => host.id), !all),
    );
    Widget selectHost(SshHost host) => Checkbox(
      key: ValueKey('ssh-host-select-${host.id}'),
      semanticLabel: '选择 ${host.name}',
      value: selected.contains(host.id),
      onChanged: toggle == null ? null : (value) => toggle([host.id], value!),
    );
    String address(SshHost host) => hidden || host.addressHidden
        ? '地址已隐藏'
        : '${host.username}@${host.address}';
    Widget credential(SshHost host) => Row(
      spacing: 6,
      children: [
        Flexible(child: AckwrapTableText(host.credentialName)),
        if (host.keyTrusted)
          Tooltip(
            message: '查看主机指纹',
            child: AckwrapActionButton(
              label: '指纹已信任',
              icon: Icons.fingerprint_rounded,
              size: AckwrapButtonSize.row,
              variant: AckwrapButtonVariant.ghost,
              onPressed: onShowKey == null ? null : () => onShowKey!(host),
            ),
          )
        else
          const AckwrapTableText('指纹待确认'),
      ],
    );
    Widget tags(SshHost host) => Wrap(
      spacing: 4,
      runSpacing: 4,
      children: [for (final tag in host.tags) AckwrapStatusPill(label: tag)],
    );
    final table = AckwrapTable(
      columns: const [
        ('', 3),
        ('主机', 15),
        ('连接路径', 6),
        ('凭据 / 指纹', 14),
        ('状态', 12),
        ('最近检查', 12),
        ('操作', 34),
      ],
      firstHeading: SizedBox(height: 28, child: selectAll),
      cardHeading: Row(children: [selectAll, const Text('选择全部主机')]),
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
            AckwrapTableField('地址', Text(address(host))),
            if (host.group.isNotEmpty)
              AckwrapTableField('分组', Text(host.group)),
            if (host.tags.isNotEmpty) AckwrapTableField('标签', tags(host)),
            AckwrapTableField('连接路径', Text(host.connectionLabel)),
            AckwrapTableField('凭据 / 指纹', credential(host)),
            AckwrapTableField(
              '最近检查',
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
        ? '已停用'
        : switch (host.status) {
            'available' => '可用 · ${host.latency} ms',
            'unavailable' => '连接失败',
            'host_key_pending' => '待确认指纹',
            _ => '未测试',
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
  const _SshCredentialTable({required this.credentials, required this.actions});

  final List<SshCredential> credentials;
  final List<Widget> Function(SshCredential) actions;

  @override
  Widget build(BuildContext context) {
    if (credentials.isEmpty) {
      return const _SshTableEmpty(
        message: '暂无 SSH 凭据。密码和私钥由后端加密保存。',
        icon: Icons.key_outlined,
      );
    }
    final table = AckwrapTable(
      columns: const [
        ('名称', 4),
        ('认证类型', 2),
        ('公钥指纹', 6),
        ('更新时间', 4),
        ('操作', 2),
      ],
      rowCount: credentials.length,
      rowKey: (index) => ValueKey(credentials[index].id),
      minimumWidth: 700,
      shrinkWrap: true,
      cells: (context, index) {
        final item = credentials[index];
        return [
          AckwrapTableText(item.name, strong: true),
          AckwrapTableText(item.authType.label),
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
              AckwrapTableField('公钥指纹', Text(fingerprint)),
            AckwrapTableField(
              '更新时间',
              Text(_sshTimestamp(context, item.updatedAt)),
            ),
          ],
          actions: actions(item),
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
      final minimumWidth = MediaQuery.textScalerOf(
        context,
      ).scale(table.minimumWidth);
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
