import 'dart:io' show InternetAddress;

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ackwrap_api.dart' show ApiException;
import '../library_options_api.dart';
import '../management_api.dart' show DesktopNodePage;
import '../node_entries_api.dart';
import 'advanced_tool_widgets.dart';
import 'source_widgets.dart';

part 'node_entry_editor.dart';

class NodeEntriesPage extends StatefulWidget {
  const NodeEntriesPage({
    super.key,
    required this.api,
    required this.library,
    required this.refreshRevision,
  });

  final NodeEntriesApi api;
  final LibraryOptionsApi library;
  final int refreshRevision;

  @override
  State<NodeEntriesPage> createState() => _NodeEntriesPageState();
}

class _NodeEntriesPageState extends State<NodeEntriesPage> {
  final _dialogs = SourceDialogScope();
  late Future<List<NodeEntry>> _entries = widget.api.list();
  bool _copying = false;
  bool _active() => mounted;

  @override
  void didUpdateWidget(NodeEntriesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshRevision != widget.refreshRevision) {
      _entries = widget.api.list();
    }
  }

  @override
  void dispose() {
    _dialogs.dispose();
    super.dispose();
  }

  void _reload() {
    final pending = widget.api.list();
    setState(() {
      _entries = pending;
    });
  }

  void _changed(String message) {
    _reload();
    AckwrapToastHost.show(context, message, kind: AckwrapToastKind.success);
  }

  Future<void> _edit([NodeEntry? entry]) async {
    final result = await _dialogs.show<NodeEntry>(
      context,
      (_) => _NodeEntryEditor(
        api: widget.api,
        library: widget.library,
        dialogs: _dialogs,
        active: _active,
        entry: entry,
      ),
    );
    if (mounted && result != null) {
      _changed(entry == null ? '节点入口已创建。' : '节点入口已更新。');
    }
  }

  Future<void> _delete(NodeEntry entry) async {
    final confirmed = await _dialogs.show<bool>(
      context,
      (_) => AdvancedEditDialog<bool>(
        title: '删除节点入口？',
        label: '删除',
        variant: AckwrapButtonVariant.danger,
        size: AckwrapDialogSize.small,
        active: _active,
        content: (_) => Text('删除「${entry.name}」后，对应的代理端口将停止监听。'),
        submit: () async {
          await widget.api.remove(entry.id);
          return true;
        },
      ),
    );
    if (mounted && confirmed == true) _changed('节点入口已删除。');
  }

  Future<void> _copy(NodeEntry entry) async {
    if (_copying) return;
    setState(() => _copying = true);
    try {
      final link = await widget.api.share(entry.id);
      if (!mounted) return;
      await Clipboard.setData(ClipboardData(text: link));
      if (mounted) {
        AckwrapToastHost.show(
          context,
          '代理链接已复制。',
          kind: AckwrapToastKind.success,
        );
      }
    } catch (error) {
      if (mounted) {
        AckwrapToastHost.show(
          context,
          '复制失败：${advancedToolError(error)}',
          kind: AckwrapToastKind.error,
        );
      }
    } finally {
      if (mounted) setState(() => _copying = false);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _entries,
    builder: (context, snapshot) {
      final items = snapshot.data ?? const <NodeEntry>[];
      final loading = snapshot.connectionState != ConnectionState.done;
      return AdvancedToolScroll(
        key: const ValueKey('node-entries-page'),
        children: [
          AdvancedToolSection(
            title: '入口列表',
            description: '每个 Mixed 端口固定连接一个节点。',
            actions: [
              AckwrapActionButton(
                label: '刷新列表',
                icon: Icons.refresh_rounded,
                onPressed: loading ? null : _reload,
              ),
              AckwrapActionButton(
                label: '添加入口',
                icon: Icons.add_rounded,
                variant: AckwrapButtonVariant.primary,
                onPressed: loading || snapshot.hasError ? null : _edit,
              ),
            ],
            child: snapshot.hasError
                ? AckwrapNotice(
                    message: '读取节点入口失败：${advancedToolError(snapshot.error)}',
                    isError: true,
                  )
                : items.isEmpty
                ? AckwrapEmptyState(
                    icon: Icons.settings_input_antenna_rounded,
                    message: loading
                        ? '正在读取节点入口…'
                        : '暂无节点入口，添加后可为目标节点分配 Mixed 端口。',
                    loading: loading,
                  )
                : AckwrapTable(
                    columns: const [
                      ('名称 / 状态', 2),
                      ('目标节点', 3),
                      ('代理入口', 2),
                      ('认证', 1),
                      ('操作', 2),
                    ],
                    rowCount: items.length,
                    minimumWidth: 710,
                    shrinkWrap: true,
                    cells: (_, index) {
                      final item = items[index];
                      return [
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            AckwrapTableText(item.name, strong: true),
                            _entryStatus(item),
                          ],
                        ),
                        _targetLabel(item),
                        AckwrapTableText(
                          '${item.inboundType.toUpperCase()} · ${item.address}',
                        ),
                        AckwrapTableText(item.hasPassword ? '已配置' : '无认证'),
                        Wrap(
                          alignment: WrapAlignment.end,
                          spacing: 4,
                          runSpacing: 4,
                          children: _actions(item, loading),
                        ),
                      ];
                    },
                    compactRow: (_, index) {
                      final item = items[index];
                      return AckwrapTableCard(
                        title: item.name,
                        trailing: _entryStatus(item),
                        fields: [
                          AckwrapTableField('目标节点', _targetLabel(item)),
                          AckwrapTableField(
                            '代理入口',
                            Text(
                              '${item.inboundType.toUpperCase()} · ${item.address}',
                            ),
                          ),
                          AckwrapTableField(
                            '认证',
                            Text(item.hasPassword ? '已配置' : '无认证'),
                          ),
                        ],
                        actions: _actions(item, loading),
                      );
                    },
                  ),
          ),
        ],
      );
    },
  );

  Widget _entryStatus(NodeEntry item) => AckwrapStatusPill(
    label: !item.targetAvailable
        ? '目标失效'
        : item.enabled
        ? '已启用'
        : '已停用',
    highlight: item.targetAvailable && item.enabled,
    isError: !item.targetAvailable,
  );

  Widget _targetLabel(NodeEntry item) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      AckwrapTableText(item.target.name),
      AckwrapTableText(
        [
          if (item.target.protocol.isNotEmpty) item.target.protocol,
          item.target.source,
        ].join(' · '),
      ),
    ],
  );

  List<Widget> _actions(NodeEntry item, bool loading) => [
    AckwrapIconAction(
      label: '复制链接',
      icon: Icons.content_copy_rounded,
      size: AckwrapButtonSize.row,
      onPressed: loading || _copying ? null : () => _copy(item),
    ),
    AckwrapIconAction(
      label: '编辑入口',
      icon: Icons.edit_outlined,
      size: AckwrapButtonSize.row,
      onPressed: loading ? null : () => _edit(item),
    ),
    AckwrapIconAction(
      label: '删除入口',
      icon: Icons.delete_outline,
      size: AckwrapButtonSize.row,
      variant: AckwrapButtonVariant.danger,
      onPressed: loading ? null : () => _delete(item),
    ),
  ];
}
