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
      (
        strings.subscriptionLinks,
        Text(item.isManual ? strings.localImport : strings.hidden),
      ),
      (
        strings.nodes2,
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: Tooltip(
            message: item.isManual
                ? strings.viewLocalNodes
                : strings.viewThisSubscriptionNode,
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
        strings.flowUse,
        Text(
          item.isManual || details == null ? '--' : _subscriptionUsage(details),
        ),
      ),
      (
        strings.due3,
        Text(_displayTime(item.isManual ? null : details?.expiresAt)),
      ),
      (
        strings.lastSync,
        Text(_displayTime(item.isManual ? null : item.lastSync)),
      ),
      (
        strings.synchronizationCycle,
        Text(
          item.isManual
              ? strings.local
              : details == null
              ? '--'
              : _scheduleLabel(details.options),
        ),
      ),
      (strings.status, Text(_status)),
    ];
  }

  String get _name => item.isManual
      ? strings.localNodeSource
      : sourceLabel(item.name, strings.unnamedSubscription);

  String get _status => switch (item.syncStatus) {
    _ when item.isManual => strings.local,
    'syncing' => strings.syncing(
      (item.syncProgress.clamp(0, 100).round()).toString(),
    ),
    _ when awaitingSync => strings.submitted,
    'failed' => strings.syncFailed,
    'updated' => strings.updated2,
    'idle' || 'pending' => strings.toSync,
    _ => strings.statusUnknown,
  };

  List<Widget> cells(BuildContext context) => [
    AckwrapTableText(_name),
    for (final (_, value) in _fields(context)) value,
    Wrap(spacing: 8, runSpacing: 8, children: _actions()),
  ];

  List<Widget> _actions() => [
    for (final (label, icon, callback) in [
      (
        item.isManual
            ? strings.localNodeSourceCannotBeEdited
            : strings.editSubscription,
        Icons.edit_outlined,
        onEdit,
      ),
      (
        item.isManual
            ? strings.localNodeSourceDoesNotNeed
            : strings.syncSubscriptions,
        Icons.sync,
        onSync,
      ),
      (
        item.isManual ? strings.emptyLocalNodes : strings.deleteSubscriptions,
        Icons.delete_outline,
        onDelete,
      ),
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
      : strings.timeNotSet;
  return switch (options.mode) {
    SubscriptionSyncMode.off => strings.scheduleOff,
    SubscriptionSyncMode.daily => strings.perDay(time.toString()),
    SubscriptionSyncMode.weekly => strings.perWeek2(
      (subscriptionWeekdays[options.day.clamp(1, 7) - 1]).toString(),
      time.toString(),
    ),
    SubscriptionSyncMode.monthly => strings.perMonth(
      (options.day.clamp(1, 31)).toString(),
      time.toString(),
    ),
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
