import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ackwrap_api.dart' show ApiException;
import '../library_label.dart';
import '../library_options_api.dart';
import '../node_groups_api.dart';
import 'source_group_widgets.dart';

typedef OpenGroupPicker =
    Future<void> Function(
      BuildContext context,
      Set<String> selection,
      ValueChanged<Set<String>> onChanged,
    );

class SourceGroupEditor extends StatefulWidget {
  const SourceGroupEditor({
    super.key,
    required this.original,
    required this.facets,
    required this.save,
    required this.openPicker,
  });

  final NodeGroup? original;
  final LibraryNodeFacets facets;
  final Future<void> Function(NodeGroupDraft) save;
  final OpenGroupPicker openPicker;

  @override
  State<SourceGroupEditor> createState() => _SourceGroupEditorState();
}

class _SourceGroupEditorState extends State<SourceGroupEditor> {
  NodeGroupDraft? get _original => widget.original?.values;
  late final _name = TextEditingController(text: _original?.name);
  late final _include = TextEditingController(text: _original?.include);
  late final _exclude = TextEditingController(text: _original?.exclude);
  late final _tolerance = TextEditingController(
    text: '${_original?.tolerance ?? 100}',
  );
  late final _protocols = {...?_original?.protocols};
  late final _subscriptions = {...?_original?.subscriptions};
  late var _fixed = {...?_original?.fixedNodes};
  late var _kind = _original?.kind ?? NodeGroupKind.selector;
  late var _enabled = _original?.enabled ?? true;

  @override
  void dispose() {
    for (final controller in [_name, _include, _exclude, _tolerance]) {
      controller.dispose();
    }
    super.dispose();
  }

  void _toggle(Set<String> field, String value) => setState(() {
    if (!field.remove(value)) field.add(value);
  });

  Future<void> _save() async {
    final name = _name.text.trim();
    final include = _include.text.trim();
    final exclude = _exclude.text.trim();
    final tolerance = _kind == NodeGroupKind.urltest
        ? int.tryParse(_tolerance.text)
        : _original?.tolerance ?? 100;
    if (name.isEmpty ||
        name == '全球直连' ||
        libraryDisplayLabel(name, '') != name) {
      throw const _GroupInputError('请输入有效的节点组名称，不能使用内置组名称。');
    }
    if (libraryDisplayLabel(include, '') != include ||
        libraryDisplayLabel(exclude, '') != exclude) {
      throw const _GroupInputError('关键词不能包含连接地址或凭据。');
    }
    if (tolerance == null || tolerance < 0 || tolerance > 2147483647) {
      throw const _GroupInputError('请输入有效的非负切换容差。');
    }
    await widget.save((
      name: name,
      kind: _kind,
      enabled: _enabled,
      protocols: {..._protocols},
      subscriptions: {..._subscriptions},
      include: include,
      exclude: exclude,
      fixedNodes: {..._fixed},
      tolerance: tolerance,
    ));
  }

