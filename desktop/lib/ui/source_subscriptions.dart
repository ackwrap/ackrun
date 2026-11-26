import 'dart:async';

import 'package:flutter/material.dart';

import '../management_api.dart';
import 'shared.dart';
import 'source_subscription_dialog.dart';
import 'source_widgets.dart';

class SourceSubscriptions extends StatefulWidget {
  const SourceSubscriptions({
    super.key,
    required this.api,
    required this.active,
    required this.refreshRevision,
  });

  final LibraryApi api;
  final bool active;
  final int refreshRevision;

  @override
  State<SourceSubscriptions> createState() => _SourceSubscriptionsState();
}

class _SourceSubscriptionsState extends State<SourceSubscriptions> {
  static const _pollInterval = Duration(seconds: 2);
  static const _maxFollowUps = 5;
  final _dialogs = SourceDialogScope();
  final _awaitingSync = <int, (String, DateTime?)>{};

  List<DesktopSubscription>? _items;
  bool _loading = true;
  bool _readFailed = false;
  int _readVersion = 0;
  int _followUps = 0;
  Timer? _poll;
  String? _action;
  SourceNotice? _notice;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(SourceSubscriptions oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.active) {
      _poll?.cancel();
    } else if (!oldWidget.active ||
        oldWidget.refreshRevision != widget.refreshRevision) {
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    _poll?.cancel();
    _dialogs.dispose();
    super.dispose();
  }

  Future<void> _load({bool followUp = false}) async {
    _poll?.cancel();
    final version = ++_readVersion;
    setState(() {
      _loading = true;
      _readFailed = false;
    });
    try {
      final items = await widget.api.listSubscriptions();
      if (!mounted || version != _readVersion) return;
      final byId = {for (final item in items) item.id: item};
      setState(() {
        _items = items;
        _loading = false;
        _awaitingSync.removeWhere((id, status) {
          final item = byId[id];
          return item == null || (item.syncStatus, item.lastSync) != status;
        });
        if (!followUp && items.any(_isSyncing)) _followUps = _maxFollowUps;
        if (_followUps == 0) _awaitingSync.clear();
      });
    } catch (_) {
      if (!mounted || version != _readVersion) return;
      setState(() {
        _loading = false;
        _readFailed = true;
        if (_followUps == 0) _awaitingSync.clear();
      });
    }
    _schedulePoll();
  }

  void _schedulePoll() {
    _poll?.cancel();
    if (!widget.active || _followUps == 0 || _dialogs.isOpen) return;
    _poll = Timer(_pollInterval, () {
      _followUps--;
      unawaited(_load(followUp: true));
    });
  }

  static bool _isSyncing(DesktopSubscription item) =>
      !item.isManual && item.syncStatus == 'syncing';

  bool get _canWrite =>
      widget.active && !_loading && _action == null && !_dialogs.isOpen;

  bool _isAvailable(DesktopSubscription item) =>
      !item.isManual &&
      !_isSyncing(item) &&
      !_awaitingSync.containsKey(item.id);

  bool _canManage(DesktopSubscription item) =>
      _canWrite && !_readFailed && _isAvailable(item);

  DesktopSubscription? _find(int id) {
    for (final item in _items ?? const <DesktopSubscription>[]) {
      if (item.id == id) return item;
    }
    return null;
  }

  Future<void> _write({
    required String working,
    required String success,
    required String failure,
    required Future<void> Function() request,
    VoidCallback? onAccepted,
  }) async {
    if (!_canWrite) return;
    setState(() {
      _action = working;
      _notice = null;
    });
    try {
      await request();
      if (!mounted) return;
      setState(() {
        _notice = (message: success, isError: false);
        onAccepted?.call();
      });
      if (widget.active) await _load();
    } catch (_) {
      if (mounted) setState(() => _notice = (message: failure, isError: true));
    } finally {
      if (mounted) {
        setState(() => _action = null);
        if (!_loading) _schedulePoll();
      }
    }
  }

  Future<void> _edit([DesktopSubscription? item]) async {
    if (!_canWrite || (item != null && !_canManage(item))) return;
    _poll?.cancel();
    final draft = await _dialogs.show<SubscriptionDraft>(
      context,
      (context) => SourceSubscriptionDialog(existing: item),
    );
    if (!mounted) return;
    _schedulePoll();
    if (draft == null || !widget.active) return;

    final existing = item == null ? null : _find(item.id);
    if (!_canWrite ||
        (item != null && (existing == null || !_canManage(existing)))) {
      setState(() {
        _notice = (message: '订阅状态已变化，请刷新后重试。', isError: true);
      });
      return;
    }
    await _write(
      working: '正在保存订阅…',
      success: '订阅已保存。',
      failure: '无法保存订阅，请核对名称和链接后重试。',
      request: () => widget.api.saveSubscription(
        existing: existing,
        name: draft.name,
        url: draft.url,
      ),
      onAccepted: draft.url == null ? null : () => _followUps = _maxFollowUps,
    );
  }

