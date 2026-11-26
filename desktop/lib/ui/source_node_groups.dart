import 'dart:async';

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';

import '../library_options_api.dart';
import '../node_groups_api.dart';
import 'source_group_dialogs.dart';
import 'source_group_members.dart';
import 'source_group_widgets.dart';
import 'source_widgets.dart';

class SourceNodeGroups extends StatefulWidget {
  const SourceNodeGroups({
    super.key,
    required this.options,
    required this.active,
    required this.revision,
  });

  final LibraryOptionsApi options;
  final bool active;
  final int revision;

  @override
  State<SourceNodeGroups> createState() => _SourceNodeGroupsState();
}

class _SourceNodeGroupsState extends State<SourceNodeGroups> {
  static const _directText = '固定 DIRECT 出站，不经过代理，不参与节点筛选或自动测速';
  static const _columns = [
    ('', 43),
    ('名称', 148),
    ('类型', 56),
    ('协议限制', 84),
    ('订阅限制', 154),
    ('包含关键词', 98),
    ('排除关键词', 98),
    ('匹配节点', 84),
    ('状态', 84),
    ('操作', 271),
  ];
  final _dialogs = SourceDialogScope();
  final _selected = <int>{};
  final _groups = <NodeGroup>[];
  LibraryNodeFacets? _facets;
  int _read = 0;
  int _offset = 0;
  int _size = 25;
  bool _loading = true;
  bool _failed = false;
  bool _facetsFailed = false;
  bool _needsRefresh = false;

  @override
  void initState() {
    super.initState();
    if (widget.active) unawaited(_load());
  }

  @override
  void didUpdateWidget(SourceNodeGroups oldWidget) {
    super.didUpdateWidget(oldWidget);
    final changed = !identical(oldWidget.options, widget.options);
    if (changed) {
      _groups.clear();
      _facets = null;
      _selected.clear();
      _offset = 0;
    }
    if (changed || (!widget.active && oldWidget.active)) {
      _read++;
      _dialogs.dispose();
    }
    if (widget.active &&
        (!oldWidget.active ||
            changed ||
            oldWidget.revision != widget.revision)) {
      if (_dialogs.isOpen) {
        _needsRefresh = true;
      } else {
        unawaited(_load());
      }
    }
  }

  @override
  void dispose() {
    _dialogs.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (!widget.active) return;
    final api = widget.options;
    final version = ++_read;
    setState(() {
      _needsRefresh = false;
      _loading = true;
      _failed = false;
      _facetsFailed = false;
    });
    final groups = api.nodeGroups.list().then<List<NodeGroup>?>(
      (items) => items,
      onError: (Object _) => null,
    );
    final facets = api.getNodeFacets().then<LibraryNodeFacets?>(
      (value) => value,
      onError: (Object _) => null,
    );
    final items = await groups;
    final choices = await facets;
    if (!mounted || version != _read) return;
    setState(() {
      _loading = false;
      _failed = items == null;
      _facetsFailed = choices == null;
      if (choices != null) _facets = choices;
      if (items != null) {
        _groups
          ..clear()
          ..addAll(items);
        _selected.retainAll(items.map((group) => group.id));
        if (_offset >= items.length) {
          _offset = items.isEmpty ? 0 : (items.length - 1) ~/ _size * _size;
        }
      }
    });
  }

  bool get _canChange =>
      widget.active && !_loading && !_failed && !_dialogs.isOpen;
  List<LibraryNodeFacet> get _subscriptions =>
      _facets?.subscriptions ?? const [];

  Future<void> _open(
    WidgetBuilder builder, {
    String? success,
    bool dismissible = true,
  }) async {
    if (!widget.active || _dialogs.isOpen) return;
    final api = widget.options;
    final saved = await _dialogs.show<bool>(
      context,
      builder,
      dismissible: dismissible,
    );
    if (!mounted || !identical(api, widget.options) || !widget.active) return;
    if (saved == true && success != null) {
      AckwrapToastHost.show(context, success, kind: AckwrapToastKind.success);
      await _load();
    } else if (_needsRefresh) {
      await _load();
    }
  }

  void _edit([NodeGroup? group]) {
    if (!_canChange ||
        _facets == null ||
        _facetsFailed ||
        (group != null && (!group.editable || !_groups.contains(group)))) {
      return;
    }
    final options = widget.options;
    unawaited(
      _open(
        (_) => SourceGroupEditor(
          original: group,
          facets: _facets!,
          save: (draft) => options.nodeGroups.save(draft, original: group),
          openPicker: (context, selected, onChanged) async {
            await _dialogs.show<void>(
              context,
              (_) => SourceGroupPicker(
                options: options,
                selected: selected,
                onChanged: onChanged,
              ),
              nested: true,
              dismissible: true,
            );
          },
        ),
        success: group == null ? '节点组已创建。' : '节点组已更新。',
      ),
    );
  }

