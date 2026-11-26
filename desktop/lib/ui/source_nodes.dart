import 'dart:async';

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';

import '../library_options_api.dart';
import '../management_api.dart';
import 'source_node_filters.dart';
import 'source_widgets.dart';

class SourceNodes extends StatefulWidget {
  const SourceNodes({
    super.key,
    required this.api,
    required this.active,
    required this.refreshRevision,
    this.optionsApi,
    this.initialSubscriptionId,
  });

  final LibraryApi api;
  final LibraryOptionsApi? optionsApi;
  final bool active;
  final int refreshRevision;
  final int? initialSubscriptionId;

  @override
  State<SourceNodes> createState() => _SourceNodesState();
}

class _SourceNodesState extends State<SourceNodes> {
  static const _probeLabel = 'TCP 探测（仅检查端口可达，不经代理）';
  final _search = TextEditingController();
  final _filters = <SourceNodeFilter, String>{};

  int _readVersion = 0;
  int _listRevision = 0;
  int _facetReadVersion = 0;
  String _keyword = '';
  int _offset = 0;
  int _pageSize = 50;
  DesktopNodePage? _page;
  LibraryNodeFacets? _facets;
  bool _loading = true;
  bool _readFailed = false;
  bool _facetsFailed = false;
  String? _action;

  @override
  void initState() {
    super.initState();
    if (widget.initialSubscriptionId case final id?) {
      _filters[SourceNodeFilter.subscription] = '$id';
    }
    if (widget.active) unawaited(_refresh());
  }

  @override
  void didUpdateWidget(SourceNodes oldWidget) {
    super.didUpdateWidget(oldWidget);
    final apiChanged = oldWidget.optionsApi != widget.optionsApi;
    if (apiChanged) {
      _readVersion++;
      _facetReadVersion++;
      _filters.clear();
      _facets = null;
      _facetsFailed = false;
      _page = null;
    }
    if (widget.active &&
        (!oldWidget.active ||
            oldWidget.refreshRevision != widget.refreshRevision ||
            apiChanged)) {
      unawaited(_refresh());
    }
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    await Future.wait([_load(), _loadFacets()]);
  }

  Future<void> _loadFacets() async {
    final api = widget.optionsApi;
    if (api == null) return;
    final version = ++_facetReadVersion;
    if (_facetsFailed) setState(() => _facetsFailed = false);
    try {
      final facets = await api.getNodeFacets();
      if (mounted && version == _facetReadVersion && api == widget.optionsApi) {
        setState(() => _facets = facets);
      }
    } catch (_) {
      if (mounted && version == _facetReadVersion && api == widget.optionsApi) {
        setState(() => _facetsFailed = true);
      }
    }
  }