  @override
  Widget build(BuildContext context) => _GroupSubmit(
    save: _save,
    failure: '无法保存节点组，请核对条件或稍后重试。',
    builder: (context, busy, error, submit) {
      final t = AckwrapTokens.of(context);
      final theme = Theme.of(context);
      return AckwrapDialog(
        panelKey: const ValueKey('node-group-editor'),
        title: Text(widget.original == null ? '新增节点组' : '编辑节点组'),
        size: AckwrapDialogSize.large,
        focusClose: true,
        reserveScrollbarSpace: true,
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 16,
          children: [
            _GroupField(
              '节点组名称',
              TextField(
                key: const ValueKey('node-group-name'),
                controller: _name,
                enabled: !busy,
                onChanged: (_) => setState(() {}),
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                decoration: const InputDecoration(hintText: '例如：香港节点、流媒体节点'),
              ),
            ),
            AckwrapFormColumns(
              columns: 2,
              minViewportWidth: 768,
              minColumnWidth: 210,
              columnGap: 16,
              rowGap: 16,
              children: [
                _GroupField(
                  '节点组类型',
                  AckwrapSelect<NodeGroupKind>(
                    fieldKey: const ValueKey('node-group-kind'),
                    showLabel: false,
                    value: _kind,
                    items: [
                      for (final kind in NodeGroupKind.values)
                        DropdownMenuItem(
                          value: kind,
                          child: Text(
                            kind.option,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: busy
                        ? null
                        : (value) {
                            if (value != null) setState(() => _kind = value);
                          },
                  ),
                ),
                Padding(
                  padding: EdgeInsets.only(
                    top: MediaQuery.sizeOf(context).width >= 768 ? 28 : 0,
                  ),
                  child: SourceGroupChoice(
                    label: '启用此节点组',
                    checked: _enabled,
                    highlight: false,
                    onChanged: busy
                        ? null
                        : () => setState(() => _enabled = !_enabled),
                  ),
                ),
              ],
            ),
            DecoratedBox(
              decoration: BoxDecoration(
                color: t.base,
                border: Border.all(color: t.line),
                borderRadius: BorderRadius.circular(t.radiusLarge),
              ),
              child: Padding(
                padding: const EdgeInsets.all(13),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final stacked =
                        constraints.maxWidth <
                        MediaQuery.textScalerOf(context).scale(550);
                    final button = SourceGroupButton(
                      '手动选择节点（已选择 ${_fixed.length} 个）',
                      width: 196,
                      onPressed: busy
                          ? null
                          : () => widget.openPicker(context, _fixed, (nodes) {
                              if (mounted) setState(() => _fixed = nodes);
                            }),
                    );
                    final text = Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 2,
                      children: [
                        const Text(
                          '指定固定节点',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          '已手动选择节点时优先使用，下面的动态筛选条件不参与匹配',
                          style: TextStyle(
                            fontSize: 11,
                            height: 1.35,
                            color: t.tertiary,
                          ),
                        ),
                      ],
                    );
                    return stacked
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            spacing: 8,
                            children: [
                              text,
                              Align(
                                alignment: AlignmentDirectional.centerEnd,
                                child: button,
                              ),
                            ],
                          )
                        : Row(
                            spacing: 8,
                            children: [
                              Expanded(child: text),
                              button,
                            ],
                          );
                  },
                ),
              ),
            ),
            if (_kind == NodeGroupKind.urltest) ...[
              DecoratedBox(
                decoration: BoxDecoration(
                  color: t.accentWash,
                  borderRadius: BorderRadius.circular(t.radiusMedium),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    '测速地址与间隔统一使用“设置 → 常规功能 → 连通性测速”。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: t.secondary,
                    ),
                  ),
                ),
              ),
              _GroupField(
                '切换容差（ms）',
                TextField(
                  key: const ValueKey('node-group-tolerance'),
                  controller: _tolerance,
                  enabled: !busy,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                ),
              ),
            ],
            _GroupRange(
              title: '协议范围',
              hint: '不选择表示允许全部协议',
              entries: widget.facets.protocols,
              selected: _protocols,
              protocol: true,
              onToggle: busy ? null : (value) => _toggle(_protocols, value),
              onClear: busy || _protocols.isEmpty
                  ? null
                  : () => setState(_protocols.clear),
            ),
            _GroupRange(
              title: '订阅范围',
              hint: '不选择表示包含全部订阅',
              entries: widget.facets.subscriptions,
              selected: _subscriptions,
              onToggle: busy ? null : (value) => _toggle(_subscriptions, value),
              onClear: busy || _subscriptions.isEmpty
                  ? null
                  : () => setState(_subscriptions.clear),
            ),
            for (final (label, key, controller, hint) in [
              (
                '包含关键词',
                'node-group-include',
                _include,
                '用 | 分隔，例如：香港|HK；留空表示全部',
              ),
              ('排除关键词', 'node-group-exclude', _exclude, '用 | 分隔，例如：过期|流量'),
            ])
              _GroupField(
                label,
                TextField(
                  key: ValueKey(key),
                  controller: controller,
                  enabled: !busy,
                  autocorrect: false,
                  enableSuggestions: false,
                  enableIMEPersonalizedLearning: false,
                  decoration: InputDecoration(hintText: hint),
                ),
              ),
          ],
        ),
        actions: [
          if (error != null) _GroupError(error),
          SourceGroupButton(
            '取消',
            onPressed: busy ? null : () => Navigator.of(context).pop(),
          ),
          SourceGroupButton(
            busy ? '正在保存…' : '保存',
            onPressed: busy || _name.text.trim().isEmpty ? null : submit,
          ),
        ],
      );
    },
  );
}

