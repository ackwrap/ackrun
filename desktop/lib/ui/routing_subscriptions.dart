part of 'routing_page.dart';

typedef _RuleRead<T> = ({List<T> items, String? error});

Future<_RuleRead<T>> _readRuleMetadata<T>(
  Future<List<T>> Function() read,
  String fallback,
) async {
  try {
    return (items: await read(), error: null);
  } catch (error) {
    return (items: <T>[], error: _safeRoutingError(error, fallback));
  }
}

class _RoutingGeoSection extends StatefulWidget {
  const _RoutingGeoSection({required this.read});

  final Future<_RuleRead<DesktopGeoAsset>> read;

  @override
  State<_RoutingGeoSection> createState() => _RoutingGeoSectionState();
}

class _RoutingGeoSectionState extends State<_RoutingGeoSection> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final t = AckwrapTokens.of(context);
    return _RoutingSection(
      key: const ValueKey('routing-geo-section'),
      child: FutureBuilder<_RuleRead<DesktopGeoAsset>>(
        future: widget.read,
        builder: (context, snapshot) {
          final loading = snapshot.connectionState != ConnectionState.done;
          final error = loading ? null : snapshot.data?.error;
          final assets = loading
              ? const <DesktopGeoAsset>[]
              : snapshot.data!.items;
          final available = assets.where((item) => item.available).length;
          final failed = assets
              .where((item) => item.syncStatus == 'failed')
              .length;
          final syncing = assets.any((item) => item.syncStatus == 'syncing');
          final status = loading
              ? '读取中…'
              : error != null
              ? '暂不可用'
              : syncing
              ? '更新中'
              : failed != 0
              ? '$failed 项更新失败'
              : '$available / ${assets.length} 可用';
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(
                expanded: _expanded,
                child: TextButton(
                  key: const ValueKey('routing-geo-disclosure'),
                  style:
                      ackwrapButtonStyle(
                        context,
                        variant: AckwrapButtonVariant.ghost,
                      ).copyWith(
                        minimumSize: WidgetStatePropertyAll(
                          Size(0, t.controlHeight(20)),
                        ),
                        padding: const WidgetStatePropertyAll(EdgeInsets.zero),
                      ),
                  onPressed: () => setState(() => _expanded = !_expanded),
                  child: Row(
                    spacing: 8,
                    children: [
                      Icon(Icons.storage_outlined, size: 17, color: t.text),
                      Expanded(
                        child: Text(
                          'Geo 数据库',
                          style: theme.textTheme.titleSmall,
                        ),
                      ),
                      Text(
                        status,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: error != null || failed != 0
                              ? t.error
                              : t.secondary,
                        ),
                      ),
                      Icon(
                        _expanded
                            ? Icons.keyboard_arrow_up
                            : Icons.keyboard_arrow_down,
                        size: 16,
                        color: t.secondary,
                      ),
                    ],
                  ),
                ),
              ),
              if (_expanded) ...[
                const SizedBox(height: 16),
                if (error != null)
                  AckwrapNotice(message: error, isError: true)
                else ...[
                  Text(
                    '这里只显示本机缓存状态；更新与查询请使用 WebUI。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: t.secondary,
                    ),
                  ),
                  if (assets.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    AckwrapFormColumns(
                      columns: 2,
                      minViewportWidth: 1024,
                      children: [
                        for (final item in assets)
                          DecoratedBox(
                            decoration: BoxDecoration(
                              color: t.base,
                              border: Border.all(color: t.border),
                              borderRadius: BorderRadius.circular(
                                t.radiusLarge,
                              ),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.all(12),
                              child: Wrap(
                                spacing: 8,
                                children: [
                                  Text(
                                    item.name,
                                    style: theme.textTheme.titleSmall,
                                  ),
                                  Text(item.type),
                                  Text(switch (item.syncStatus) {
                                    'syncing' => '更新中',
                                    'failed' => '更新失败',
                                    _ => item.available ? '可用' : '未缓存',
                                  }, style: TextStyle(color: t.secondary)),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ],
              ],
            ],
          );
        },
      ),
    );
  }
}

class _RoutingSubscriptionsSection extends StatelessWidget {
  const _RoutingSubscriptionsSection({
    required this.read,
    required this.onRefresh,
  });

  final Future<_RuleRead<DesktopRouteSubscription>> read;
  final VoidCallback onRefresh;

  static const _columns = [
    ('名称 / 地址', 225),
    ('规则集 Tag', 170),
    ('格式 / 下载', 110),
    ('自动同步', 125),
    ('状态', 90),
    ('操作', 120),
  ];

  String _schedule(DesktopRouteSubscription item) => switch (item.syncMode) {
    'off' => '关闭',
    'daily' => '每天 / ${item.syncTime}',
    'weekly' when item.syncDay != null =>
      '每周 ${item.syncDay} / ${item.syncTime}',
    'monthly' when item.syncDay != null =>
      '每月 ${item.syncDay} 日 / ${item.syncTime}',
    _ => '—',
  };

  List<Widget> _cells(BuildContext context, DesktopRouteSubscription item) {
    final t = AckwrapTokens.of(context);
    final type = Theme.of(context).textTheme;
    final hint = type.bodySmall?.copyWith(color: t.tertiary);
    final sync = switch (item.syncStatus) {
      'syncing' => '服务端同步中 ${item.syncProgress.round()}%',
      'updated' => '已更新',
      'failed' => '同步失败',
      'idle' || '' => '待同步',
      _ => '未知同步状态',
    };
    Widget pair(Widget first, Widget second) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 4,
      children: [first, second],
    );
    return [
      pair(
        AckwrapTableText(item.name, strong: true),
        Text('地址已隐藏', style: hint),
      ),
      AckwrapTableText(item.tag),
      pair(
        Text(item.format),
        Text(switch (item.useProxy) {
          true => '代理下载',
          false => '直连下载',
          null => '—',
        }, style: hint),
      ),
      Text(_schedule(item)),
      pair(
        Text(
          item.enabled ? '启用' : '停用',
          style: TextStyle(color: item.enabled ? t.success : t.tertiary),
        ),
        Text(
          sync,
          style: TextStyle(
            color: item.syncStatus == 'failed' ? t.error : t.secondary,
          ),
        ),
      ),
      Text('只读', style: hint),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final type = Theme.of(context).textTheme;
    return _RoutingSection(
      key: const ValueKey('routing-subscriptions-section'),
      child: FutureBuilder<_RuleRead<DesktopRouteSubscription>>(
        future: read,
        builder: (context, snapshot) {
          final loading = snapshot.connectionState != ConnectionState.done;
          final data = snapshot.data;
          final items = loading
              ? const <DesktopRouteSubscription>[]
              : data!.items;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                spacing: 8,
                children: [
                  Icon(Icons.cloud_outlined, size: 17, color: t.text),
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text('规则订阅', style: type.titleSmall),
                    ),
                  ),
                  AckwrapActionButton(
                    label: '刷新状态',
                    icon: Icons.refresh,
                    onPressed: loading ? null : onRefresh,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                '仅查看本机同步状态；编辑与下载请使用 WebUI。',
                style: type.bodySmall?.copyWith(color: t.secondary),
              ),
              const SizedBox(height: 16),
              if (loading)
                const LinearProgressIndicator(semanticsLabel: '正在读取规则订阅')
              else if (data?.error case final error?)
                AckwrapNotice(message: error, isError: true)
              else
                AckwrapTable(
                  columns: _columns,
                  minimumWidth: 840,
                  cardViewportWidth: 640,
                  rowCount: items.length,
                  rowKey: (index) => ValueKey(items[index].id),
                  shrinkWrap: true,
                  cellInset: 12,
                  empty: const _RoutingEmptyRow('暂无规则订阅'),
                  cells: (context, index) => _cells(context, items[index]),
                  compactRow: (context, index) {
                    final item = items[index];
                    final cells = _cells(context, item);
                    return AckwrapTableCard(
                      title: item.name,
                      key: ValueKey(item.id),
                      fields: [
                        for (var i = 1; i < _columns.length - 1; i++)
                          AckwrapTableField(_columns[i].$1, cells[i]),
                      ],
                      actions: [
                        Text(
                          '地址已隐藏 · 只读',
                          style: type.bodySmall?.copyWith(color: t.tertiary),
                        ),
                      ],
                    );
                  },
                ),
            ],
          );
        },
      ),
    );
  }
}