  Future<void> _load({
    String? keyword,
    int? offset,
    int? pageSize,
    (SourceNodeFilter, String)? filter,
  }) async {
    final version = ++_readVersion;
    final query = keyword ?? _keyword;
    final limit = pageSize ?? _pageSize;
    var start = offset ?? _offset;
    setState(() {
      if (query != _keyword ||
          start != _offset ||
          limit != _pageSize ||
          filter != null) {
        _page = null;
        _listRevision++;
      }
      if (filter case (final key, final value)) {
        if (value.isEmpty) {
          _filters.remove(key);
        } else {
          _filters[key] = value;
        }
      }
      _keyword = query;
      _offset = start;
      _pageSize = limit;
      _loading = true;
      _readFailed = false;
    });
    final optionsApi = widget.optionsApi;
    final subscription = int.tryParse(
      _filters[SourceNodeFilter.subscription] ?? '',
    );
    final protocol = _filters[SourceNodeFilter.protocol] ?? '';
    final status = LibraryNodeStatus.values
        .asNameMap()[_filters[SourceNodeFilter.status]];
    bool? readBool(SourceNodeFilter key) => switch (_filters[key]) {
      'true' => true,
      'false' => false,
      _ => null,
    };
    final enabled = readBool(SourceNodeFilter.enabled);
    final preferred = readBool(SourceNodeFilter.preferred);
    try {
      while (true) {
        final page =
            await (optionsApi?.listNodes(
                  keyword: query,
                  subscriptionId: subscription,
                  protocol: protocol,
                  status: status,
                  enabled: enabled,
                  preferred: preferred,
                  offset: start,
                  limit: limit,
                ) ??
                widget.api.listNodes(
                  keyword: query,
                  offset: start,
                  limit: limit,
                ));
        if (!mounted || version != _readVersion) return;
        if (start > 0 && start >= page.total) {
          // A refresh can shrink the result set while on a later page.
          start = page.total == 0 ? 0 : ((page.total - 1) ~/ limit) * limit;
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
    if (!_canFilter) return;
    final query = _search.text.trim();
    if (query == _keyword && _offset == 0 && !_readFailed) return;
    unawaited(_load(keyword: query, offset: 0));
  }

  void _setFilter(SourceNodeFilter key, String value) {
    if (!_canFilter || value == (_filters[key] ?? '')) return;
    unawaited(_load(offset: 0, filter: (key, value)));
  }

  bool get _canFilter => widget.active && _action == null;

  bool get _canChange => _canFilter && !_loading && !_readFailed;

  Future<void> _change(
    DesktopNode node, {
    required String working,
    required String failure,
    required Future<SourceNotice> Function() request,
  }) async {
    if (!_canChange || !(_page?.items.contains(node) ?? false)) return;
    setState(() => _action = working);
    try {
      final notice = await request();
      if (!mounted) return;
      AckwrapToastHost.show(
        context,
        notice.message,
        kind: notice.isError
            ? AckwrapToastKind.error
            : AckwrapToastKind.success,
      );
      if (widget.active) await _load();
    } catch (_) {
      if (mounted) {
        AckwrapToastHost.show(context, failure, kind: AckwrapToastKind.error);
      }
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

  Widget _buildToolbar() {
    final theme = Theme.of(context);
    final search = TextField(
      key: const ValueKey('node-search'),
      controller: _search,
      enabled: _canFilter,
      onSubmitted: (_) => _submitSearch(),
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      textInputAction: TextInputAction.search,
      decoration: InputDecoration(
        hintText: '搜索节点',
        suffixIcon: ValueListenableBuilder(
          valueListenable: _search,
          builder: (context, value, child) => Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (value.text.isNotEmpty)
                AckwrapIconAction(
                  label: '清除搜索',
                  icon: Icons.close,
                  size: AckwrapButtonSize.row,
                  onPressed: () {
                    _search.clear();
                    _submitSearch();
                  },
                ),
              child!,
            ],
          ),
          child: AckwrapIconAction(
            label: '提交搜索',
            icon: Icons.search,
            size: AckwrapButtonSize.row,
            onPressed: _submitSearch,
          ),
        ),
      ),
    );
    return Row(
      children: [
        Expanded(
          child: Align(
            alignment: Alignment.centerLeft,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 400),
              child: search,
            ),
          ),
        ),
        if (_facets case final facets?) ...[
          const SizedBox(width: 8),
          Text(
            '全部 ${facets.total} 个节点',
            style: theme.textTheme.labelMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
        AckwrapIconAction(
          label: '刷新节点',
          icon: Icons.refresh,
          onPressed: _loading || !_canFilter ? null : _refresh,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final page = _page;
    final hasItems = page != null && page.items.isNotEmpty;
    final filtered = _keyword.isNotEmpty || _filters.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildToolbar(),
        if (widget.optionsApi != null) ...[
          const SizedBox(height: 8),
          SourceNodeFilters(
            facets: _facets,
            selected: _filters,
            onChanged: _canFilter ? _setFilter : null,
          ),
          if (_facetsFailed)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: AckwrapNotice(
                message: '无法读取最新筛选统计。',
                isError: true,
                actionLabel: '重试统计',
                onAction: _loadFacets,
              ),
            ),
        ],
        Padding(
          padding: const EdgeInsets.fromLTRB(2, 6, 2, 8),
          child: Text(
            _action ?? 'TCP 探测只检查端口是否可达，不经代理。',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        Expanded(
          child: SourceListPanel(
            resource: '节点',
            emptyMessage: filtered ? '未找到匹配的节点。' : '还没有节点。可在「订阅」导入节点或同步订阅。',
            emptyIcon: filtered ? Icons.search_off : Icons.hub_outlined,
            loading: _loading,
            readFailed: _readFailed,
            onRetry: _refresh,
            list: hasItems ? _buildList(page) : null,
            footer: hasItems ? _buildPagination(page.total) : null,
          ),
        ),
      ],
    );
  }

  Widget _buildList(DesktopNodePage page) {
    _NodeRow row(int index) {
      final node = page.items[index];
      return _NodeRow(
        // A UID can occur in several subscriptions. Do not show it in
        // widget diagnostics.
        key: ObjectKey(node),
        node: node,
        onEnabled: _canChange ? () => _setEnabled(node) : null,
        onPreferred: _canChange ? () => _setPreferred(node) : null,
        onProbe: _canChange ? () => _probe(node) : null,
      );
    }

    return AckwrapTable(
      listKey: ValueKey((_listRevision, _offset)),
      rowKey: (index) => ObjectKey(page.items[index]),
      rowCount: page.items.length,
      columns: const [
        ('名称', 24),
        ('协议', 12),
        ('订阅', 18),
        ('延迟', 12),
        ('状态', 13),
        ('启用', 11),
        ('首选', 10),
      ],
      cells: (context, index) => row(index).cells(context),
      compactRow: (_, index) => row(index),
    );
  }

  Widget _buildPagination(int total) => Padding(
    padding: const EdgeInsets.all(10),
    child: AckwrapPagination(
      offset: _offset,
      pageSize: _pageSize,
      total: total,
      pageSizeKey: const ValueKey('node-page-size'),
      onOffsetChanged: _canChange ? (offset) => _load(offset: offset) : null,
      onPageSizeChanged: _canChange
          ? (size) => _load(offset: 0, pageSize: size)
          : null,
    ),
  );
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
  final VoidCallback? onEnabled;
  final VoidCallback? onPreferred;
  final VoidCallback? onProbe;

  @override
  Widget build(BuildContext context) {
    return SourceRow(
      title: _name,
      subtitle: '$_protocol · $_source',
      icon: Icons.hub_outlined,
      accent: node.preferred,
      status: _health,
      actions: [
        _probeButton(context),
        _enabledButton(context),
        _preferredButton(context),
      ],
    );
  }

  String get _name => sourceLabel(node.name, '未命名节点');
  String get _protocol => sourceLabel(node.protocol.toUpperCase(), '未知协议');
  String get _source => sourceLabel(node.source, '未知来源');

  Widget get _health => switch (node) {
    LibraryNode(status: LibraryNodeStatus.available) => const AckwrapStatusPill(
      label: '可用',
      icon: Icons.check_circle_outline,
      highlight: true,
    ),
    LibraryNode(status: LibraryNodeStatus.unavailable) =>
      const AckwrapStatusPill(
        label: '不可用',
        icon: Icons.error_outline,
        isError: true,
      ),
    LibraryNode() => const AckwrapStatusPill(
      label: '未知',
      icon: Icons.help_outline,
    ),
    _ => const Text('—'),
  };

  List<Widget> cells(BuildContext context) => [
    AckwrapTableText(_name, strong: true),
    AckwrapTableText(_protocol),
    AckwrapTableText(_source),
    for (final widget in [
      _probeButton(context),
      _health,
      _enabledButton(context),
      _preferredButton(context),
    ])
      Align(alignment: Alignment.centerLeft, child: widget),
  ];

  Widget _probeButton(BuildContext context) => _button(
    context,
    _SourceNodesState._probeLabel,
    node.latencyMs == null ? '—' : '${node.latencyMs} ms',
    onProbe,
  );

  Widget _enabledButton(BuildContext context) => _button(
    context,
    node.enabled ? '停用节点' : '启用节点',
    node.enabled ? '启用' : '禁用',
    onEnabled,
  );

  Widget _preferredButton(BuildContext context) => _button(
    context,
    node.preferred ? '取消优先' : '设为优先',
    node.preferred ? '首选' : '普通',
    onPreferred,
    icon: node.preferred ? Icons.star : Icons.star_border,
  );

  Widget _button(
    BuildContext context,
    String tooltip,
    String label,
    VoidCallback? action, {
    IconData? icon,
  }) => Tooltip(
    message: tooltip,
    child: OutlinedButton(
      style: ackwrapButtonStyle(context, size: AckwrapButtonSize.row),
      onPressed: action,
      child: icon == null
          ? Text(label)
          : Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 3,
              children: [
                Icon(icon, size: 12),
                Flexible(child: Text(label)),
              ],
            ),
    ),
  );
}
