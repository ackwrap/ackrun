import 'dart:async';
import 'dart:math' as math;

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../library_node_actions.dart';
import '../library_options_api.dart';
import '../node_groups_api.dart';
import 'source_group_widgets.dart';
import 'workspace_page_insets.dart';
import '../l10n/desktop_language.dart';
import '../l10n/desktop_ui_labels.dart';

class SourceGroupDetails extends StatefulWidget {
  const SourceGroupDetails({
    super.key,
    required this.group,
    required this.subscriptions,
    required this.api,
  });

  final NodeGroup group;
  final List<LibraryNodeFacet> subscriptions;
  final NodeGroupsApi api;

  @override
  State<SourceGroupDetails> createState() => _SourceGroupDetailsState();
}

class _SourceGroupDetailsState extends State<SourceGroupDetails> {
  List<NodeGroupMember>? _nodes;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    if (_failed) setState(() => _failed = false);
    try {
      final nodes = await widget.api.preview(widget.group);
      if (mounted) setState(() => _nodes = nodes);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final group = widget.group.values;
    final fixed = group.fixedNodes.isNotEmpty;
    return AckwrapDialog(
      panelKey: const ValueKey('node-group-details'),
      size: AckwrapDialogSize.wide,
      focusClose: true,
      reserveScrollbarSpace: true,
      title: AckwrapFlagText(
        strings.nodeGroupDetails(group.name.toString()),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      content: Column(
        spacing: 16,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            _nodes == null
                ? _failed
                      ? strings.latestMatchingResultsWereNotRead
                      : strings.readingMatchingNodes
                : strings.currentMatchingNodes(
                    (_nodes!.length).toString(),
                    (fixed
                            ? strings.thisGroupUsesEnablingNodesSpecified
                            : strings.keyWordExcludedAndSubsequentlyIncluded)
                        .toString(),
                  ),
            style: TextStyle(color: t.secondary),
          ),
          DecoratedBox(
            decoration: BoxDecoration(
              color: t.inset,
              border: Border.all(color: t.border),
              borderRadius: BorderRadius.circular(t.radiusMedium),
            ),
            child: Padding(
              padding: const EdgeInsets.all(13),
              child: LayoutBuilder(
                builder: (context, size) {
                  Widget item(String label, String value) =>
                      Text(strings.fieldValue(label, value));
                  final protocol = item(
                    strings.agreement,
                    group.protocols.isEmpty
                        ? strings.all
                        : group.protocols.join(',').toUpperCase(),
                  );
                  final subscription = item(
                    strings.subscriptions5,
                    groupSubscriptionLabel(
                      group.subscriptions,
                      widget.subscriptions,
                    ),
                  );
                  final include = item(
                    strings.organisation,
                    group.include.isEmpty ? strings.none : group.include,
                  );
                  final exclude = item(
                    strings.exclude,
                    group.exclude.isEmpty ? strings.none : group.exclude,
                  );
                  final wide =
                      MediaQuery.sizeOf(context).width >= 768 &&
                      size.maxWidth >=
                          MediaQuery.textScalerOf(context).scale(610);
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 12,
                    children: [
                      if (wide)
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          spacing: 12,
                          children: [
                            Expanded(child: protocol),
                            Expanded(child: subscription),
                            Expanded(flex: 2, child: include),
                          ],
                        )
                      else ...[
                        protocol,
                        subscription,
                        include,
                      ],
                      exclude,
                    ],
                  );
                },
              ),
            ),
          ),
          if (_failed)
            AckwrapNotice(
              message: strings.readNodeGroupDetailsFailed,
              isError: true,
              actionLabel: strings.tryAgain,
              onAction: _load,
            )
          else
            _GroupMemberTable(nodes: _nodes, details: true),
        ],
      ),
    );
  }
}

class SourceGroupPicker extends StatefulWidget {
  const SourceGroupPicker({
    super.key,
    required this.options,
    required this.selected,
    required this.onChanged,
    this.single = false,
  });

  final LibraryOptionsApi options;
  final Set<String> selected;
  final ValueChanged<Set<String>> onChanged;
  final bool single;

  @override
  State<SourceGroupPicker> createState() => _SourceGroupPickerState();
}

