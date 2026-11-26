import 'dart:async';

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';

import '../library_options_api.dart';
import '../management_api.dart';
import 'source_import_dialog.dart';
import 'source_subscription_dialog.dart';
import 'source_widgets.dart';

class SourceSubscriptions extends StatefulWidget {
  const SourceSubscriptions({
    super.key,
    required this.api,
    required this.active,
    required this.refreshRevision,
    this.optionsApi,
  });

  final LibraryApi api;
  final LibraryOptionsApi? optionsApi;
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
  List<LibraryUserAgent>? _userAgents;
  bool _presetsUnavailable = false;
  int _presetReadVersion = 0;
  bool _loading = true;
  bool _readFailed = false;
  int _readVersion = 0;
  int _followUps = 0;
  Timer? _poll;
  String? _action;

  @override
  void initState() {
    super.initState();
    if (widget.active) unawaited(_refresh());
  }

  @override
  void didUpdateWidget(SourceSubscriptions oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.active) {
      _poll?.cancel();
    } else if (!oldWidget.active ||
        oldWidget.refreshRevision != widget.refreshRevision ||
        oldWidget.optionsApi != widget.optionsApi) {
      if (oldWidget.optionsApi != widget.optionsApi) _userAgents = null;
      unawaited(_refresh());
    }
  }

  @override
  void dispose() {
    _poll?.cancel();
    _dialogs.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    await Future.wait([_load(), if (_userAgents == null) _loadUserAgents()]);
  }

  Future<void> _loadUserAgents() async {
    final api = widget.optionsApi;
    if (api == null) return;
    final version = ++_presetReadVersion;
    try {
      final presets = await api.listUserAgents();
      if (!mounted ||
          version != _presetReadVersion ||
          api != widget.optionsApi) {
        return;
      }
      setState(() {
        _userAgents = presets;
        _presetsUnavailable = false;
      });
    } catch (_) {
      if (mounted &&
          version == _presetReadVersion &&
          api == widget.optionsApi) {
        setState(() => _presetsUnavailable = true);
      }
    }
  }

  Future<void> _load({bool followUp = false}) async {
    _poll?.cancel();
    final version = ++_readVersion;
    setState(() {
      _loading = true;
      _readFailed = false;
    });
    try {
      final items =
          await (widget.optionsApi?.listSubscriptions() ??
              widget.api.listSubscriptions());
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
    setState(() => _action = working);
    try {
      await request();
      if (!mounted) return;
      if (onAccepted != null) setState(onAccepted);
      AckwrapToastHost.show(context, success, kind: AckwrapToastKind.success);
      if (widget.active) await _load();
    } catch (_) {
      if (mounted) {
        AckwrapToastHost.show(context, failure, kind: AckwrapToastKind.error);
      }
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
    final optionsApi = widget.optionsApi;
    final draft = await _dialogs.show<SubscriptionDraft>(
      context,
      (context) => SourceSubscriptionDialog(
        existing: item,
        options: item is LibrarySubscription
            ? item.options
            : optionsApi == null
            ? null
            : const LibrarySubscriptionOptions(),
        userAgents: _userAgents ?? const [],
        presetsUnavailable: _presetsUnavailable,
      ),
    );
    if (!mounted) return;
    _schedulePoll();
    if (draft == null || !widget.active) return;

    final existing = item == null ? null : _find(item.id);
    if (!_canWrite ||
        optionsApi != widget.optionsApi ||
        (item != null && (existing == null || !_canManage(existing)))) {
      AckwrapToastHost.show(
        context,
        '订阅状态已变化，请刷新后重试。',
        kind: AckwrapToastKind.error,
      );
      return;
    }
    var startsSync = draft.url != null;
    await _write(
      working: '正在保存订阅…',
      success: '订阅已保存。',
      failure: '无法保存订阅，请核对链接与同步设置后重试。',
      request: () async {
        final options = draft.options;
        if (optionsApi != null && options != null) {
          startsSync = await optionsApi.saveSubscription(
            id: existing?.id,
            name: draft.name,
            url: draft.url,
            options: options,
          );
        } else {
          await widget.api.saveSubscription(
            existing: existing,
            name: draft.name,
            url: draft.url,
          );
        }
      },
      onAccepted: () {
        if (!startsSync) return;
        if (optionsApi != null && existing != null) {
          _awaitingSync[existing.id] = (existing.syncStatus, existing.lastSync);
        }
        _followUps = _maxFollowUps;
      },
    );
  }

  Future<void> _openImport() async {
    if (!_canWrite) return;
    _poll?.cancel();
    final count = await _dialogs.show<int>(
      context,
      (context) => SourceImportDialog(
        api: widget.api,
        canUse: () => mounted && widget.active,
      ),
    );
    if (!mounted) return;
    if (count == null) {
      _schedulePoll();
      return;
    }
    AckwrapToastHost.show(
      context,
      '已导入 $count 个节点到手动节点库。',
      kind: AckwrapToastKind.success,
    );
    if (widget.active) await _load();
  }

  Future<void> _delete(DesktopSubscription item) async {
    if (!_canManage(item)) return;
    _poll?.cancel();
    final confirmed = await _dialogs.show<bool>(
      context,
      (context) => AckwrapDialog(
        size: AckwrapDialogSize.small,
        title: const Text('删除订阅？'),
        content: Text('将删除「${sourceLabel(item.name, '此订阅')}」及其节点。此操作不可撤销。'),
        actions: [
          OutlinedButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            style: ackwrapButtonStyle(
              context,
              variant: AckwrapButtonVariant.danger,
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
      AckwrapToastHost.show(
        context,
        '订阅状态已变化，请刷新后重试。',
        kind: AckwrapToastKind.error,
      );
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
    final remote =
        items?.where((item) => !item.isManual).toList() ??
        const <DesktopSubscription>[];
    final manualCount =
        items?.where((item) => item.isManual).firstOrNull?.nodeCount ?? 0;
    final canSyncAll =
        _canWrite &&
        !_readFailed &&
        remote.isNotEmpty &&
        remote.every(_isAvailable);
    final status = Text(
      _action ??
          (items == null
              ? '订阅来源'
              : '${remote.length} 个订阅来源'
                    '${manualCount == 0 ? '' : ' · $manualCount 个手动节点'}'),
      style: theme.textTheme.labelLarge?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
    final actions = Wrap(
      spacing: 8,
      runSpacing: 2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        AckwrapIconAction(
          label: '添加订阅',
          icon: Icons.add_rounded,
          onPressed: _canWrite ? _edit : null,
        ),
        OutlinedButton.icon(
          style: ackwrapButtonStyle(context, size: AckwrapButtonSize.action),
          onPressed: canSyncAll ? () => _sync(null) : null,
          icon: const Icon(Icons.refresh_rounded, size: 14),
          label: const Text('同步所有订阅'),
        ),
        OutlinedButton.icon(
          style: ackwrapButtonStyle(context, size: AckwrapButtonSize.action),
          onPressed: _canWrite ? _openImport : null,
          icon: const Icon(Icons.upload_outlined, size: 14),
          label: const Text('本地订阅导入'),
        ),
        AckwrapIconAction(
          label: '刷新订阅',
          icon: Icons.refresh,
          onPressed: _loading ? null : _refresh,
        ),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(
          builder: (context, constraints) =>
              constraints.maxWidth < MediaQuery.textScalerOf(context).scale(620)
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [status, actions],
                )
              : Row(
                  children: [
                    Expanded(child: status),
                    actions,
                  ],
                ),
        ),
        const SizedBox(height: 4),
        Expanded(
          child: SourceListPanel(
            resource: '订阅',
            emptyMessage: '还没有订阅。可添加外部订阅或从本地导入节点。',
            emptyIcon: Icons.rss_feed,
            loading: _loading,
            readFailed: _readFailed,
            onRetry: _refresh,
            list: remote.isNotEmpty ? _buildList(remote) : null,
          ),
        ),
      ],
    );
  }

  Widget _buildList(List<DesktopSubscription> items) {
    Key key(int index) => ValueKey('subscription-${items[index].id}');
    _SubscriptionRow row(int index) {
      final item = items[index];
      final canManage = _canManage(item);
      return _SubscriptionRow(
        key: key(index),
        item: item,
        awaitingSync: _awaitingSync.containsKey(item.id),
        onSync: canManage ? () => _sync(item.id) : null,
        onEdit: canManage ? () => _edit(item) : null,
        onDelete: canManage ? () => _delete(item) : null,
      );
    }

    return AckwrapTable(
      columns: const [
        ('名称', 20),
        ('订阅链接', 11),
        ('节点', 7),
        ('流量 / 到期', 19),
        ('最后同步', 14),
        ('同步周期', 16),
        ('状态', 12),
        ('操作', 19),
      ],
      minimumWidth: 708,
      rowKey: key,
      rowCount: items.length,
      cells: (_, index) => row(index).cells(),
      compactRow: (_, index) => row(index),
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
    if (awaitingSync && item.syncStatus != 'syncing') {
      return const AckwrapStatusPill(label: '已提交', icon: Icons.schedule);
    }
    return switch (item.syncStatus) {
      'syncing' => AckwrapStatusPill(
        label: '同步中 ${item.syncProgress.clamp(0, 100).round()}%',
        icon: Icons.sync,
        highlight: true,
      ),
      'failed' => const AckwrapStatusPill(
        label: '同步失败',
        icon: Icons.error_outline,
        isError: true,
      ),
      'updated' when item.lastSync != null => const AckwrapStatusPill(
        label: '已同步',
        icon: Icons.check_circle_outline,
        highlight: true,
      ),
      'updated' ||
      'idle' ||
      'pending' => const AckwrapStatusPill(label: '待同步', icon: Icons.schedule),
      _ => const AckwrapStatusPill(label: '状态未知', icon: Icons.info_outline),
    };
  }

  LibrarySubscription? get _details =>
      item is LibrarySubscription ? item as LibrarySubscription : null;
  String get _name => sourceLabel(item.name, '未命名订阅');

  List<Widget> cells() {
    final details = _details;
    return [
      AckwrapTableText(_name, strong: true),
      const AckwrapTableText('已隐藏'),
      Text('${item.nodeCount}'),
      AckwrapTableText(
        details == null ? '—' : _subscriptionUsage(details) ?? '—',
      ),
      AckwrapTableText(_lastSyncLabel(item.lastSync)),
      AckwrapTableText(details == null ? '—' : _scheduleLabel(details.options)),
      Align(alignment: Alignment.centerLeft, child: _status()),
      Wrap(spacing: 4, runSpacing: 4, children: _actions()),
    ];
  }

  List<Widget> _actions() => [
    AckwrapIconAction(
      label: '同步订阅',
      icon: Icons.sync,
      onPressed: onSync,
      size: AckwrapButtonSize.row,
    ),
    AckwrapIconAction(
      label: '编辑订阅',
      icon: Icons.edit_outlined,
      onPressed: onEdit,
      size: AckwrapButtonSize.row,
    ),
    AckwrapIconAction(
      label: '删除订阅',
      icon: Icons.delete_outline,
      onPressed: onDelete,
      size: AckwrapButtonSize.row,
      variant: AckwrapButtonVariant.dangerAction,
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final details = _details;
    final subtitle =
        '${item.nodeCount} 个节点'
        '${details == null ? '' : ' · ${_scheduleLabel(details.options)}'}'
        ' · ${_lastSyncLabel(item.lastSync)}';
    return SourceRow(
      title: _name,
      subtitle: subtitle,
      detail: details == null ? null : _subscriptionUsage(details),
      icon: Icons.rss_feed,
      status: _status(),
      actions: _actions(),
    );
  }
}

String _scheduleLabel(LibrarySubscriptionOptions options) {
  final time = LibrarySubscriptionOptions.isClockTime(options.time)
      ? options.time
      : '时间未设置';
  return switch (options.mode) {
    SubscriptionSyncMode.off => '自动同步关闭',
    SubscriptionSyncMode.daily => '每天 $time',
    SubscriptionSyncMode.weekly =>
      '每周${subscriptionWeekdays[options.day.clamp(1, 7) - 1].substring(1)} $time',
    SubscriptionSyncMode.monthly => '每月 ${options.day.clamp(1, 31)} 日 $time',
  };
}

String? _subscriptionUsage(LibrarySubscription item) {
  String gib(int bytes) => (bytes / (1 << 30)).toStringAsFixed(1);
  final expiry = item.expiresAt?.toLocal();
  final fields = [
    if (item.trafficTotalBytes > 0 && item.trafficUsedBytes >= 0)
      '流量 ${gib(item.trafficUsedBytes)} / ${gib(item.trafficTotalBytes)} GiB',
    if (expiry != null) '到期 ${expiry.year}/${expiry.month}/${expiry.day}',
  ];
  return fields.isEmpty ? null : fields.join(' · ');
}

String _lastSyncLabel(DateTime? time) {
  if (time == null) return '尚无同步记录';
  final local = time.toLocal();
  String twoDigits(int value) => value.toString().padLeft(2, '0');
  return '最近同步 ${twoDigits(local.month)}/${twoDigits(local.day)} '
      '${twoDigits(local.hour)}:${twoDigits(local.minute)}';
}
