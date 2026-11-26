import 'dart:async';

import 'package:flutter/material.dart';

import '../management_api.dart';
import 'shared.dart';
import 'source_import_dialog.dart';
import 'source_widgets.dart';

class SourceNodes extends StatefulWidget {
  const SourceNodes({
    super.key,
    required this.api,
    required this.active,
    required this.refreshRevision,
  });

  final LibraryApi api;
  final bool active;
  final int refreshRevision;

  @override
  State<SourceNodes> createState() => _SourceNodesState();
}

class _SourceNodesState extends State<SourceNodes> {
  static const _pageSize = 50;
  static const _probeLabel = 'TCP 探测（仅检查端口可达，不经代理）';
  final _search = TextEditingController();
  final _dialogs = SourceDialogScope();

  int _readVersion = 0;
  String _keyword = '';
  int _offset = 0;
  DesktopNodePage? _page;
  bool _loading = true;
  bool _readFailed = false;
  String? _action;
  SourceNotice? _notice;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(SourceNodes oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active &&
        (!oldWidget.active ||
            oldWidget.refreshRevision != widget.refreshRevision)) {
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    _search.dispose();
    _dialogs.dispose();
    super.dispose();
  }

  Future<void> _load({String? keyword, int? offset}) async {
    final version = ++_readVersion;
    final query = keyword ?? _keyword;
    var start = offset ?? _offset;
    setState(() {
      if (query != _keyword || start != _offset) _page = null;
      _keyword = query;
      _offset = start;
      _loading = true;
      _readFailed = false;
    });
    try {
      while (true) {
        final page = await widget.api.listNodes(
          keyword: query,
          offset: start,
          limit: _pageSize,
        );
        if (!mounted || version != _readVersion) return;
        if (start > 0 && start >= page.total) {
          // A refresh can shrink the result set while on a later page.
          start = page.total == 0
              ? 0
              : ((page.total - 1) ~/ _pageSize) * _pageSize;
          continue;
        }
        setState(() {
          _page = page;
          _offset = start;
          _loading = false;
        });
        return;
      }
    } catch (_) {
      if (!mounted || version != _readVersion) return;
      setState(() {
        _loading = false;
        _readFailed = true;
      });
    }
  }

  void _submitSearch() {
    final query = _search.text.trim();
    if (query == _keyword && _offset == 0 && !_readFailed) return;
    unawaited(_load(keyword: query, offset: 0));
  }

  bool get _canOpenImport =>
      widget.active && _action == null && !_dialogs.isOpen;

  bool get _canChange => _canOpenImport && !_loading && !_readFailed;

  Future<void> _change(
    DesktopNode node, {
    required String working,
    required String failure,
    required Future<SourceNotice> Function() request,
  }) async {
    if (!_canChange || !(_page?.items.contains(node) ?? false)) return;
    setState(() {
      _action = working;
      _notice = null;
    });
    try {
      final notice = await request();
      if (!mounted) return;
      setState(() => _notice = notice);
      if (widget.active) await _load();
    } catch (_) {
      if (mounted) setState(() => _notice = (message: failure, isError: true));
    } finally {
      if (mounted) setState(() => _action = null);
    }
  }

  Future<void> _setEnabled(DesktopNode node) => _change(
    node,
    working: '正在更新启用状态…',
    failure: '无法更新节点启用状态。',
    request: () async {
      await widget.api.setNodeEnabled(node.uid, !node.enabled);
      return (message: node.enabled ? '节点已停用。' : '节点已启用。', isError: false);
    },
  );

  Future<void> _setPreferred(DesktopNode node) => _change(
    node,
    working: '正在更新节点优先状态…',
    failure: '无法更新节点优先状态。',
    request: () async {
      await widget.api.setNodePreferred(node.uid, !node.preferred);
      return (
        message: node.preferred ? '已取消节点优先。' : '已将节点设为优先。',
        isError: false,
      );
    },
  );

  Future<void> _probe(DesktopNode node) => _change(
    node,
    working: '正在进行 TCP 探测…',
    failure: '无法执行 TCP 探测。',
    request: () async {
      final latency = await widget.api.testNode(node.uid);
      return latency == null
          ? (message: 'TCP 探测未获得可达结果；这不是代理测速。', isError: true)
          : (message: 'TCP 端口可达：$latency ms（非代理测速）。', isError: false);
    },
  );

  Future<void> _openImport() async {
    if (!_canOpenImport) return;
    final count = await _dialogs.show<int>(
      context,
      (context) => SourceImportDialog(
        api: widget.api,
        canUse: () => mounted && widget.active,
      ),
    );
    if (!mounted || count == null) return;
    setState(() {
      _notice = (message: '已导入 $count 个节点到手动节点库。', isError: false);
    });
    if (widget.active) await _load();
  }