class SourceGroupQuick extends StatefulWidget {
  const SourceGroupQuick({super.key, required this.facets, required this.save});

  final LibraryNodeFacets facets;
  final Future<void> Function(Set<String>, Set<String>) save;

  @override
  State<SourceGroupQuick> createState() => _SourceGroupQuickState();
}

class _SourceGroupQuickState extends State<SourceGroupQuick> {
  final _protocols = <String>{};
  final _subscriptions = <String>{};

  Set<String> _scope(Set<String> values, List<LibraryNodeFacet> items) =>
      items.every((item) => values.contains(item.value)) ? {} : {...values};

  @override
  Widget build(BuildContext context) => _GroupSubmit(
    save: () => widget.save(
      _scope(_protocols, widget.facets.protocols),
      _scope(_subscriptions, widget.facets.subscriptions),
    ),
    failure: '快速配置失败，请刷新核对已有分组后重试。',
    builder: (context, busy, error, submit) => AckwrapDialog(
      panelKey: const ValueKey('node-group-quick'),
      title: const Text('智能快速配置'),
      focusClose: true,
      reserveScrollbarSpace: true,
      content: Column(
        spacing: 20,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _GroupRange(
            title: '按订阅筛选（不选或全选表示全部，包含未来新增订阅）',
            entries: widget.facets.subscriptions,
            selected: _subscriptions,
            quick: true,
            onToggle: busy
                ? null
                : (value) => setState(() {
                    if (!_subscriptions.remove(value)) {
                      _subscriptions.add(value);
                    }
                  }),
          ),
          _GroupRange(
            title: '按协议筛选（不选或全选表示全部）',
            entries: widget.facets.protocols,
            selected: _protocols,
            protocol: true,
            quick: true,
            onToggle: busy
                ? null
                : (value) => setState(() {
                    if (!_protocols.remove(value)) _protocols.add(value);
                  }),
          ),
        ],
      ),
      actions: [
        if (error != null) _GroupError(error),
        Tooltip(
          message: '根据地域更新匹配的分组，并补齐后端默认策略；不会从桌面发起测速。',
          child: SourceGroupButton(
            busy ? '配置中…' : '开始配置',
            width: 78,
            onPressed: busy ? null : submit,
          ),
        ),
      ],
    ),
  );
}

class SourceGroupDelete extends StatelessWidget {
  const SourceGroupDelete({
    super.key,
    required this.message,
    required this.save,
  });

  final String message;
  final Future<void> Function() save;

