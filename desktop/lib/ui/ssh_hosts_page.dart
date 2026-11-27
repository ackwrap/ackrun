import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ackwrap_api.dart' show ApiException, SshHostKeyChallenge;
import '../node_entries_api.dart';
import '../ssh_hosts_api.dart';
import 'advanced_tool_widgets.dart';
import 'source_widgets.dart';

part 'ssh_host_forms.dart';
part 'ssh_host_keys.dart';

typedef _SshWorkspace = ({
  bool hideAddress,
  List<SshHost> hosts,
  List<SshCredential> credentials,
});

class SshHostsPage extends StatefulWidget {
  const SshHostsPage({
    super.key,
    required this.api,
    required this.entries,
    required this.refreshRevision,
  });

  final SshHostsApi api;
  final NodeEntriesApi entries;
  final int refreshRevision;

  @override
  State<SshHostsPage> createState() => _SshHostsPageState();
}

class _SshHostsPageState extends State<SshHostsPage> {
  final _dialogs = SourceDialogScope();
  late Future<_SshWorkspace> _workspace = _load();
  bool _busy = false;
  bool _changingPrivacy = false;
  String _search = '';

  bool _active() => mounted;

  Future<_SshWorkspace> _load() async {
    final hideAddress = await widget.api.getHideAddress();
    final hosts = await widget.api.listHosts();
    if (hideAddress && hosts.any((host) => !host.addressHidden)) {
      throw const ApiException('地址隐藏设置已变化，请刷新列表。');
    }
    return (
      hideAddress: hideAddress,
      hosts: hosts,
      credentials: await widget.api.listCredentials(),
    );
  }

