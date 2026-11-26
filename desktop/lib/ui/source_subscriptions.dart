import 'dart:async';

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';

import '../library_options_api.dart';
import '../management_api.dart';
import 'source_filter_rules.dart';
import 'source_import_dialog.dart';
import 'source_subscription_dialog.dart';
import 'source_widgets.dart';

part 'source_subscription_rows.dart';

class SourceSubscriptions extends StatefulWidget {
  const SourceSubscriptions({
    super.key,
    required this.api,
    required this.active,
    required this.refreshRevision,
    this.optionsApi,
    this.onOpenNodes,
  });

  final LibraryApi api;
  final LibraryOptionsApi? optionsApi;
  final bool active;
  final int refreshRevision;
  final ValueChanged<int>? onOpenNodes;

  @override
  State<SourceSubscriptions> createState() => _SourceSubscriptionsState();
}

class _SourceSubscriptionsState extends State<SourceSubscriptions> {
  static const _pollInterval = Duration(seconds: 2);
  static const _maxFollowUps = 5;
  final _dialogs = SourceDialogScope();
  final _addFocus = FocusNode(debugLabel: 'Add subscription');
  final _awaitingSync = <int, (String, DateTime?)>{};

  List<DesktopSubscription>? _items;
  List<LibraryUserAgent>? _userAgents;
  bool _presetsUnavailable = false;
  int _presetReadVersion = 0;
  bool _loading = true;
  bool _readFailed = false;
  int _readVersion = 0;
  int _followUps = 0;
  int _filterRefresh = 0;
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
    final changedApi = !identical(oldWidget.api, widget.api);
    if (changedApi) {
      _readVersion++;
      _items = null;
      _action = null;
      _awaitingSync.clear();
      _followUps = 0;
    }
    if (changedApi || (oldWidget.active && !widget.active)) _dialogs.dispose();
    if (!widget.active) {
      _poll?.cancel();
    } else if (changedApi ||
        !oldWidget.active ||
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
    _addFocus.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    await Future.wait([_load(), if (_userAgents == null) _loadUserAgents()]);
  }

