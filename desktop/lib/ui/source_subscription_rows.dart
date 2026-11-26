part of 'source_subscriptions.dart';

const _subscriptionTableWidth = 1100.0;

class _SubscriptionRow extends StatelessWidget {
  const _SubscriptionRow({
    super.key,
    required this.item,
    required this.awaitingSync,
    this.onViewNodes,
    this.onSync,
    this.onEdit,
    this.onDelete,
  });

  final DesktopSubscription item;
  final bool awaitingSync;
  final VoidCallback? onViewNodes, onSync, onEdit, onDelete;

  List<(String, Widget)> _fields(BuildContext context) {
    final entry = item;
    final details = entry is LibrarySubscription ? entry : null;
    return [
      ('订阅链接', Text(item.isManual ? '本地导入' : '已隐藏')),
      (
        '节点数',
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: Tooltip(
            message: item.isManual ? '查看本地节点' : '查看此订阅的节点',
            child: OutlinedButton(
              style: ackwrapButtonStyle(context, size: AckwrapButtonSize.table)
                  .copyWith(
                    minimumSize: WidgetStatePropertyAll(
                      Size(29, AckwrapTokens.of(context).controlHeight(32)),
                    ),
                  ),
              onPressed: onViewNodes,
              child: Text('${item.nodeCount}'),
            ),
          ),
        ),
      ),
      (
        '流量使用',
        Text(
          item.isManual || details == null ? '--' : _subscriptionUsage(details),
        ),
      ),
      ('到期时间', Text(_displayTime(item.isManual ? null : details?.expiresAt))),
      ('最后同步', Text(_displayTime(item.isManual ? null : item.lastSync))),
      (
        '同步周期',
        Text(
          item.isManual
              ? '本地'
              : details == null
              ? '--'
              : _scheduleLabel(details.options),
        ),
      ),
      ('状态', Text(_status)),
    ];
  }

  String get _name => item.isManual ? '本地节点源' : sourceLabel(item.name, '未命名订阅');

  String get _status => switch (item.syncStatus) {
    _ when item.isManual => '本地',
    'syncing' => '同步中 ${item.syncProgress.clamp(0, 100).round()}%',
    _ when awaitingSync => '已提交',
    'failed' => '同步失败',
    'updated' => '已更新',
    'idle' || 'pending' => '待同步',
    _ => '状态未知',
  };

  List<Widget> cells(BuildContext context) => [
    AckwrapTableText(_name),
    for (final (_, value) in _fields(context)) value,
    Wrap(spacing: 8, runSpacing: 8, children: _actions()),
  ];

  List<Widget> _actions() => [
    for (final (label, icon, callback) in [
      (item.isManual ? '本地节点源不可编辑' : '编辑订阅', Icons.edit_outlined, onEdit),
      (item.isManual ? '本地节点源无需同步' : '同步订阅', Icons.sync, onSync),
      (item.isManual ? '清空本地节点' : '删除订阅', Icons.delete_outline, onDelete),
    ])
      AckwrapIconAction(
        label: label,
        icon: icon,
        width: 36,
        size: AckwrapButtonSize.table,
        onPressed: callback,
      ),
  ];

  @override
  Widget build(BuildContext context) {
    final fields = _fields(context);
    return AckwrapTableCard(
      title: _name,
      actions: _actions(),
      fields: [
        AckwrapTableField(fields.first.$1, fields.first.$2),
        AckwrapFormColumns(
          columns: 2,
          minColumnWidth: 100,
          minViewportWidth: 0,
          columnGap: 16,
          children: [
            for (final (label, value) in fields.skip(1))
              AckwrapTableField(label, value),
          ],
        ),
      ],
    );
  }
}

String _scheduleLabel(LibrarySubscriptionOptions options) {
  final time = LibrarySubscriptionOptions.isClockTime(options.time)
      ? options.time
      : '时间未设置';
  return switch (options.mode) {
    SubscriptionSyncMode.off => '关闭',
    SubscriptionSyncMode.daily => '每天 $time',
    SubscriptionSyncMode.weekly =>
      '每周${subscriptionWeekdays[options.day.clamp(1, 7) - 1]} $time',
    SubscriptionSyncMode.monthly => '每月${options.day.clamp(1, 31)}号 $time',
  };
}

String _subscriptionUsage(LibrarySubscription item) {
  String gib(int bytes) => (bytes / (1 << 30)).toStringAsFixed(1);
  return item.trafficTotalBytes > 0 && item.trafficUsedBytes >= 0
      ? '${gib(item.trafficUsedBytes)} GB / ${gib(item.trafficTotalBytes)} GB'
      : '--';
}

String _displayTime(DateTime? time) {
  if (time == null) return '--';
  final local = time.toLocal();
  String pad(int value) => value.toString().padLeft(2, '0');
  return '${local.year}/${pad(local.month)}/${pad(local.day)} '
      '${pad(local.hour)}:${pad(local.minute)}:${pad(local.second)}';
}
