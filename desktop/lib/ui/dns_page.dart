import 'dart:async';

import 'package:flutter/material.dart';

import '../dns_api.dart';
import 'shared.dart';

part 'dns_dialogs.dart';
part 'dns_sections.dart';

class DnsPage extends StatefulWidget {
  const DnsPage({super.key, required this.api, this.refreshRevision = 0});

  final DnsApi api;
  final int refreshRevision;

  @override
  State<DnsPage> createState() => _DnsPageState();
}

enum _DnsSection {
  servers('DNS 服务器', Icons.dns_outlined),
  hosts('Hosts 静态映射', Icons.list_alt_outlined),
  rules('DNS 规则', Icons.rule_outlined),
  global('全局设置', Icons.tune_rounded);

  const _DnsSection(this.title, this.icon);

  final String title;
  final IconData icon;
}

typedef _DnsCommit = Future<void> Function(Future<void> Function(DnsApi) write);

const _writeNotice = '写入后，本机 Ackwrap 可能自动协调核心配置。保存成功不代表运行核心已应用。';

class _DnsPageState extends State<DnsPage> {
  _DnsSection _section = _DnsSection.servers;
  List<DnsServer>? _servers;
  List<DnsHost>? _hosts;
  List<DnsRule>? _rules;
  DnsGlobalSettings? _global;
  bool _reading = false;
  bool _dialogOpen = false;
  int _readRevision = 0;
  String? _notice;

  bool get _canWrite => !_reading && !_dialogOpen;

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
      _servers = null;
      _hosts = null;
      _rules = null;
      _global = null;
      _notice = null;
    }
    if (changedApi || widget.refreshRevision != oldWidget.refreshRevision) {
      _refresh();
    }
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
    if (!_canWrite) return;
    final api = widget.api;
    final revision = _readRevision;
    setState(() {
      _dialogOpen = true;
      _notice = null;
    });
    final changed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => dialog((write) async {
        if (!mounted ||
            !identical(api, widget.api) ||
            revision != _readRevision) {
          throw const DnsException('当前连接或数据已刷新，请关闭对话框后重新操作。');
        }
        await write(api);
      }),
    );
    if (!mounted) return;
    setState(() => _dialogOpen = false);
    if (changed == true && identical(api, widget.api)) {
      setState(() => _notice = success);
      // The first usable server may also create a default real-IP rule.
      _refresh();
    }
  }

  void _editServer([DnsServer? server, String? protectedBy]) => _openDialog(
    (commit) => _ServerEditor(
      existing: server,
      protectedBy: protectedBy,
      commit: commit,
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
    (commit) => _DomainRuleEditor(
      existing: rule,
      availableServers: servers,
      newPriority: (_rules?.lastOrNull?.priority ?? -1) + 1,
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

  void _editGlobal(DnsGlobalSettings settings, List<DnsServer> servers) =>
      _openDialog(
        (commit) =>
            _GlobalEditor(settings: settings, servers: servers, commit: commit),
        success: 'DNS 全局设置已保存。',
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

  Widget _unavailable(_DnsSection section) => _reading
      ? PagePlaceholder(message: '正在读取${section.title}…', loading: true)
      : PagePlaceholder(
          message: '无法读取${section.title}，请检查本机连接或刷新重试。',
          icon: Icons.error_outline,
        );

  Widget _content() {
    return switch (_section) {
      _DnsSection.servers => switch (_servers) {
        final servers? => _ServerList(
          servers: servers,
          settings: _global,
          references: _serverReferences(servers),
          onAdd: _canWrite ? _editServer : null,
          onEdit: _canWrite ? _editServer : null,
          onDelete: _canWrite ? _deleteServer : null,
        ),
        null => _unavailable(_section),
      },
      _DnsSection.hosts => switch (_hosts) {
        final hosts? => _HostList(
          hosts: hosts,
          onAdd: _canWrite ? _editHost : null,
          onEdit: _canWrite ? _editHost : null,
          onDelete: _canWrite ? _deleteHost : null,
        ),
        null => _unavailable(_section),
      },
      _DnsSection.rules => switch (_rules) {
        final rules? => _RuleList(
          rules: rules,
          servers: _servers,
          settings: _global,
          onEdit: _canWrite ? _editRule : null,
          onDelete: _canWrite ? _deleteRule : null,
        ),
        null => _unavailable(_section),
      },
      _DnsSection.global => switch (_global) {
        final settings? => _GlobalPanel(
          settings: settings,
          onEdit: _canWrite && _servers != null
              ? () => _editGlobal(settings, _servers!)
              : null,
        ),
        null => _unavailable(_section),
      },
    };
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final section in _DnsSection.values)
                ChoiceChip(
                  key: ValueKey('dns-tab-${section.name}'),
                  label: Text(section.title),
                  selected: _section == section,
                  onSelected: (_) => setState(() => _section = section),
                  showCheckmark: false,
                  visualDensity: VisualDensity.compact,
                ),
              IconButton(
                tooltip: '刷新 DNS',
                onPressed: _canWrite ? _refresh : null,
                icon: const Icon(Icons.refresh, size: 20),
              ),
            ],
          ),
          if (_notice case final notice?) ...[
            const SizedBox(height: 6),
            InlineNotice(
              message: notice,
              onDismiss: () => setState(() => _notice = null),
            ),
          ],
          const SizedBox(height: 8),
          if (_reading && _servers != null)
            const LinearProgressIndicator(
              minHeight: 2,
              semanticsLabel: '正在刷新 DNS',
            ),
          Expanded(
            child: Card(
              margin: EdgeInsets.zero,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: _content(),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