  void _quick() {
    final facets = _facets;
    if (!_canChange || facets == null || _facetsFailed) return;
    final api = widget.options.nodeGroups;
    unawaited(
      _open(
        (_) => SourceGroupQuick(facets: facets, save: api.quickSetup),
        success: '节点组已同步。',
      ),
    );
  }

  void _details(NodeGroup group) {
    final api = widget.options.nodeGroups;
    unawaited(
      _open(
        (_) => SourceGroupDetails(
          group: group,
          subscriptions: _subscriptions,
          api: api,
        ),
      ),
    );
  }

  void _remove({NodeGroup? group}) {
    if (!_canChange) return;
    final ids = group == null ? Set<int>.of(_selected) : {group.id};
    final valid = _groups.map((group) => group.id).toSet();
    if (ids.isEmpty || !valid.containsAll(ids)) return;
    final api = widget.options.nodeGroups;
    unawaited(
      _open(
        (_) => SourceGroupDelete(
          message: group == null
              ? '确定删除选中的 ${ids.length} 个节点组吗？'
              : '确定删除节点组「${group.values.name}」吗？',
          save: () => api.remove(ids, batch: group == null),
        ),
        success: group == null ? '已删除 ${ids.length} 个节点组。' : '节点组已删除。',
        dismissible: false,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context);
    final page = _groups.skip(_offset).take(_size).toList(growable: false);
    final currentIds = page.map((group) => group.id).toSet();
    final all = currentIds.isNotEmpty && _selected.containsAll(currentIds);
    final partial = _selected.any(currentIds.contains);
    final canEdit = _canChange && _facets != null && !_facetsFailed;
    Widget selectPage({bool caption = false}) => SourceGroupCheck(
      label: '选择当前页',
      value: all || !partial ? all : null,
      caption: caption,
      onChanged: !_canChange || page.isEmpty
          ? null
          : () => setState(() {
              if (all) {
                _selected.removeAll(currentIds);
              } else {
                _selected.addAll(currentIds);
              }
            }),
    );

    Widget select(NodeGroup group, {bool card = false}) => SourceGroupCheck(
      label: '选择 ${group.values.name}',
      value: _selected.contains(group.id),
      large: card,
      onChanged: !_canChange
          ? null
          : () => setState(() {
              if (!_selected.remove(group.id)) _selected.add(group.id);
            }),
    );

    List<Widget> rowActions(NodeGroup group) => [
      SourceGroupButton(
        '详情',
        width: 64,
        icon: Icons.visibility_outlined,
        onPressed: widget.active ? () => _details(group) : null,
      ),
      SourceGroupButton(
        '编辑',
        width: 64,
        icon: Icons.edit_outlined,
        onPressed: canEdit && group.editable ? () => _edit(group) : null,
      ),
      SourceGroupButton(
        '删除',
        width: 64,
        icon: Icons.delete_outline,
        onPressed: _canChange ? () => _remove(group: group) : null,
      ),
    ];

    return Column(
      key: const ValueKey('node-groups-panel'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: [
        OverflowBar(
          alignment: MainAxisAlignment.spaceBetween,
          spacing: 8,
          overflowSpacing: 8,
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: Text(
                '默认按地域自动分组，新增节点、导入和订阅更新后自动归组；支持自定义节点组',
                style: theme.textTheme.bodyMedium?.copyWith(color: t.secondary),
              ),
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (_selected.isNotEmpty)
                  SourceGroupButton(
                    '批量删除',
                    width: 98,
                    icon: Icons.delete_outline,
                    onPressed: _canChange ? _remove : null,
                  ),
                SourceGroupButton(
                  '智能快速配置',
                  width: 124,
                  icon: Icons.bolt_outlined,
                  onPressed: canEdit ? _quick : null,
                ),
                SourceGroupButton(
                  '新增节点组',
                  width: 111,
                  icon: Icons.add,
                  onPressed: canEdit ? _edit : null,
                ),
              ],
            ),
          ],
        ),
        if (_loading && _groups.isEmpty)
          const AckwrapEmptyState(message: '正在读取节点分组…', loading: true),
        if (_failed || _facetsFailed)
          AckwrapNotice(
            message: _failed ? '无法读取最新节点分组。' : '无法读取协议和订阅范围。',
            isError: true,
            actionLabel: '重试',
            onAction: _loading ? null : _load,
          ),
        AckwrapTable(
          key: const ValueKey('node-groups-table'),
          columns: _columns,
          rowCount: page.length + 1,
          minimumWidth: 1120,
          minimumRowHeight: 34,
          cardViewportWidth: 640,
          shrinkWrap: true,
          cellInset: 12,
          outlined: true,
          outlineRadius: BorderRadius.circular(t.radiusMedium),
          firstHeading: selectPage(),
          cardHeading: selectPage(caption: true),
          selected: (index) =>
              index > 0 && _selected.contains(page[index - 1].id),
          rowKey: (index) => ValueKey(index == 0 ? 0 : page[index - 1].id),
          cells: (context, index) {
            if (index == 0) {
              return [
                const SourceGroupCheck(label: '全球直连为固定内置组，不能删除', value: false),
                const _BuiltinGroupTitle(),
                const Text('直连'),
                const AckwrapTableSpan(
                  columns: 4,
                  child: AckwrapTableText(_directText),
                ),
                const Text('—'),
                const Text('始终启用'),
                Text('固定内置组', style: TextStyle(color: t.tertiary)),
              ];
            }
            final group = page[index - 1];
            return [
              select(group),
              Padding(
                padding: const EdgeInsetsDirectional.only(start: 24),
                child: AckwrapTableText(group.values.name),
              ),
              for (final (_, text) in _fields(group)) AckwrapTableText(text),
              Wrap(spacing: 8, runSpacing: 6, children: rowActions(group)),
            ];
          },
          compactRow: (context, index) {
            if (index == 0) {
              return const AckwrapTableCard(
                title: '全球直连　内置',
                leading: Icon(Icons.language_outlined, size: 16),
                trailing: SourceGroupCheck(
                  label: '全球直连为固定内置组，不能删除',
                  value: false,
                  large: true,
                ),
                fields: [
                  AckwrapTableField('类型', Text('直连')),
                  AckwrapTableField('节点筛选', Text(_directText)),
                  AckwrapFormColumns(
                    columns: 2,
                    minViewportWidth: 0,
                    minColumnWidth: 80,
                    children: [
                      AckwrapTableField('匹配节点', Text('—')),
                      AckwrapTableField('状态', Text('始终启用')),
                    ],
                  ),
                ],
                actions: [Text('固定内置组')],
              );
            }
            final group = page[index - 1];
            return AckwrapTableCard(
              key: ValueKey(group.id),
              title: group.values.name,
              selected: _selected.contains(group.id),
              trailing: select(group, card: true),
              fields: [
                AckwrapFormColumns(
                  columns: 2,
                  minViewportWidth: 0,
                  minColumnWidth: 85,
                  columnGap: 16,
                  children: [
                    for (final (label, text) in _fields(group))
                      AckwrapTableField(label, Text(text)),
                  ],
                ),
              ],
              actions: rowActions(group),
            );
          },
        ),
        AckwrapPagination(
          pageSizeKey: const ValueKey('node-groups-page-size'),
          webSpacing: true,
          offset: _offset,
          pageSize: _size,
          total: _groups.length,
          onOffsetChanged: _canChange
              ? (next) => setState(() => _offset = next)
              : null,
          onPageSizeChanged: _canChange
              ? (next) => setState(() {
                  _offset = 0;
                  _size = next;
                })
              : null,
        ),
      ],
    );
  }

  List<(String, String)> _fields(NodeGroup group) {
    final data = group.values;
    return [
      ('类型', data.kind.label),
      ('协议限制', data.protocols.isEmpty ? '全部' : data.protocols.join(',')),
      ('订阅限制', groupSubscriptionLabel(data.subscriptions, _subscriptions)),
      ('包含关键词', data.include.isEmpty ? '-' : data.include),
      ('排除关键词', data.exclude.isEmpty ? '-' : data.exclude),
      ('匹配节点', '${group.count} 个'),
      ('状态', data.enabled ? '启用' : '停用'),
    ];
  }
}

class _BuiltinGroupTitle extends StatelessWidget {
  const _BuiltinGroupTitle();

  @override
  Widget build(BuildContext context) => Row(
    spacing: 7,
    children: [
      const Icon(Icons.language_outlined, size: 16),
      const Flexible(
        child: Text('全球直连', softWrap: false, overflow: TextOverflow.ellipsis),
      ),
      Text(
        '内置',
        style: TextStyle(
          fontSize: 10,
          color: AckwrapTokens.of(context).tertiary,
        ),
      ),
    ],
  );
}