  Future<void> _delete(DesktopSubscription item) async {
    if (!_canManage(item)) return;
    _poll?.cancel();
    final confirmed = await _dialogs.show<bool>(
      context,
      (context) => AlertDialog(
        title: const Text('删除订阅？'),
        scrollable: true,
        content: Text('将删除「${sourceLabel(item.name, '此订阅')}」及其节点。此操作不可撤销。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('确认删除'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    _schedulePoll();
    if (confirmed != true || !widget.active) return;
    final existing = _find(item.id);
    if (existing == null || !_canManage(existing)) {
      setState(() {
        _notice = (message: '订阅状态已变化，请刷新后重试。', isError: true);
      });
      return;
    }
    await _write(
      working: '正在删除订阅…',
      success: '订阅已删除。',
      failure: '无法删除订阅，请重试。',
      request: () => widget.api.deleteSubscription(item.id),
    );
  }

  Future<void> _sync(int? id) async {
    if (!_canWrite || _readFailed) return;
    final targets = (_items ?? const <DesktopSubscription>[])
        .where((item) => !item.isManual && (id == null || item.id == id))
        .toList();
    if (targets.isEmpty || targets.any((item) => !_isAvailable(item))) return;
    await _write(
      working: '正在提交同步请求…',
      success: '已提交后台同步请求，可刷新查看进度。',
      failure: '无法提交同步请求，请重试。',
      request: () => widget.api.syncSubscriptions(id: id),
      onAccepted: () {
        for (final item in targets) {
          _awaitingSync[item.id] = (item.syncStatus, item.lastSync);
        }
        _followUps = _maxFollowUps;
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final items = _items;
    final remote = (items ?? const <DesktopSubscription>[]).where(
      (item) => !item.isManual,
    );
    final canSyncAll =
        _canWrite &&
        !_readFailed &&
        remote.isNotEmpty &&
        remote.every(_isAvailable);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                _action ?? (items == null ? '订阅来源' : '${items.length} 个订阅来源'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelLarge?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            SourceIconButton(
              label: '刷新订阅',
              icon: Icons.refresh,
              onPressed: _loading ? null : _load,
            ),
            const SizedBox(width: 4),
            OutlinedButton(
              onPressed: canSyncAll ? () => _sync(null) : null,
              child: const Text('同步全部'),
            ),
            const SizedBox(width: 8),
            FilledButton.icon(
              onPressed: _canWrite ? _edit : null,
              icon: const Icon(Icons.add, size: 17),
              label: const Text('添加订阅'),
            ),
          ],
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
        const SizedBox(height: 4),
        Expanded(
          child: SourceListPanel(
            resource: '订阅',
            emptyMessage: '还没有订阅。添加订阅链接，或前往「节点」手动导入。',
            emptyIcon: Icons.rss_feed,
            loading: _loading,
            readFailed: _readFailed,
            onRetry: _load,
            list: items != null && items.isNotEmpty ? _buildList(items) : null,
          ),
        ),
      ],
    );
  }

  Widget _buildList(List<DesktopSubscription> items) {
    return ListView.separated(
      itemCount: items.length,
      separatorBuilder: (context, index) => const Divider(height: 1),
      itemBuilder: (context, index) {
        final item = items[index];
        final canManage = _canManage(item);
        return _SubscriptionRow(
          key: ValueKey('subscription-${item.id}'),
          item: item,
          awaitingSync: _awaitingSync.containsKey(item.id),
          onSync: canManage ? () => _sync(item.id) : null,
          onEdit: canManage ? () => _edit(item) : null,
          onDelete: canManage ? () => _delete(item) : null,
        );
      },
    );
  }
}

class _SubscriptionRow extends StatelessWidget {
  const _SubscriptionRow({
    super.key,
    required this.item,
    required this.awaitingSync,
    this.onSync,
    this.onEdit,
    this.onDelete,
  });

  final DesktopSubscription item;
  final bool awaitingSync;
  final VoidCallback? onSync;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;

  Widget _status() {
    if (item.isManual) {
      return const StatusPill(label: '本地分组', icon: Icons.lock_outline);
    }
    if (awaitingSync && item.syncStatus != 'syncing') {
      return const StatusPill(label: '已提交', icon: Icons.schedule);
    }
    return switch (item.syncStatus) {
      'syncing' => StatusPill(
        label: '同步中 ${item.syncProgress.clamp(0, 100).round()}%',
        icon: Icons.sync,
        highlight: true,
      ),
      'failed' => const StatusPill(
        label: '同步失败',
        icon: Icons.error_outline,
        isError: true,
      ),
      'updated' when item.lastSync != null => const StatusPill(
        label: '已同步',
        icon: Icons.check_circle_outline,
        highlight: true,
      ),
      'updated' ||
      'idle' ||
      'pending' => const StatusPill(label: '待同步', icon: Icons.schedule),
      _ => const StatusPill(label: '状态未知', icon: Icons.info_outline),
    };
  }

  @override
  Widget build(BuildContext context) {
    final name = sourceLabel(item.name, item.isManual ? '手动导入' : '未命名订阅');
    final subtitle =
        '${item.nodeCount} 个节点'
        '${item.isManual ? '' : ' · ${_lastSyncLabel(item.lastSync)}'}';
    return SourceRow(
      title: name,
      subtitle: subtitle,
      icon: item.isManual ? Icons.folder_outlined : Icons.rss_feed,
      accent: item.isManual,
      status: _status(),
      actions: item.isManual
          ? const []
          : [
              SourceIconButton(
                label: '同步订阅',
                icon: Icons.sync,
                onPressed: onSync,
              ),
              SourceIconButton(
                label: '编辑订阅',
                icon: Icons.edit_outlined,
                onPressed: onEdit,
              ),
              SourceIconButton(
                label: '删除订阅',
                icon: Icons.delete_outline,
                onPressed: onDelete,
              ),
            ],
    );
  }
}

String _lastSyncLabel(DateTime? time) {
  if (time == null) return '尚无同步记录';
  final local = time.toLocal();
  String twoDigits(int value) => value.toString().padLeft(2, '0');
  return '最近同步 ${twoDigits(local.month)}/${twoDigits(local.day)} '
      '${twoDigits(local.hour)}:${twoDigits(local.minute)}';
}
