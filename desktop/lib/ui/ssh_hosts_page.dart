import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ackwrap_api.dart' show ApiException, SshHostKeyChallenge;
import '../desktop_settings_api.dart' show DesktopSettingsApi, McpService;
import '../node_entries_api.dart';
import '../ssh_hosts_api.dart';
import '../ssh_sessions_api.dart';
import 'advanced_tool_widgets.dart';
import 'settings_page.dart' show McpSettingsPane;
import 'source_widgets.dart';
import 'ssh_host_keys.dart';
import 'ssh_session_view.dart';
import 'workspace_page_insets.dart';

part 'ssh_host_forms.dart';
part 'ssh_host_tables.dart';
part 'ssh_host_transfer.dart';

enum _SshTab {
  hosts('主机', Icons.computer_rounded),
  credentials('凭据', Icons.key_outlined),
  mcp('MCP 配置', Icons.cable_rounded);

  const _SshTab(this.label, this.icon);
  final String label;
  final IconData icon;
}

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
    required this.settings,
    required this.endpoint,
    required this.refreshRevision,
    this.sessions,
    this.openWorkbench,
  });

  final SshHostsApi api;
  final NodeEntriesApi entries;
  final DesktopSettingsApi settings;
  final SshSessionsApi? sessions;
  final Future<void> Function(SshHost)? openWorkbench;
  final Uri? endpoint;
  final int refreshRevision;

  @override
  State<SshHostsPage> createState() => _SshHostsPageState();
}

class _SshHostsPageState extends State<SshHostsPage> {
  final _dialogs = SourceDialogScope();
  final _search = TextEditingController();
  final _selectedHosts = <int>{};
  late Future<_SshWorkspace> _workspace = _load();
  _SshTab _tab = _SshTab.hosts;
  bool _busy = false;
  bool _changingPrivacy = false;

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
    _search.dispose();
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

  Future<void> _createHost(List<SshCredential> credentials) async {
    if (credentials.isNotEmpty) return _editHost(credentials);
    final credential = await _editCredential();
    if (mounted && credential != null) await _editHost([credential]);
  }

  Future<SshCredential?> _editCredential([SshCredential? credential]) async {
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
    return result;
  }