  void _refreshPage() {
    setState(() => _filterRefresh++);
    unawaited(_refresh());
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

  bool _canClearLocal(DesktopSubscription item) =>
      _canWrite && !_readFailed && item.isManual && item.nodeCount > 0;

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
    bool Function()? isConfirmed,
  }) async {
    if (!_canWrite) return;
    final api = widget.api;
    setState(() => _action = working);
    try {
      await request();
      if (!mounted || !identical(api, widget.api)) return;
      if (onAccepted != null) setState(onAccepted);
      if (isConfirmed == null) {
        AckwrapToastHost.show(context, success, kind: AckwrapToastKind.success);
      }
      if (widget.active) await _load();
      if (isConfirmed != null &&
          mounted &&
          widget.active &&
          identical(api, widget.api)) {
        if (_readFailed || !isConfirmed()) {
          AckwrapToastHost.show(context, failure, kind: AckwrapToastKind.error);
        } else {
          AckwrapToastHost.show(
            context,
            success,
            kind: AckwrapToastKind.success,
          );
        }
      }
    } catch (_) {
      if (mounted && identical(api, widget.api)) {
        AckwrapToastHost.show(context, failure, kind: AckwrapToastKind.error);
      }
    } finally {
      if (mounted && identical(api, widget.api)) {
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
      dismissible: true,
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
    final api = widget.api;
    final result = await _dialogs.show<NodeImportResult>(
      context,
      (context) => SourceImportDialog(
        api: api,
        canUse: () => mounted && widget.active && identical(api, widget.api),
      ),
      dismissible: true,
    );
    if (!mounted || !widget.active || !identical(api, widget.api)) return;
    if (result == null) {
      _schedulePoll();
      return;
    }
    await _load();
    if (!mounted || !widget.active || !identical(api, widget.api)) return;
    final source = _find(result.subscriptionId);
    final readBack =
        !_readFailed &&
        source != null &&
        source.isManual &&
        source.nodeCount > 0;
    AckwrapToastHost.show(
      context,
      !readBack
          ? '后端已接收导入，但未能读回本地节点源，请刷新核对。'
          : '已导入 ${result.imported} 个节点到手动节点库。'
                '${result.hasWarning ? '部分自动分组未完成。' : ''}',
      kind: readBack ? AckwrapToastKind.success : AckwrapToastKind.error,
    );
  }

  Future<void> _delete(DesktopSubscription item) async {
    final local = item.isManual;
    if (local ? !_canClearLocal(item) : !_canManage(item)) return;
    final api = widget.api;
    _poll?.cancel();
    final confirmed = await _dialogs.show<bool>(
      context,
      (context) => AckwrapDialog(
        size: AckwrapDialogSize.small,
        title: Text(local ? '清空本地节点？' : '删除订阅？'),
        content: Text(
          local
              ? '将删除本地节点源中的所有节点，保留来源本身。此操作不可撤销。'
              : '将删除「${sourceLabel(item.name, '此订阅')}」及其节点。此操作不可撤销。',
        ),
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
            child: Text(local ? '确认清空' : '确认删除'),
          ),
        ],
      ),
    );
    if (!mounted || !identical(api, widget.api)) return;
    _schedulePoll();
    if (confirmed != true || !widget.active) return;
    final existing = _find(item.id);
    if (existing == null ||
        (local ? !_canClearLocal(existing) : !_canManage(existing))) {
      AckwrapToastHost.show(
        context,
        '订阅状态已变化，请刷新后重试。',
        kind: AckwrapToastKind.error,
      );
      return;
    }
    await _write(
      working: local ? '正在清空本地节点…' : '正在删除订阅…',
      success: local ? '本地节点已清空。' : '订阅已删除。',
      failure: local ? '无法确认本地节点清空，请刷新后核对。' : '无法删除订阅，请重试。',
      request: () => local
          ? api.clearLocalSubscription(item.id)
          : api.deleteSubscription(item.id),
      isConfirmed: local
          ? () {
              final current = _find(item.id);
              return current != null &&
                  current.isManual &&
                  current.nodeCount == 0;
            }
          : null,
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
    final t = AckwrapTokens.of(context);
    final width = MediaQuery.sizeOf(context).width;
    final narrow = width < 640;
    final inset = width >= 1024
        ? 28.0
        : narrow
        ? 16.0
        : 24.0;
    final items = _items ?? const <DesktopSubscription>[];
    final remote = items.where((item) => !item.isManual).toList();
    final manualCount =
        items.where((item) => item.isManual).firstOrNull?.nodeCount ?? 0;
    final canSyncAll =
        _canWrite &&
        !_readFailed &&
        remote.isNotEmpty &&
        remote.every(_isAvailable);
    final status = Tooltip(
      message:
          '${remote.length} 个订阅来源'
          '${manualCount == 0 ? '' : ' · $manualCount 个手动节点'}',
      child: Text(
        _action ?? '管理外部订阅源，用于从第三方订阅同步节点',
        style: theme.textTheme.bodySmall?.copyWith(
          color: t.secondary,
          fontSize: 14,
          height: 10 / 7,
        ),
      ),
    );
    Widget action(String label, IconData icon, VoidCallback? onPressed) =>
        OutlinedButton(
          style: ackwrapButtonStyle(context, size: AckwrapButtonSize.action)
              .copyWith(
                minimumSize: WidgetStatePropertyAll(
                  Size(125, t.controlHeight(32)),
                ),
                padding: const WidgetStatePropertyAll(
                  EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                ),
              ),
          onPressed: onPressed,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 6,
            children: [Icon(icon, size: 15), Text(label)],
          ),
        );
    final actions = Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        AckwrapIconAction(
          label: '添加订阅',
          icon: Icons.add_rounded,
          width: 43,
          iconSize: 17,
          focusNode: _addFocus,
          onPressed: _canWrite
              ? () {
                  _addFocus.requestFocus();
                  unawaited(_edit());
                }
              : null,
        ),
        action(
          '同步所有订阅',
          Icons.refresh_rounded,
          canSyncAll ? () => _sync(null) : null,
        ),
        action('本地订阅导入', Icons.upload_outlined, _canWrite ? _openImport : null),
      ],
    );
    return SingleChildScrollView(
      key: const PageStorageKey('subscriptions-scroll'),
      padding: EdgeInsets.fromLTRB(
        inset,
        narrow ? 16 : 20,
        inset + (narrow ? 15 : 0),
        24,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    '订阅管理',
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontSize: narrow ? 23 : 26,
                    ),
                  ),
                ),
              ),
              AckwrapIconAction(
                label: '刷新订阅',
                icon: Icons.refresh,
                variant: AckwrapButtonVariant.ghost,
                onPressed: _loading ? null : _refreshPage,
              ),
            ],
          ),
          const SizedBox(height: 24),
          Card(
            key: const ValueKey('subscription-sources-card'),
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(21),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 16,
                children: [
                  LayoutBuilder(
                    builder: (context, constraints) =>
                        constraints.maxWidth <
                            MediaQuery.textScalerOf(context).scale(620)
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            spacing: 12,
                            children: [status, actions],
                          )
                        : Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            spacing: 12,
                            children: [
                              Expanded(child: status),
                              actions,
                            ],
                          ),
                  ),
                  if (_readFailed)
                    AckwrapNotice(
                      message: items.isEmpty ? '无法读取订阅。' : '无法读取最新订阅，以下为上次结果。',
                      isError: true,
                      actionLabel: '重试',
                      onAction: _refresh,
                    ),
                  if (_loading && items.isNotEmpty)
                    const LinearProgressIndicator(
                      minHeight: 2,
                      semanticsLabel: '正在更新订阅',
                    ),
                  if (items.isNotEmpty || !_readFailed)
                    _buildList(items, narrow: narrow),
                ],
              ),
            ),
          ),
          if (widget.optionsApi case final options?) ...[
            const SizedBox(height: 16),
            SourceFilterRules(
              key: ObjectKey(options.nodeFilters),
              api: options.nodeFilters,
              active: widget.active,
              refreshRevision: widget.refreshRevision + _filterRefresh,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildList(List<DesktopSubscription> items, {required bool narrow}) {
    Key key(int index) => ValueKey('subscription-${items[index].id}');
    _SubscriptionRow row(int index) {
      final item = items[index];
      final canManage = _canManage(item);
      return _SubscriptionRow(
        key: key(index),
        item: item,
        awaitingSync: _awaitingSync.containsKey(item.id),
        onViewNodes:
            widget.active &&
                widget.optionsApi != null &&
                widget.onOpenNodes != null &&
                item.nodeCount > 0
            ? () => widget.onOpenNodes!(item.id)
            : null,
        onSync: canManage ? () => _sync(item.id) : null,
        onEdit: canManage ? () => _edit(item) : null,
        onDelete: canManage || _canClearLocal(item)
            ? () => _delete(item)
            : null,
      );
    }

    return AckwrapTable(
      columns: const [
        ('名称', 154),
        ('订阅链接', 174),
        ('节点数', 70),
        ('流量使用', 120),
        ('到期时间', 84),
        ('最后同步', 84),
        ('同步周期', 139),
        ('状态', 101),
        ('操作', 174),
      ],
      minimumWidth: _subscriptionTableWidth,
      cardViewportWidth: 640,
      outlined: true,
      shrinkWrap: true,
      cellInset: 12,
      rowKey: key,
      rowCount: items.length,
      cells: (context, index) => row(index).cells(context),
      compactRow: (_, index) => row(index),
      empty: Padding(
        padding: EdgeInsets.symmetric(vertical: narrow ? 24 : 56),
        child: Center(child: Text(_loading ? '正在读取订阅…' : '暂无订阅')),
      ),
    );
  }
}