class _SourceGroupPickerState extends State<SourceGroupPicker> {
  static const _pageSize = 200;
  final _search = TextEditingController();
  late final _selection = {...widget.selected};
  List<NodeGroupMember>? _nodes;
  String _keyword = '';
  int _total = 0;
  int _offset = 0;
  int _version = 0;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load({int offset = 0}) async {
    final version = ++_version;
    final word = _search.text.trim();
    if (_keyword != word) offset = 0;
    setState(() {
      _failed = false;
      _nodes = null;
      _keyword = word;
      _offset = offset;
    });
    try {
      var page = await widget.options.listNodes(
        keyword: word,
        enabled: true,
        offset: offset,
        limit: _pageSize,
      );
      if (!mounted || version != _version) return;
      if (offset >= page.total && offset > 0) {
        offset = 0;
        page = await widget.options.listNodes(
          keyword: word,
          enabled: true,
          limit: _pageSize,
        );
        if (!mounted || version != _version) return;
      }
      final seen = <String>{};
      setState(() {
        _total = page.total;
        _offset = offset;
        _nodes = [
          for (final node in page.items.whereType<LibraryNode>())
            if (node.enabled &&
                LibraryNodeActions.supportsUid(node.uid) &&
                seen.add(node.uid))
              (
                uid: node.uid,
                name: node.name.isEmpty ? strings.unnamedNode : node.name,
                protocol: node.protocol,
                source: node.source,
                latency: node.latencyMs ?? 0,
                status: node.status.name,
              ),
        ];
      });
    } catch (_) {
      if (mounted && version == _version) setState(() => _failed = true);
    }
  }

  void _select(NodeGroupMember node) {
    setState(() {
      if (widget.single) {
        _selection
          ..clear()
          ..add(node.uid);
      } else if (!_selection.remove(node.uid)) {
        _selection.add(node.uid);
      }
    });
    widget.onChanged({..._selection});
  }

  @override
  Widget build(BuildContext context) => AckwrapDialog(
    panelKey: const ValueKey('node-group-picker'),
    size: AckwrapDialogSize.wide,
    title: Text(strings.selectNodeManually),
    focusClose: true,
    autoFocusInput: false,
    reserveScrollbarSpace: true,
    content: Column(
      spacing: 12,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          spacing: 8,
          children: [
            Expanded(
              child: TextField(
                key: const ValueKey('node-group-picker-search'),
                controller: _search,
                onSubmitted: (_) => _load(),
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(hintText: strings.searchNodeName),
              ),
            ),
            SourceGroupButton(strings.search, onPressed: _load),
          ],
        ),
        if (_failed)
          AckwrapNotice(
            message: strings.readEnabledNodesFailed,
            isError: true,
            actionLabel: strings.tryAgain,
            onAction: _load,
          )
        else
          _GroupMemberTable(
            key: ValueKey((_keyword, _offset)),
            nodes: _nodes,
            selected: _selection,
            onSelect: _select,
            onSelectAndClose: widget.single
                ? (node) {
                    _select(node);
                    Navigator.of(context).pop();
                  }
                : null,
          ),
        if (_total > _pageSize || _offset > 0)
          AckwrapPagination(
            labels: desktopPaginationLabels,
            offset: _offset,
            total: _total,
            pageSize: _pageSize,
            webSpacing: true,
            onOffsetChanged: _nodes == null
                ? null
                : (offset) => _load(offset: offset),
            onPageSizeChanged: null,
            pageSizes: const [_pageSize],
          ),
      ],
    ),
  );
}

class _GroupMemberTable extends StatelessWidget {
  const _GroupMemberTable({
    super.key,
    required this.nodes,
    this.details = false,
    this.selected = const {},
    this.onSelect,
    this.onSelectAndClose,
  });

