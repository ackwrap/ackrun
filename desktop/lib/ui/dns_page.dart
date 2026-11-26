import 'dart:async';

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';

import '../dns_api.dart';
import '../reorder_ids.dart';
import 'source_widgets.dart';
import 'table_row_reorder.dart';

part 'dns_dialogs.dart';
part 'dns_sections.dart';
part 'dns_settings_cards.dart';

class DnsPage extends StatefulWidget {
  const DnsPage({
    super.key,
    required this.api,
    this.refreshRevision = 0,
    this.onOpenRouting,
  });

  final DnsApi api;
  final int refreshRevision;
  final VoidCallback? onOpenRouting;

  @override
  State<DnsPage> createState() => _DnsPageState();
}

typedef _DnsCommit = Future<void> Function(Future<void> Function(DnsApi) write);

const _writeNotice = '写入后，本机 Ackwrap 可能自动协调核心配置。保存成功不代表运行核心已应用。';

class _DnsPageState extends State<DnsPage> {
  final _scroll = ScrollController();
  final _rulesAnchor = GlobalKey();
  final _dialogs = SourceDialogScope();
  List<DnsServer>? _servers;
  List<DnsHost>? _hosts;
  List<DnsRule>? _rules;
  DnsGlobalSettings? _global;
  bool _reading = false;
  bool _writing = false;
  bool _sorting = false;
  int _readRevision = 0;

  bool get _canWrite => !_reading && !_writing;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void didUpdateWidget(DnsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final changedApi = !identical(widget.api, oldWidget.api);
    if (changedApi) {
      _dialogs.dispose();
      _servers = null;
      _hosts = null;
      _rules = null;
      _global = null;
      _writing = false;
      _sorting = false;
    }
    if (changedApi || widget.refreshRevision != oldWidget.refreshRevision) {
      _refresh();
    }
  }

