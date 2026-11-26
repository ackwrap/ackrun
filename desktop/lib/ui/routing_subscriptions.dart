part of 'routing_page.dart';

class _RuleSubscriptionsDialog extends StatefulWidget {
  const _RuleSubscriptionsDialog({required this.api});

  final RoutingApi api;

  @override
  State<_RuleSubscriptionsDialog> createState() =>
      _RuleSubscriptionsDialogState();
}

typedef _RuleSubscriptionRead = ({
  List<DesktopRouteSubscription> items,
  String? error,
});

class _RuleSubscriptionsDialogState extends State<_RuleSubscriptionsDialog> {
  late Future<_RuleSubscriptionRead> _status = _readStatus();

  Future<_RuleSubscriptionRead> _readStatus() async {
    try {
      return (items: await widget.api.listRuleSubscriptions(), error: null);
    } catch (error) {
      return (
        items: const <DesktopRouteSubscription>[],
        error: _safeRoutingError(error, '无法读取规则订阅，请刷新状态。'),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return FutureBuilder<_RuleSubscriptionRead>(
      future: _status,
      builder: (context, snapshot) {
        final loading = snapshot.connectionState != ConnectionState.done;
        final subscriptions =
            snapshot.data?.items ?? const <DesktopRouteSubscription>[];
        return AlertDialog(
          scrollable: true,
          title: const Text('规则订阅'),
          content: SizedBox(
            width: 480,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '仅查看已保存的规则订阅和服务端同步状态；打开或刷新不会访问订阅源。',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 10),
                if (loading)
                  const LinearProgressIndicator(semanticsLabel: '正在读取规则订阅')
                else if (snapshot.data?.error case final error?)
                  InlineNotice(message: error, isError: true)
                else if (subscriptions.isEmpty)
                  const Text('暂无规则订阅')
                else
                  for (final item in subscriptions) _RuleSubscriptionRow(item),
              ],
            ),
          ),
          actions: [
            OutlinedButton(
              onPressed: loading
                  ? null
                  : () {
                      final status = _readStatus();
                      setState(() {
                        _status = status;
                      });
                    },
              child: const Text('刷新状态'),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('关闭'),
            ),
          ],
        );
      },
    );
  }
}

class _RuleSubscriptionRow extends StatelessWidget {
  const _RuleSubscriptionRow(this.item);

  final DesktopRouteSubscription item;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final format = switch (item.format) {
      'source' => 'sing-box source',
      'binary' => 'sing-box binary',
      'clash' => 'Clash Rule Provider',
      _ => '未知格式',
    };
    final syncStatus = switch (item.syncStatus) {
      'syncing' => '服务端同步中 ${item.syncProgress.round()}%',
      'updated' => '已更新',
      'failed' => '同步失败',
      'idle' || '' => '待同步',
      _ => '未知同步状态',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(height: 18),
        Text(item.name, style: theme.textTheme.titleSmall),
        Text(
          'Tag：${item.tag} · $format · ${item.enabled ? '已启用' : '已停用'}',
          style: theme.textTheme.bodySmall,
        ),
        Text(
          syncStatus,
          style: theme.textTheme.bodySmall?.copyWith(
            color: item.syncStatus == 'failed'
                ? theme.colorScheme.error
                : theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}