  final List<NodeGroupMember>? nodes;
  final bool details;
  final Set<String> selected;
  final ValueChanged<NodeGroupMember>? onSelect;
  final ValueChanged<NodeGroupMember>? onSelectAndClose;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final viewport = MediaQuery.sizeOf(context);
    final items = nodes ?? const <NodeGroupMember>[];
    final narrow = viewport.width < 640;
    final mobile = t.mobile || SystemVpnScope.maybeOf(context) != null;
    final textScale = MediaQuery.textScalerOf(context);
    final estimatedHeight = mobile
        ? 34 + textScale.scale(44) * items.length
        : narrow
        ? textScale.scale(153) * items.length
        : 36 + textScale.scale(33) * items.length;
    final limit = viewport.height * (details ? .60 : .55);
    final bounded = items.isNotEmpty && estimatedHeight > limit;
    final single = onSelectAndClose != null;
    Widget check(NodeGroupMember row, {bool card = false}) => single
        ? Semantics(
            label: strings.selection2(row.name.toString()),
            child: Radio<String>(
              key: ValueKey('node-group-picker-choice:${row.uid}'),
              value: row.uid,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              visualDensity: VisualDensity.compact,
            ),
          )
        : AckwrapTableCheckbox(
            label: strings.selection2(row.name.toString()),
            value: selected.contains(row.uid),
            large: card,
            onChanged: onSelect == null ? null : (_) => onSelect!(row),
          );
    Widget choose(NodeGroupMember row) => AckwrapActionButton(
      key: ValueKey('node-group-picker-select:${row.uid}'),
      label: strings.selection3,
      icon: Icons.check,
      size: AckwrapButtonSize.row,
      onPressed: () => onSelectAndClose!(row),
    );
    List<(String, String)> fields(NodeGroupMember n) => [
      (strings.agreement, details ? n.protocol.toUpperCase() : n.protocol),
      (strings.subscriptionSource, n.source.isEmpty ? '—' : n.source),
      (
        strings.delay,
        n.latency <= 0
            ? '-'
            : details
            ? '${n.latency} ms'
            : '${n.latency}',
      ),
      (strings.status, n.status),
    ];
    final empty = Padding(
      padding: const EdgeInsets.symmetric(vertical: 40),
      child: Center(
        child: Text(
          nodes == null
              ? strings.loading
              : details
              ? strings.noNodeMatched2
              : strings.noNodeMatched,
          style: TextStyle(color: t.secondary),
        ),
      ),
    );
    final compactTable = mobile || MediaQuery.sizeOf(context).width < 640;
    final Widget table = compactTable
        ? AckwrapMobileTable(
            shrinkWrap: !bounded,
            rowCount: items.length,
            rowKey: (index) => ValueKey(items[index].uid),
            selected: (index) => selected.contains(items[index].uid),
            onRowTap: !details && onSelect != null
                ? (index) => onSelect!(items[index])
                : null,
            empty: empty,
            columns: [
              if (!details)
                const AckwrapMobileColumn(
                  '',
                  width: 34,
                  scaleWidth: false,
                  cellAlignment: Alignment.center,
                ),
              AckwrapMobileColumn(strings.nodeName, horizontalPadding: 6),
              AckwrapMobileColumn(
                strings.delay,
                width: 62,
                align: TextAlign.center,
                cellAlignment: Alignment.center,
              ),
              if (single)
                AckwrapMobileColumn(
                  strings.operation,
                  width: 40,
                  align: TextAlign.center,
                  cellAlignment: Alignment.center,
                  scaleWidth: false,
                ),
            ],
            cells: (_, index, _) {
              final n = items[index];
              return [
                if (!details) check(n),
                AckwrapMobileTitleCell(
                  title: n.name,
                  subtitle:
                      '${n.protocol.toUpperCase()} · ${n.source.isEmpty ? "—" : n.source}',
                ),
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      n.latency <= 0 ? '—' : '${n.latency} ms',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: n.latency <= 0
                            ? t.tertiary
                            : (n.latency < 250 ? t.success : t.accent),
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    Text(
                      n.status,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 10,
                        color: n.status == 'unavailable'
                            ? t.error
                            : t.secondary,
                        height: 1.15,
                      ),
                    ),
                  ],
                ),
                if (single)
                  AckwrapMobileIconBtn(
                    key: ValueKey('node-group-picker-select:${n.uid}'),
                    icon: Icons.check_rounded,
                    label: strings.selection3,
                    highlighted: true,
                    onPressed: () => onSelectAndClose!(n),
                  ),
              ];
            },
          )
        : AckwrapTable(
            columns: details
                ? [
                    (strings.nodeName, 283),
                    (strings.agreement, 197),
                    (strings.subscriptionSource, 212),
                    (strings.delay, 164),
                    (strings.status, 214),
                  ]
                : [
                    (strings.selection3, single ? 64 : 128),
                    (strings.nodeName, 255),
                    (strings.agreement, 146),
                    (strings.subscriptionSource, 191),
                    (strings.delay, 128),
                    (strings.status, single ? 202 : 222),
                    if (single) (strings.operation, 168),
                  ],
            cardViewportWidth: 640,
            minimumWidth: 820,
            minimumRowHeight: 0,
            shrinkWrap: !bounded,
            cellInset: 12,
            rowCount: items.length,
            selected: (index) => selected.contains(items[index].uid),
            empty: empty,
            cells: (_, index) => [
              if (!details) check(items[index]),
              Padding(
                padding: const EdgeInsetsDirectional.only(start: 24),
                child: AckwrapTableText(items[index].name, strong: details),
              ),
              for (final (_, value) in fields(items[index]))
                AckwrapTableText(value),
              if (single) choose(items[index]),
            ],
            compactRow: (_, index) => AckwrapTableCard(
              title: items[index].name,
              selected: selected.contains(items[index].uid),
              trailing: details ? null : check(items[index], card: true),
              fields: [
                AckwrapFormColumns(
                  columns: 2,
                  minViewportWidth: 0,
                  minColumnWidth: 85,
                  columnGap: 16,
                  children: [
                    for (final (label, value) in fields(items[index]))
                      AckwrapTableField(label, Text(value)),
                  ],
                ),
              ],
              actions: [if (single) choose(items[index])],
            ),
          );
    final picker = single
        ? RadioGroup<String>(
            groupValue: selected.length == 1 ? selected.single : null,
            onChanged: (uid) {
              final row = items.where((node) => node.uid == uid).firstOrNull;
              if (row != null) onSelect?.call(row);
            },
            child: table,
          )
        : table;
    if (!bounded) return picker;
    return SizedBox(height: math.max(100, limit), child: picker);
  }
}