  @override
  void dispose() {
    _dialogs.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _refresh() {
    final revision = ++_readRevision;
    setState(() => _reading = true);
    unawaited(_load(widget.api, revision));
  }

  Future<void> _load(DnsApi api, int revision) async {
    final (servers, hosts, rules, global) = await (
      _read(api.listServers),
      _read(api.listHosts),
      _read(api.listRules),
      _read(api.getGlobal),
    ).wait;
    if (!mounted || revision != _readRevision) return;
    setState(() {
      _servers = servers;
      _hosts = hosts;
      _rules = rules;
      _global = global;
      _reading = false;
    });
  }

  Future<T?> _read<T>(Future<T> Function() read) async {
    try {
      return await read();
    } catch (_) {
      return null;
    }
  }

  Future<void> _openDialog(
    Widget Function(_DnsCommit) dialog, {
    required String success,
  }) async {
    if (!_canWrite || _dialogs.isOpen) return;
    final api = widget.api;
    final revision = _readRevision;
    final changed = await _dialogs.show<bool>(
      context,
      (_) => dialog((write) async {
        if (!mounted ||
            !identical(api, widget.api) ||
            revision != _readRevision) {
          throw const DnsException('当前连接或数据已刷新，请关闭对话框后重新操作。');
        }
        await write(api);
      }),
      dismissible: true,
    );
    if (changed == true && mounted && identical(api, widget.api)) {
      AckwrapToastHost.show(context, success, kind: AckwrapToastKind.success);
      // The first usable server may also create a default real-IP rule.
      _refresh();
    }
  }

  Future<void> _write(
    Future<void> Function(DnsApi) action,
    String success,
  ) async {
    if (!_canWrite || _dialogs.isOpen) {
      throw const DnsException('请等待当前 DNS 操作完成。');
    }
    final api = widget.api;
    setState(() => _writing = true);
    try {
      await action(api);
      if (!mounted || !identical(api, widget.api)) return;
      AckwrapToastHost.show(context, success, kind: AckwrapToastKind.success);
      _refresh();
    } finally {
      if (mounted && identical(api, widget.api)) {
        setState(() => _writing = false);
      }
    }
  }

  Future<void> _toggle(
    Future<void> Function(DnsApi) action,
    String resource,
    bool enabled,
  ) async {
    try {
      await _write(action, '$resource已${enabled ? '启用' : '停用'}。');
    } catch (error) {
      if (mounted) {
        AckwrapToastHost.show(
          context,
          _dnsWriteError(error),
          kind: AckwrapToastKind.error,
        );
      }
    }
  }

  Future<void> _saveOrder<T>(
    List<T> snapshot,
    List<T> preview,
    Future<List<T>> Function(DnsApi) write,
    ValueChanged<List<T>> apply,
    String resource,
  ) async {
    if (!_canWrite || _dialogs.isOpen) return;
    final api = widget.api;
    final revision = _readRevision;
    setState(() {
      _writing = true;
      _sorting = true;
      apply(preview);
    });
    try {
      final latest = await write(api);
      if (!mounted || !identical(api, widget.api)) return;
      if (revision == _readRevision) {
        setState(() => apply(latest));
      } else {
        _refresh();
      }
      AckwrapToastHost.show(
        context,
        '$resource顺序已保存。',
        kind: AckwrapToastKind.success,
      );
    } catch (error) {
      if (!mounted || !identical(api, widget.api)) return;
      if (revision == _readRevision) setState(() => apply(snapshot));
      AckwrapToastHost.show(
        context,
        _dnsWriteError(error),
        kind: AckwrapToastKind.error,
      );
      _refresh();
    } finally {
      if (mounted && identical(api, widget.api)) {
        setState(() {
          _writing = false;
          _sorting = false;
        });
      }
    }
  }

  Future<void> _reorderServers(List<DnsServer> snapshot, List<int> ids) async {
    if (!identical(_servers, snapshot)) return;
    await _saveOrder(
      snapshot,
      rowsInIdOrder(snapshot, ids, (row) => row.id),
      (api) => api.reorderServers(snapshot, ids),
      (items) => _servers = items,
      'DNS 服务器',
    );
  }

  Future<void> _moveRule(List<DnsRule> snapshot, int id, int delta) async {
    final servers = _servers;
    if (!_canWrite || !identical(_rules, snapshot) || servers == null) return;
    final fakeTags = dnsFakeIpTags(servers);
    final visible = [
      for (final row in snapshot)
        if (!row.hasLegacyOutbound) row,
    ];
    final index = visible.indexWhere((row) => row.id == id),
        target = index + delta;
    if (index < 0 || target < 0 || target >= visible.length) return;
    final moving = visible[index], neighbor = visible[target];
    if (fakeTags.contains(moving.server) ||
        fakeTags.contains(neighbor.server)) {
      return;
    }
    final reordered = [
      for (final row in snapshot)
        if (row.id == moving.id)
          neighbor.id
        else if (row.id == neighbor.id)
          moving.id
        else
          row.id,
    ];
    await _saveOrder(
      snapshot,
      rowsInIdOrder(snapshot, reordered, (row) => row.id),
      (api) => api.reorderRules(snapshot, reordered),
      (items) => _rules = items,
      'DNS 规则',
    );
  }

  void _editServer({
    DnsServer? server,
    String? protectedBy,
    _DnsPreset? preset,
  }) => _openDialog(
    (commit) => _ServerEditor(
      existing: server,
      protectedBy: protectedBy,
      commit: commit,
      loadDetours: widget.api.listDetours,
      preset: preset,
    ),
    success: server == null ? 'DNS 服务器已添加。' : 'DNS 服务器已更新。',
  );

  void _deleteServer(DnsServer server) => _openDialog(
    (commit) => _DnsDeleteDialog(
      title: '删除 DNS 服务器',
      target: _label(server.tag),
      onConfirm: () => commit((api) => api.deleteServer(server)),
    ),
    success: 'DNS 服务器已删除。',
  );

  void _editHost([DnsHost? host]) => _openDialog(
    (commit) => _HostEditor(existing: host, commit: commit),
    success: host == null ? 'Hosts 映射已添加。' : 'Hosts 映射已更新。',
  );

  void _deleteHost(DnsHost host) => _openDialog(
    (commit) => _DnsDeleteDialog(
      title: '删除 Hosts 映射',
      target: host.domain,
      onConfirm: () => commit((api) => api.deleteHost(host)),
    ),
    success: 'Hosts 映射已删除。',
  );

  void _editRule(List<DnsServer> servers, [DnsRule? rule]) => _openDialog(
    (commit) => _DnsRuleEditor(
      existing: rule,
      availableServers: servers,
      newPriority:
          (_rules ?? const <DnsRule>[]).fold(
            -1,
            (highest, rule) =>
                rule.priority > highest ? rule.priority : highest,
          ) +
          1,
      commit: commit,
    ),
    success: rule == null ? 'DNS 规则已添加。' : 'DNS 规则已更新。',
  );

  void _deleteRule(DnsRule rule) => _openDialog(
    (commit) => _DnsDeleteDialog(
      title: '删除 DNS 规则',
      target: '规则 #${rule.id}',
      onConfirm: () => commit((api) => api.deleteRule(rule)),
    ),
    success: 'DNS 规则已删除。',
  );

  Map<String, String>? _serverReferences(List<DnsServer> servers) {
    final global = _global;
    final rules = _rules;
    if (global == null || rules == null) return null;
    return {
      for (final server in servers)
        if (server.addressResolver.isNotEmpty &&
            server.addressResolver != server.tag)
          server.addressResolver: '用作其他 DNS 服务器的地址解析器',
      for (final rule in rules)
        if (!rule.hasLegacyOutbound) rule.server: '被 DNS 规则引用',
      if (global.finalServer.isNotEmpty) global.finalServer: '用作默认服务器',
      if (global.proxyFinalServer.isNotEmpty)
        global.proxyFinalServer: '用作代理 DNS Final',
    };
  }

  Widget _unavailable(String title) => _DnsCard(
    child: _reading
        ? AckwrapEmptyState(message: '正在读取$title…', loading: true)
        : AckwrapNotice(
            message: '无法读取$title，请检查本机连接或刷新重试。',
            isError: true,
            actionLabel: '重试',
            onAction: _refresh,
          ),
  );

  void _showRules() {
    final anchor = _rulesAnchor.currentContext;
    if (anchor != null) {
      unawaited(
        Scrollable.ensureVisible(
          anchor,
          duration: const Duration(milliseconds: 180),
        ),
      );
    }
  }

  Future<void> _showExceptions() async {
    if (_dialogs.isOpen) return;
    final rules = _rules, servers = _servers;
    if (rules == null || servers == null) return;
    final goToRules = await _dialogs.show<bool>(
      context,
      (_) => _DnsExceptions(rules: rules, servers: servers),
      dismissible: true,
    );
    if (mounted && goToRules == true) _showRules();
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final narrow = width < 640;
    final inset = width >= 1024 ? 28.0 : (narrow ? 16.0 : 24.0);
    final settings = _global,
        servers = _servers,
        hosts = _hosts,
        rules = _rules;
    final t = AckwrapTokens.of(context);
    final text = Theme.of(context).textTheme;
    return AckwrapScrollbar(
      controller: _scroll,
      child: SingleChildScrollView(
        key: const ValueKey('dns-scroll'),
        controller: _scroll,
        primary: false,
        padding: EdgeInsets.fromLTRB(inset, narrow ? 16 : 20, inset + 15, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 16,
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text(
                        'DNS 管理',
                        style: text.headlineSmall?.copyWith(
                          fontSize: narrow ? 23 : 26,
                        ),
                      ),
                    ),
                  ),
                  AckwrapIconAction(
                    label: '刷新 DNS',
                    icon: Icons.refresh,
                    variant: AckwrapButtonVariant.ghost,
                    onPressed: _canWrite ? _refresh : null,
                  ),
                ],
              ),
            ),
            _DnsPageDescription(onOpenRouting: widget.onOpenRouting),
            if (settings != null && servers != null)
              _DnsSettingsCards(
                settings: settings,
                servers: servers,
                rules: rules,
                busy: !_canWrite,
                onSave: _write,
                onExceptions: rules == null ? null : _showExceptions,
              )
            else
              _unavailable('DNS 全局设置'),
            if (servers != null)
              _ServerList(
                servers: servers,
                settings: settings,
                references: _serverReferences(servers),
                onAdd: _canWrite
                    ? (preset) => _editServer(preset: preset)
                    : null,
                onEdit: _canWrite
                    ? (server, ref) =>
                          _editServer(server: server, protectedBy: ref)
                    : null,
                onDelete: _canWrite ? _deleteServer : null,
                onReorder: _canWrite && widget.api.canReorder
                    ? (ids) => _reorderServers(servers, ids)
                    : null,
                onToggle: _canWrite
                    ? (server) => _toggle(
                        (api) => api.saveServer(
                          existing: server,
                          tag: server.tag,
                          type: server.type,
                          enabled: !server.enabled,
                          detour: server.detour,
                        ),
                        'DNS 服务器',
                        !server.enabled,
                      )
                    : null,
              )
            else
              _unavailable('DNS 服务器'),
            if (hosts != null)
              _HostList(
                hosts: hosts,
                onAdd: _canWrite ? _editHost : null,
                onEdit: _canWrite ? _editHost : null,
                onDelete: _canWrite ? _deleteHost : null,
                onToggle: _canWrite
                    ? (host) => _toggle(
                        (api) => api.saveHost(
                          existing: host,
                          domain: host.domain,
                          addresses: host.addresses,
                          enabled: !host.enabled,
                          comment: host.comment,
                        ),
                        'Hosts 映射',
                        !host.enabled,
                      )
                    : null,
              )
            else
              _unavailable('Hosts 静态映射'),
            KeyedSubtree(
              key: _rulesAnchor,
              child: rules == null
                  ? _unavailable('DNS 规则')
                  : _RuleList(
                      rules: rules,
                      servers: servers,
                      settings: settings,
                      onEdit: _canWrite ? _editRule : null,
                      onDelete: _canWrite ? _deleteRule : null,
                      onMove:
                          _canWrite && widget.api.canReorder && servers != null
                          ? (id, delta) => _moveRule(rules, id, delta)
                          : null,
                      onToggle: _canWrite
                          ? (rule, server) => _toggle(
                              (api) => api.setRuleEnabled(
                                rule,
                                server,
                                !rule.enabled,
                              ),
                              'DNS 规则',
                              !rule.enabled,
                            )
                          : null,
                    ),
            ),
            if ((_reading || _sorting) && servers != null)
              LinearProgressIndicator(
                minHeight: 2,
                color: t.accent,
                semanticsLabel: _sorting ? '正在保存 DNS 排序' : '正在刷新 DNS',
              ),
          ],
        ),
      ),
    );
  }
}

String _dnsWriteError(Object error) =>
    error is DnsException ? error.message : '未确认 DNS 写入结果，请检查配置后刷新。';