  Future<void> _transfer([List<SshHost> hosts = const []]) async {
    if (hosts.length > maxSshShareHosts) {
      _feedback('单次最多分享 $maxSshShareHosts 台 SSH 主机。', error: true);
      return;
    }
    final result = await _dialogs.show<SshHostImportResult>(
      context,
      (_) => _SshHostTransferDialog(
        api: widget.api,
        hosts: hosts,
        active: _active,
        onUncertainImport: _reload,
      ),
    );
    if (!mounted || result == null) return;
    _selectedHosts.clear();
    _reload();
    final direct = result.directCount;
    _feedback(
      '已导入 ${result.hostCount} 台 SSH 主机。'
      '${direct == 0 ? '' : '其中 $direct 台已改为直连。'}请测试连接并核验主机指纹。',
    );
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
        (_) => SshTrustDialog(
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
        (_) => SshSavedKeyDialog(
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

  Future<void> _openShell(SshHost host) async {
    final sessions = widget.sessions;
    if (sessions == null || _busy || _dialogs.isOpen || !host.enabled) return;
    await _dialogs.show<void>(
      context,
      (context) => PopScope<void>(
        canPop: false, // Escape belongs to the PTY.
        child: Dialog(
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 24,
          ),
          clipBehavior: Clip.antiAlias,
          child: SizedBox(
            width: 1024,
            height: 650,
            child: SshSessionView(
              hostId: host.id,
              hostName: host.name,
              hosts: widget.api,
              sessions: sessions,
              onClose: () => Navigator.of(context).pop(),
            ),
          ),
        ),
      ),
    );
    if (mounted) _reload();
  }

  Future<void> _openWorkbench(SshHost host) async {
    final open = widget.openWorkbench;
    if (open == null || _busy || _dialogs.isOpen || !host.enabled) return;
    try {
      await open(host);
    } catch (error) {
      if (mounted) _feedback(advancedToolError(error), error: true);
    }
  }

  List<Widget> _hostActions(
    SshHost host,
    List<SshCredential> credentials,
    bool editable,
  ) => [
    Tooltip(
      message: '测试 SSH 连接',
      child: AckwrapActionButton(
        label: '测试',
        icon: Icons.play_arrow_rounded,
        size: AckwrapButtonSize.row,
        onPressed: editable && host.enabled ? () => _testHost(host) : null,
      ),
    ),
    AckwrapActionButton(
      label: 'Shell',
      icon: Icons.terminal_rounded,
      size: AckwrapButtonSize.row,
      variant: AckwrapButtonVariant.primary,
      onPressed: editable && host.enabled && widget.sessions != null
          ? () => _openShell(host)
          : null,
    ),
    AckwrapActionButton(
      label: '工作台',
      icon: Icons.space_dashboard_outlined,
      size: AckwrapButtonSize.row,
      onPressed: editable && host.enabled && widget.openWorkbench != null
          ? () => _openWorkbench(host)
          : null,
    ),
    AckwrapIconAction(
      label: '编辑 SSH 主机',
      icon: Icons.edit_outlined,
      size: AckwrapButtonSize.row,
      onPressed: editable ? () => _editHost(credentials, host) : null,
    ),
    AckwrapIconAction(
      label: '加密分享主机',
      icon: Icons.share_outlined,
      size: AckwrapButtonSize.row,
      onPressed: editable ? () => _transfer([host]) : null,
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
              action: () async {
                await widget.api.removeHost(host.id);
                _selectedHosts.remove(host.id);
              },
            )
          : null,
    ),
  ];

  List<Widget> _credentialActions(SshCredential item, bool editable) => [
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

  Widget _toolbar(
    _SshWorkspace? data,
    List<SshHost> selected, {
    required bool loaded,
  }) {
    final editable = data != null && loaded && !_busy;
    final hidden = data?.hideAddress == true;
    return Wrap(
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      runSpacing: 8,
      children: [
        if (_tab != _SshTab.mcp)
          AckwrapIconAction(
            label: '刷新列表',
            icon: Icons.refresh_rounded,
            size: AckwrapButtonSize.toolbar,
            onPressed: loaded && !_busy ? _reload : null,
          ),
        Semantics(
          toggled: hidden,
          child: AckwrapActionButton(
            label: hidden ? 'IP 已隐藏' : '隐藏 IP',
            icon: hidden
                ? Icons.visibility_off_outlined
                : Icons.visibility_outlined,
            size: AckwrapButtonSize.toolbar,
            onPressed: editable ? () => _changePrivacy(!hidden) : null,
          ),
        ),
        if (_tab == _SshTab.hosts) ...[
          AckwrapActionButton(
            label: '导入主机',
            icon: Icons.file_upload_outlined,
            size: AckwrapButtonSize.toolbar,
            onPressed: editable ? _transfer : null,
          ),
          if (selected.isNotEmpty)
            AckwrapActionButton(
              label: '分享选中（${selected.length}）',
              icon: Icons.share_outlined,
              size: AckwrapButtonSize.toolbar,
              onPressed: editable ? () => _transfer(selected) : null,
            ),
          AckwrapActionButton(
            label: '新增主机',
            icon: Icons.add_rounded,
            size: AckwrapButtonSize.toolbar,
            variant: AckwrapButtonVariant.primary,
            onPressed: editable ? () => _createHost(data.credentials) : null,
          ),
        ],
        if (_tab == _SshTab.credentials)
          AckwrapActionButton(
            label: '新增凭据',
            icon: Icons.add_rounded,
            size: AckwrapButtonSize.toolbar,
            variant: AckwrapButtonVariant.primary,
            onPressed: editable ? _editCredential : null,
          ),
      ],
    );
  }

  Widget _list(
    _SshWorkspace? data,
    Object? error,
    List<SshHost> hosts,
    bool loaded,
  ) {
    if (!loaded) {
      return const AckwrapEmptyState(message: '正在读取 SSH 列表…', loading: true);
    }
    if (data == null) {
      return Align(
        alignment: Alignment.topCenter,
        child: AckwrapNotice(
          message: '读取 SSH 列表失败：${advancedToolError(error)}',
          isError: true,
          actionLabel: '重试',
          onAction: _reload,
        ),
      );
    }
    if (_tab == _SshTab.credentials) {
      return _SshCredentialTable(
        credentials: data.credentials,
        actions: (item) => _credentialActions(item, !_busy),
      );
    }
    final table = _SshHostTable(
      hosts: hosts,
      emptyMessage: _search.text.trim().isNotEmpty
          ? '没有匹配的 SSH 主机。'
          : '暂无 SSH 主机。新增主机时可以创建登录凭据。',
      hidden: data.hideAddress,
      selected: _selectedHosts,
      onToggle: _busy
          ? null
          : (ids, selected) => setState(() {
              if (selected) {
                _selectedHosts.addAll(ids);
              } else {
                _selectedHosts.removeAll(ids);
              }
            }),
      onShowKey: _busy ? null : _showHostKey,
      actions: (host) => _hostActions(host, data.credentials, !_busy),
    );
    if (data.hosts.isEmpty && _search.text.isEmpty) return table;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: SizedBox(
            width: 216,
            child: TextField(
              key: const ValueKey('ssh-host-search'),
              controller: _search,
              onChanged: (_) => setState(_selectedHosts.clear),
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search_rounded, size: 16),
                hintText: '按名称、分组或标签搜索',
              ),
            ),
          ),
        ),
        Expanded(child: table),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    return Padding(
      key: const ValueKey('ssh-hosts-page'),
      padding:
          WorkspacePageInsets.maybeOf(context) ??
          WorkspacePageInsets.forWidth(MediaQuery.sizeOf(context).width),
      child: DefaultTabController(
        length: _SshTab.values.length,
        child: FutureBuilder(
          future: _workspace,
          builder: (context, snapshot) {
            final data = snapshot.data;
            final loaded =
                !_changingPrivacy &&
                snapshot.connectionState == ConnectionState.done;
            final query = _search.text.trim().toLowerCase();
            final hosts =
                data?.hosts
                    .where(
                      (host) => [
                        host.name,
                        host.group,
                        ...host.tags,
                      ].any((value) => value.toLowerCase().contains(query)),
                    )
                    .toList(growable: false) ??
                const <SshHost>[];
            final selected = hosts
                .where((host) => _selectedHosts.contains(host.id))
                .toList();
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _toolbar(data, selected, loaded: loaded),
                const SizedBox(height: 8),
                ExcludeFocus(
                  excluding: _busy,
                  child: IgnorePointer(
                    ignoring: _busy,
                    child: TabBar(
                      isScrollable: true,
                      tabAlignment: TabAlignment.start,
                      dividerColor: t.line,
                      indicatorColor: t.accent,
                      labelColor: t.accent,
                      unselectedLabelColor: t.secondary,
                      onTap: (index) =>
                          setState(() => _tab = _SshTab.values[index]),
                      tabs: [
                        for (final tab in _SshTab.values)
                          Tab(
                            key: ValueKey('ssh-tab-${tab.name}'),
                            height: t.controlHeight(42),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              spacing: 8,
                              children: [
                                Icon(tab.icon, size: 15),
                                Text(tab.label),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                SizedBox(
                  height: 2,
                  child: _busy
                      ? const LinearProgressIndicator(
                          semanticsLabel: '正在处理 SSH 操作',
                        )
                      : null,
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: _tab == _SshTab.mcp
                      ? SingleChildScrollView(
                          child: McpSettingsPane(
                            key: ValueKey(widget.refreshRevision),
                            api: widget.settings,
                            endpoint: widget.endpoint,
                            service: McpService.ssh,
                          ),
                        )
                      : _list(data, snapshot.error, hosts, loaded),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
