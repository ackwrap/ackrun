import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';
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
import '../l10n/desktop_language.dart';

part 'ssh_host_forms.dart';
part 'ssh_host_tables.dart';
part 'ssh_host_transfer.dart';

enum _SshTab {
  hosts(Icons.computer_rounded),
  credentials(Icons.key_outlined),
  mcp(Icons.cable_rounded);

  const _SshTab(this.icon);

  final IconData icon;

  String get label => switch (this) {
    hosts => strings.host2,
    credentials => strings.credentials,
    mcp => strings.mcpConfiguration,
  };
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
    if (hosts.any((host) => host.addressHidden != hideAddress)) {
      throw ApiException(strings.addressHidingSettingsHaveChangedRefresh);
    }
    return (
      hideAddress: hideAddress,
      // Keep a page-owned list so a test can replace a row without reloading.
      hosts: hosts.toList(growable: false),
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
      _feedback(host == null ? strings.sshHostCreated : strings.sshHostUpdated);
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
      _feedback(
        credential == null
            ? strings.sshCreated
            : strings.sshSupportingDocumentUpdated,
      );
    }
    return result;
  }

  Future<void> _revealCredentialPassword(SshCredential credential) async {
    await _dialogs.show<void>(
      context,
      (_) =>
          _SshCredentialPasswordDialog(api: widget.api, credential: credential),
    );
  }

  Future<void> _transfer([List<SshHost> hosts = const []]) async {
    if (hosts.length > maxSshShareHosts) {
      _feedback(
        strings.maximumOfSshHostsSharedOn(maxSshShareHosts.toString()),
        error: true,
      );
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
      strings.importedSshHostsTestConnectionAnd(
        result.hostCount.toString(),
        (direct == 0
                ? ''
                : strings.ofTheseHaveBeenConvertedTo(direct.toString()))
            .toString(),
      ),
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
        title: strings.delete3(title.toString()),
        label: strings.delete,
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
      _feedback(strings.deleted(title.toString()));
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
      if (saved != hide) {
        throw ApiException(strings.backendDoesNotConfirmAddressHidden);
      }
      if (mounted) {
        _feedback(
          hide
              ? strings.sshHostAddressHidden
              : strings.sshHostAddressHasBeenShown,
        );
      }
    } catch (error) {
      if (mounted) {
        _feedback(
          strings.saveFailed((advancedToolError(error)).toString()),
          error: true,
        );
      }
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
    final workspace = _workspace;
    setState(() => _busy = true);
    try {
      final success = await _runHostTest(host);
      if (!mounted || workspace != _workspace) return;
      final updated = await widget.api.getHost(host.id);
      final data = await workspace;
      if (!mounted || workspace != _workspace) return;
      if (updated.addressHidden != data.hideAddress) {
        _reload();
        return;
      }
      final index = data.hosts.indexOf(host);
      if (index < 0) return;
      data.hosts[index] = updated;
      if (success != null) _feedback(success);
    } catch (error) {
      if (mounted && workspace == _workspace) {
        _feedback(
          strings.failedToReadSshList(advancedToolError(error)),
          error: true,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<String?> _runHostTest(SshHost host) async {
    try {
      final latency = await widget.api.testHost(host.id);
      return strings.sshSuccessfullyConnectedTimedMs(latency.toString());
    } on SshHostKeyChallenge catch (challenge) {
      if (!mounted) return null;
      final trusted = await _dialogs.show<bool>(
        context,
        (_) => SshTrustDialog(
          hostName: host.name,
          challenge: challenge,
          active: _active,
          submit: () => widget.api.trustHostKey(host.id, challenge),
        ),
      );
      if (trusted != true) return null;
      return challenge.rotate
          ? strings.hostFingerprintsHaveBeenRotatedRetest
          : strings.hostPrintsTrustedRetestThem;
    } catch (error) {
      if (mounted) {
        _feedback(
          strings.sshTestFailed((advancedToolError(error)).toString()),
          error: true,
        );
      }
      return null;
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
        _feedback(strings.hostFingerprintTrustRemoved);
      }
    } catch (error) {
      if (mounted) {
        _feedback(
          strings.failedToReadHostFingerprint(
            (advancedToolError(error)).toString(),
          ),
          error: true,
        );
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
        // Desktop Escape belongs to the PTY; Android system back closes quick Shell.
        canPop: SystemVpnScope.maybeOf(context) != null,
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
      message: strings.testSshConnection,
      child: AckwrapActionButton(
        label: strings.test,
        icon: Icons.play_arrow_rounded,
        size: AckwrapButtonSize.row,
        onPressed: editable && host.enabled ? () => _testHost(host) : null,
      ),
    ),
    AckwrapActionButton(
      label: strings.shell,
      icon: Icons.terminal_rounded,
      size: AckwrapButtonSize.row,
      variant: AckwrapButtonVariant.primary,
      onPressed: editable && host.enabled && widget.sessions != null
          ? () => _openShell(host)
          : null,
    ),
    AckwrapActionButton(
      label: strings.workbench,
      icon: Icons.space_dashboard_outlined,
      size: AckwrapButtonSize.row,
      onPressed: editable && host.enabled && widget.openWorkbench != null
          ? () => _openWorkbench(host)
          : null,
    ),
    AckwrapIconAction(
      label: strings.editSshHost,
      icon: Icons.edit_outlined,
      size: AckwrapButtonSize.row,
      onPressed: editable ? () => _editHost(credentials, host) : null,
    ),
    AckwrapIconAction(
      label: strings.encryptedSharingHost,
      icon: Icons.share_outlined,
      size: AckwrapButtonSize.row,
      onPressed: editable ? () => _transfer([host]) : null,
    ),
    AckwrapIconAction(
      label: strings.removeSshHost,
      icon: Icons.delete_outline,
      size: AckwrapButtonSize.row,
      variant: AckwrapButtonVariant.danger,
      onPressed: editable
          ? () => _remove(
              title: strings.sshHosts,
              message: strings.determinesToDeleteSavedDocumentsWill(
                host.name.toString(),
              ),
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
      label: strings.editDocuments,
      icon: Icons.edit_outlined,
      size: AckwrapButtonSize.row,
      onPressed: editable ? () => _editCredential(item) : null,
    ),
    AckwrapIconAction(
      label: strings.deleteSupportingEvidence,
      icon: Icons.delete_outline,
      size: AckwrapButtonSize.row,
      variant: AckwrapButtonVariant.danger,
      onPressed: editable
          ? () => _remove(
              title: strings.sshDocuments,
              message: strings.determinesToDeleteDocumentsThatStill(
                item.name.toString(),
              ),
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
            label: strings.refreshList,
            icon: Icons.refresh_rounded,
            size: AckwrapButtonSize.toolbar,
            onPressed: loaded && !_busy ? _reload : null,
          ),
        Semantics(
          toggled: hidden,
          child: AckwrapActionButton(
            label: hidden ? strings.ipHidden : strings.hideIp,
            icon: hidden
                ? Icons.visibility_off_outlined
                : Icons.visibility_outlined,
            size: AckwrapButtonSize.toolbar,
            onPressed: editable ? () => _changePrivacy(!hidden) : null,
          ),
        ),
        if (_tab == _SshTab.hosts) ...[
          AckwrapActionButton(
            label: strings.importHost,
            icon: Icons.file_upload_outlined,
            size: AckwrapButtonSize.toolbar,
            onPressed: editable ? _transfer : null,
          ),
          if (selected.isNotEmpty)
            AckwrapActionButton(
              label: strings.shareSelection(selected.length.toString()),
              icon: Icons.share_outlined,
              size: AckwrapButtonSize.toolbar,
              onPressed: editable ? () => _transfer(selected) : null,
            ),
          AckwrapActionButton(
            label: strings.addHost,
            icon: Icons.add_rounded,
            size: AckwrapButtonSize.toolbar,
            variant: AckwrapButtonVariant.primary,
            onPressed: editable ? () => _createHost(data.credentials) : null,
          ),
        ],
        if (_tab == _SshTab.credentials)
          AckwrapActionButton(
            label: strings.addFile,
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
      return AckwrapEmptyState(message: strings.readingSshList, loading: true);
    }
    if (data == null) {
      return Align(
        alignment: Alignment.topCenter,
        child: AckwrapNotice(
          message: strings.failedToReadSshList(
            (advancedToolError(error)).toString(),
          ),
          isError: true,
          actionLabel: strings.tryAgain,
          onAction: _reload,
        ),
      );
    }
    if (_tab == _SshTab.credentials) {
      return _SshCredentialTable(
        credentials: data.credentials,
        onRevealPassword: _busy ? null : _revealCredentialPassword,
        actions: (item) => _credentialActions(item, !_busy),
      );
    }
    final table = _SshHostTable(
      hosts: hosts,
      emptyMessage: _search.text.trim().isNotEmpty
          ? strings.noMatchToSshHost
          : strings.sshHostsNotAvailableYouCan,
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
              decoration: InputDecoration(
                prefixIcon: Icon(Icons.search_rounded, size: 16),
                hintText: strings.searchByNameGroupOrLabel,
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
    return Padding(
      key: const ValueKey('ssh-hosts-page'),
      padding:
          WorkspacePageInsets.maybeOf(context) ??
          WorkspacePageInsets.forWidth(MediaQuery.sizeOf(context).width),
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
              OverflowBar(
                spacing: 8,
                overflowSpacing: 8,
                alignment: MainAxisAlignment.spaceBetween,
                overflowAlignment: OverflowBarAlignment.end,
                children: [
                  Semantics(
                    container: true,
                    explicitChildNodes: true,
                    label: strings.sshHosts,
                    child: AckwrapTabStrip(
                      selected: _tab.index,
                      children: [
                        for (final tab in _SshTab.values)
                          AckwrapChoice(
                            key: ValueKey('ssh-tab-${tab.name}'),
                            label: tab.label,
                            icon: tab.icon,
                            tab: true,
                            selected: tab == _tab,
                            onPressed: _busy
                                ? null
                                : () => setState(() => _tab = tab),
                          ),
                      ],
                    ),
                  ),
                  _toolbar(data, selected, loaded: loaded),
                ],
              ),
              const SizedBox(height: 24),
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
    );
  }
}