  @override
  void didUpdateWidget(SshHostsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshRevision != widget.refreshRevision) {
      _workspace = _load();
    }
  }

  @override
  void dispose() {
    _dialogs.dispose();
    super.dispose();
  }

  void _reload() {
    final pending = _load();
    setState(() {
      _workspace = pending;
    });
  }

  void _feedback(String message, {bool error = false}) {
    AckwrapToastHost.show(
      context,
      message,
      kind: error ? AckwrapToastKind.error : AckwrapToastKind.success,
    );
  }

  Future<void> _editHost(
    List<SshCredential> credentials, [
    SshHost? host,
  ]) async {
    final result = await _dialogs.show<SshHost>(
      context,
      (_) => _SshHostEditor(
        api: widget.api,
        entries: widget.entries,
        credentials: credentials,
        active: _active,
        host: host,
      ),
    );
    if (mounted && result != null) {
      _reload();
      _feedback(host == null ? 'SSH 主机已创建。' : 'SSH 主机已更新。');
    }
  }

  Future<void> _editCredential([SshCredential? credential]) async {
    final result = await _dialogs.show<SshCredential>(
      context,
      (_) => _SshCredentialEditor(
        api: widget.api,
        active: _active,
        credential: credential,
      ),
    );
    if (mounted && result != null) {
      _reload();
      _feedback(credential == null ? 'SSH 凭据已创建。' : 'SSH 凭据已更新。');
    }
  }

  Future<void> _remove({
    required String title,
    required String message,
    required Future<void> Function() action,
  }) async {
    final removed = await _dialogs.show<bool>(
      context,
      (_) => AdvancedEditDialog<bool>(
        title: '删除$title？',
        label: '删除',
        variant: AckwrapButtonVariant.danger,
        size: AckwrapDialogSize.small,
        active: _active,
        content: (_) => Text(message),
        submit: () async {
          await action();
          return true;
        },
      ),
    );
    if (mounted && removed == true) {
      _reload();
      _feedback('$title 已删除。');
    }
  }

  Future<void> _changePrivacy(bool hide) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _changingPrivacy = true;
    });
    try {
      final saved = await widget.api.setHideAddress(hide);
      if (saved != hide) throw const ApiException('后端未确认地址隐藏设置。');
      if (mounted) _feedback(hide ? 'SSH 主机地址已隐藏。' : 'SSH 主机地址已显示。');
    } catch (error) {
      if (mounted) _feedback('保存失败：${advancedToolError(error)}', error: true);
    } finally {
      if (mounted) {
        _busy = false;
        _changingPrivacy = false;
        _reload();
      }
    }
  }

  Future<void> _testHost(SshHost host) async {
    if (_busy || _dialogs.isOpen || !host.enabled) return;
    setState(() => _busy = true);
    try {
      final latency = await widget.api.testHost(host.id);
      if (mounted) _feedback('SSH 连接成功，耗时 $latency ms。');
    } on SshHostKeyChallenge catch (challenge) {
      if (!mounted) return;
      final trusted = await _dialogs.show<bool>(
        context,
        (_) => _SshTrustDialog(
          hostName: host.name,
          challenge: challenge,
          active: _active,
          submit: () => widget.api.trustHostKey(host.id, challenge),
        ),
      );
      if (mounted && trusted == true) {
        _feedback(challenge.rotate ? '主机指纹已轮换，请重新测试。' : '主机指纹已信任，请重新测试。');
      }
    } catch (error) {
      if (mounted) {
        _feedback('SSH 测试失败：${advancedToolError(error)}', error: true);
      }
    } finally {
      if (mounted) {
        _busy = false;
        _reload();
      }
    }
  }

  Future<void> _showHostKey(SshHost host) async {
    if (_busy || _dialogs.isOpen) return;
    setState(() => _busy = true);
    try {
      final key = await widget.api.hostKey(host.id);
      if (!mounted) return;
      final removed = await _dialogs.show<bool>(
        context,
        (_) => _SshSavedKeyDialog(
          hostName: host.name,
          hostKey: key,
          active: _active,
          remove: () => widget.api.removeHostKey(host.id),
        ),
      );
      if (mounted && removed == true) {
        _reload();
        _feedback('主机指纹信任已移除。');
      }
    } catch (error) {
      if (mounted) {
        _feedback('读取主机指纹失败：${advancedToolError(error)}', error: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _workspace,
    builder: (context, snapshot) {
      final data = snapshot.data;
      final loaded =
          !_changingPrivacy && snapshot.connectionState == ConnectionState.done;
      final editable = loaded && data != null && !_busy;
      return AdvancedToolScroll(
        key: const ValueKey('ssh-hosts-page'),
        children: [
          AdvancedToolSection(
            title: '主机列表',
            description: '通过本机 Ackwrap 管理 SSH 主机和连接路径。',
            actions: [
              AckwrapActionButton(
                label: '刷新列表',
                icon: Icons.refresh_rounded,
                onPressed: loaded && !_busy ? _reload : null,
              ),
              AckwrapActionButton(
                label: '新增 SSH 主机',
                icon: Icons.add_rounded,
                variant: AckwrapButtonVariant.primary,
                onPressed: editable && data.credentials.isNotEmpty
                    ? () => _editHost(data.credentials)
                    : null,
              ),
            ],
            child: !loaded
                ? const AckwrapEmptyState(
                    message: '正在读取 SSH 主机…',
                    loading: true,
                  )
                : data == null
                ? AckwrapNotice(
                    message:
                        '读取 SSH 管理数据失败：${advancedToolError(snapshot.error)}',
                    isError: true,
                  )
                : _hostList(data, editable),
          ),
          if (loaded && data != null)
            AdvancedToolSection(
              title: 'SSH 凭据',
              description: '密码和私钥由后端保存，只显示凭据名称和类型。',
              actions: [
                AckwrapActionButton(
                  label: '新建凭据',
                  icon: Icons.add_rounded,
                  onPressed: editable ? _editCredential : null,
                ),
              ],
              child: _credentialTable(data.credentials, editable),
            ),
        ],
      );
    },
  );

  Widget _hostList(_SshWorkspace data, bool editable) {
    final query = _search.trim().toLowerCase();
    final hosts = data.hosts
        .where(
          (host) => [
            host.name,
            host.group,
            ...host.tags,
          ].any((value) => value.toLowerCase().contains(query)),
        )
        .toList(growable: false);
    return Column(
      spacing: 12,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_busy)
          const LinearProgressIndicator(
            minHeight: 2,
            semanticsLabel: '正在处理 SSH 操作',
          ),
        Wrap(
          spacing: 12,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SizedBox(
              width: 240,
              child: TextFormField(
                initialValue: _search,
                onChanged: (value) => setState(() => _search = value),
                decoration: const InputDecoration(labelText: '按名称、分组或标签搜索'),
              ),
            ),
            AckwrapActionButton(
              label: data.hideAddress ? '显示主机地址' : '隐藏主机地址',
              icon: data.hideAddress
                  ? Icons.visibility_outlined
                  : Icons.visibility_off_outlined,
              onPressed: editable
                  ? () => _changePrivacy(!data.hideAddress)
                  : null,
            ),
          ],
        ),
        if (hosts.isEmpty)
          AckwrapEmptyState(
            icon: Icons.terminal_rounded,
            message: query.isNotEmpty
                ? '没有匹配的 SSH 主机。'
                : data.credentials.isEmpty
                ? '暂无 SSH 主机，请先新建凭据。'
                : '暂无 SSH 主机。',
          )
        else
          AckwrapTable(
            columns: const [
              ('名称 / 分组', 2),
              ('地址', 2),
              ('连接路径', 2),
              ('状态', 2),
              ('操作', 2),
            ],
            rowCount: hosts.length,
            minimumWidth: 770,
            shrinkWrap: true,
            cells: (_, index) {
              final host = hosts[index];
              return [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AckwrapTableText(host.name, strong: true),
                    if (host.group.isNotEmpty) AckwrapTableText(host.group),
                  ],
                ),
                AckwrapTableText(data.hideAddress ? '地址已隐藏' : host.address),
                AckwrapTableText(host.connectionLabel),
                _status(host),
                Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 4,
                  runSpacing: 4,
                  children: _hostActions(host, data.credentials, editable),
                ),
              ];
            },
            compactRow: (_, index) {
              final host = hosts[index];
              return AckwrapTableCard(
                title: host.name,
                trailing: _status(host),
                fields: [
                  if (host.group.isNotEmpty)
                    AckwrapTableField('分组', Text(host.group)),
                  AckwrapTableField(
                    '地址',
                    Text(data.hideAddress ? '地址已隐藏' : host.address),
                  ),
                  AckwrapTableField('连接路径', Text(host.connectionLabel)),
                  AckwrapTableField('凭据', Text(host.credentialName)),
                ],
                actions: _hostActions(host, data.credentials, editable),
              );
            },
          ),
      ],
    );
  }

  Widget _status(SshHost host) => AckwrapStatusPill(
    label: !host.enabled
        ? '已停用'
        : switch (host.status) {
            'available' => '可用 · ${host.latency} ms',
            'unavailable' => '连接失败',
            'host_key_pending' => '待确认指纹',
            _ => '未测试',
          },
    highlight: host.enabled && host.status == 'available',
    isError: host.enabled && host.status == 'unavailable',
  );

  List<Widget> _hostActions(
    SshHost host,
    List<SshCredential> credentials,
    bool editable,
  ) => [
    AckwrapIconAction(
      label: '测试 SSH 连接',
      icon: Icons.network_check_rounded,
      size: AckwrapButtonSize.row,
      onPressed: editable && host.enabled ? () => _testHost(host) : null,
    ),
    if (host.keyTrusted)
      AckwrapIconAction(
        label: '查看主机指纹',
        icon: Icons.fingerprint_rounded,
        size: AckwrapButtonSize.row,
        onPressed: editable ? () => _showHostKey(host) : null,
      ),
    AckwrapIconAction(
      label: '编辑 SSH 主机',
      icon: Icons.edit_outlined,
      size: AckwrapButtonSize.row,
      onPressed: editable ? () => _editHost(credentials, host) : null,
    ),
    AckwrapIconAction(
      label: '删除 SSH 主机',
      icon: Icons.delete_outline,
      size: AckwrapButtonSize.row,
      variant: AckwrapButtonVariant.danger,
      onPressed: editable
          ? () => _remove(
              title: 'SSH 主机',
              message: '确定删除「${host.name}」？已保存的凭据不会随主机删除。',
              action: () => widget.api.removeHost(host.id),
            )
          : null,
    ),
  ];

  Widget _credentialTable(List<SshCredential> items, bool editable) {
    if (items.isEmpty) {
      return const AckwrapEmptyState(
        icon: Icons.key_outlined,
        message: '暂无 SSH 凭据。',
      );
    }
    List<Widget> actions(SshCredential item) => [
      AckwrapIconAction(
        label: '编辑凭据',
        icon: Icons.edit_outlined,
        size: AckwrapButtonSize.row,
        onPressed: editable ? () => _editCredential(item) : null,
      ),
      AckwrapIconAction(
        label: '删除凭据',
        icon: Icons.delete_outline,
        size: AckwrapButtonSize.row,
        variant: AckwrapButtonVariant.danger,
        onPressed: editable
            ? () => _remove(
                title: 'SSH 凭据',
                message: '确定删除「${item.name}」？仍被主机引用的凭据无法删除。',
                action: () => widget.api.removeCredential(item.id),
              )
            : null,
      ),
    ];
    return AckwrapTable(
      columns: const [('名称', 3), ('类型', 1), ('公钥指纹', 4), ('操作', 1)],
      rowCount: items.length,
      minimumWidth: 675,
      shrinkWrap: true,
      cells: (_, index) {
        final item = items[index];
        return [
          AckwrapTableText(item.name, strong: true),
          AckwrapTableText(item.authType.label),
          AckwrapTableText(item.fingerprint ?? '—'),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 4,
            runSpacing: 4,
            children: actions(item),
          ),
        ];
      },
      compactRow: (_, index) {
        final item = items[index];
        return AckwrapTableCard(
          title: item.name,
          trailing: Text(item.authType.label),
          fields: [
            if (item.fingerprint case final fingerprint?)
              AckwrapTableField('公钥指纹', Text(fingerprint)),
          ],
          actions: actions(item),
        );
      },
    );
  }
}
