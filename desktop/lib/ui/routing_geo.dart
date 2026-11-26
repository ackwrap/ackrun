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