  @override
  Widget build(BuildContext context) => _GroupSubmit(
    save: save,
    failure: '删除失败，请刷新后重试。',
    builder: (context, busy, error, submit) {
      final theme = Theme.of(context);
      final t = AckwrapTokens.of(context);
      return Dialog(
        backgroundColor: t.elevated,
        surfaceTintColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(16),
        constraints: const BoxConstraints(minWidth: 240, maxWidth: 448),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(t.radiusLarge),
          side: BorderSide(color: t.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: IntrinsicWidth(
          key: const ValueKey('node-group-delete'),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 21,
                  vertical: 16,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 8,
                  children: [
                    Semantics(
                      header: true,
                      namesRoute: true,
                      child: Text('确认删除', style: theme.textTheme.titleLarge),
                    ),
                    Text(
                      message,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: t.secondary,
                      ),
                    ),
                    if (error != null) _GroupError(error),
                  ],
                ),
              ),
              Divider(height: 1, color: t.border),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 21,
                  vertical: 16,
                ),
                child: OverflowBar(
                  alignment: MainAxisAlignment.end,
                  spacing: 8,
                  children: [
                    SourceGroupButton(
                      '取消',
                      autofocus: true,
                      width: 60,
                      onPressed: busy
                          ? null
                          : () => Navigator.of(context).pop(),
                    ),
                    SourceGroupButton(
                      busy ? '删除中…' : '删除',
                      danger: true,
                      width: 58,
                      onPressed: busy ? null : submit,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

class _GroupField extends StatelessWidget {
  const _GroupField(this.label, this.field);
  final String label;
  final Widget field;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 12,
    children: [
      ExcludeSemantics(
        child: Text(
          label,
          style: TextStyle(
            height: 4 / 3,
            fontSize: 12,
            color: AckwrapTokens.of(context).tertiary,
          ),
        ),
      ),
      Semantics(label: label, child: field),
    ],
  );
}

class _GroupRange extends StatelessWidget {
  const _GroupRange({
    required this.title,
    required this.entries,
    required this.selected,
    required this.onToggle,
    this.hint,
    this.onClear,
    this.quick = false,
    this.protocol = false,
  });

  final String title;
  final String? hint;
  final List<LibraryNodeFacet> entries;
  final Set<String> selected;
  final ValueChanged<String>? onToggle;
  final VoidCallback? onClear;
  final bool quick, protocol;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final narrow = MediaQuery.sizeOf(context).width < 640;
    final known = entries.map((item) => item.value).toSet();
    final items = [
      ...entries,
      for (final key in selected.difference(known))
        (value: key, label: protocol ? key : '订阅 #$key', count: 0),
    ];
    final grid = AckwrapFormColumns(
      columns: protocol ? (narrow ? 2 : 3) : (narrow ? 1 : 2),
      minViewportWidth: 0,
      minColumnWidth: 82,
      columnGap: 8,
      rowGap: 8,
      children: [
        for (final entry in items)
          SourceGroupChoice(
            label: protocol && !quick ? entry.label.toUpperCase() : entry.label,
            checked: selected.contains(entry.value),
            count: quick ? null : entry.count,
            highlight: !quick,
            onChanged: onToggle == null ? null : () => onToggle!(entry.value),
          ),
      ],
    );
    return Column(
      spacing: quick ? 4 : 8,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          spacing: 8,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 2,
                children: [
                  Semantics(
                    header: true,
                    child: Text(
                      title,
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: quick ? 12 : 14,
                        height: 1.4,
                        color: quick ? t.secondary : t.text,
                      ),
                    ),
                  ),
                  if (hint case final hint?)
                    Text(
                      hint,
                      style: TextStyle(
                        fontSize: 11,
                        height: 1.35,
                        color: t.tertiary,
                      ),
                    ),
                ],
              ),
            ),
            if (onClear != null) SourceGroupButton('清空', onPressed: onClear),
          ],
        ),
        if (!quick && !protocol)
          DecoratedBox(
            decoration: BoxDecoration(
              color: t.base,
              border: Border.all(color: t.line),
              borderRadius: BorderRadius.circular(t.radiusLarge),
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 192),
              child: SingleChildScrollView(
                primary: false,
                padding: const EdgeInsets.all(9),
                child: items.isEmpty
                    ? const Padding(
                        padding: EdgeInsets.all(16),
                        child: Center(child: Text('暂无可用订阅')),
                      )
                    : grid,
              ),
            ),
          )
        else if (items.isEmpty)
          Text(
            protocol ? '暂无可用协议' : '暂无可用订阅',
            style: TextStyle(fontSize: 12, color: t.tertiary),
          )
        else
          grid,
      ],
    );
  }
}

class _GroupInputError implements Exception {
  const _GroupInputError(this.text);
  final String text;
}

class _GroupError extends StatelessWidget {
  const _GroupError(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Text(
      text,
      style: TextStyle(color: AckwrapTokens.of(context).error, fontSize: 12),
    ),
  );
}

typedef _SubmitBuilder =
    Widget Function(BuildContext, bool, String?, VoidCallback);

class _GroupSubmit extends StatefulWidget {
  const _GroupSubmit({
    required this.save,
    required this.failure,
    required this.builder,
  });
  final Future<void> Function() save;
  final String failure;
  final _SubmitBuilder builder;

  @override
  State<_GroupSubmit> createState() => _GroupSubmitState();
}

class _GroupSubmitState extends State<_GroupSubmit> {
  bool _busy = false;
  String? _error;

  Future<void> _submit() async {
    if (_busy || ModalRoute.of(context)?.isCurrent != true) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.save();
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop(true);
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = switch (error) {
          _GroupInputError(:final text) => text,
          ApiException(statusCode: 409) => '节点组名称已存在。',
          _ => widget.failure,
        };
      });
    }
  }

  @override
  Widget build(BuildContext context) => PopScope<bool>(
    canPop: !_busy,
    child: widget.builder(context, _busy, _error, _submit),
  );
}