  Widget _buildToolbar() {
    final search = TextField(
      key: const ValueKey('node-search'),
      controller: _search,
      onSubmitted: (_) => _submitSearch(),
      textInputAction: TextInputAction.search,
      decoration: InputDecoration(
        hintText: '搜索节点',
        isDense: true,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
        suffixIcon: ValueListenableBuilder(
          valueListenable: _search,
          builder: (context, value, child) => Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (value.text.isNotEmpty)
                SourceIconButton(
                  label: '清除搜索',
                  icon: Icons.close,
                  onPressed: () {
                    _search.clear();
                    _submitSearch();
                  },
                ),
              child!,
            ],
          ),
          child: SourceIconButton(
            label: '提交搜索',
            icon: Icons.search,
            onPressed: _submitSearch,
          ),
        ),
      ),
    );
    final tools = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SourceIconButton(
          label: '刷新节点',
          icon: Icons.refresh,
          onPressed: _loading ? null : _load,
        ),
        const SizedBox(width: 4),
        FilledButton.icon(
          onPressed: _canOpenImport ? _openImport : null,
          icon: const Icon(Icons.download_outlined, size: 17),
          label: const Text('导入节点'),
        ),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) => constraints.maxWidth < 400
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                search,
                Align(alignment: Alignment.centerRight, child: tools),
              ],
            )
          : Row(
              children: [
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 380),
                      child: search,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                tools,
              ],
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final page = _page;
    final hasItems = page != null && page.items.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildToolbar(),
        Padding(
          padding: const EdgeInsets.fromLTRB(2, 6, 2, 8),
          child: Text(
            _action ?? 'TCP 探测只检查端口是否可达，不经代理。',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        if (_notice case final notice?)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: InlineNotice(
              message: notice.message,
              isError: notice.isError,
              onDismiss: () => setState(() => _notice = null),
            ),
          ),
        Expanded(
          child: SourceListPanel(
            resource: '节点',
            emptyMessage: _keyword.isEmpty ? '还没有节点。可导入节点或同步订阅。' : '未找到匹配的节点。',
            emptyIcon: _keyword.isEmpty ? Icons.hub_outlined : Icons.search_off,
            loading: _loading,
            readFailed: _readFailed,
            onRetry: _load,
            list: hasItems ? _buildList(page) : null,
            footer: hasItems ? _buildPagination(page.total) : null,
          ),
        ),
      ],
    );
  }

  Widget _buildList(DesktopNodePage page) {
    return ListView.separated(
      key: ValueKey((_keyword, _offset)),
      itemCount: page.items.length,
      separatorBuilder: (context, index) => const Divider(height: 1),
      itemBuilder: (context, index) {
        final node = page.items[index];
        return _NodeRow(
          // The same UID can occur in multiple subscriptions.
          key: ValueKey('node-${node.uid}-$index'),
          node: node,
          onEnabled: _canChange ? (_) => _setEnabled(node) : null,
          onPreferred: _canChange ? () => _setPreferred(node) : null,
          onProbe: _canChange ? () => _probe(node) : null,
        );
      },
    );
  }

  Widget _buildPagination(int total) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      child: Row(
        children: [
          Expanded(
            child: Text(
              '第 ${_offset ~/ _pageSize + 1} 页 · 共 $total 个节点',
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          SourceIconButton(
            label: '上一页',
            icon: Icons.chevron_left,
            onPressed: _loading || _readFailed || _offset == 0
                ? null
                : () => _load(offset: _offset - _pageSize),
          ),
          SourceIconButton(
            label: '下一页',
            icon: Icons.chevron_right,
            onPressed: _loading || _readFailed || _offset + _pageSize >= total
                ? null
                : () => _load(offset: _offset + _pageSize),
          ),
        ],
      ),
    );
  }
}

class _NodeRow extends StatelessWidget {
  const _NodeRow({
    super.key,
    required this.node,
    this.onEnabled,
    this.onPreferred,
    this.onProbe,
  });

  final DesktopNode node;
  final ValueChanged<bool>? onEnabled;
  final VoidCallback? onPreferred;
  final VoidCallback? onProbe;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final protocol = sourceLabel(node.protocol.toUpperCase(), '未知协议');
    final source = sourceLabel(node.source, '未知来源');
    final latency = node.latencyMs;
    return SourceRow(
      title: sourceLabel(node.name, '未命名节点'),
      subtitle: '$protocol · $source',
      icon: Icons.hub_outlined,
      accent: node.preferred,
      status: StatusPill(
        label: latency == null ? '延迟 —' : '$latency ms',
        icon: Icons.timer_outlined,
      ),
      actions: [
        SourceIconButton(
          label: _SourceNodesState._probeLabel,
          icon: Icons.bolt_outlined,
          onPressed: onProbe,
        ),
        SourceIconButton(
          label: node.preferred ? '取消优先' : '设为优先',
          icon: node.preferred ? Icons.star : Icons.star_border,
          onPressed: onPreferred,
          color: node.preferred ? colors.onSecondaryContainer : null,
        ),
        Tooltip(
          message: node.enabled ? '停用节点' : '启用节点',
          child: Switch(
            value: node.enabled,
            onChanged: onEnabled,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
        ),
      ],
    );
  }
}
