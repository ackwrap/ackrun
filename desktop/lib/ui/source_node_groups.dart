import 'dart:async';

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../library_options_api.dart';
import '../node_groups_api.dart';
import 'source_group_dialogs.dart';
import 'source_group_members.dart';
import 'source_group_widgets.dart';
import 'source_widgets.dart';
import 'workspace_page_insets.dart';
import '../l10n/desktop_language.dart';
import '../l10n/desktop_ui_labels.dart';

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
  static String get _directText =>
      strings.fixedDirectOutstationWithoutProxyNode;
  static List<AckwrapTableColumn> get _columns => [
    ('', 43),
    (strings.name, 148),
    (strings.typeLabel, 56),
    (strings.agreedLimitations, 84),
    (strings.subscriptionRestrictions, 154),
    (strings.includeKeywords, 98),
    (strings.excludeKeywords, 98),
    (strings.matchNode, 84),
    (strings.status, 84),
    (strings.operation, 271),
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
        success: group == null
            ? strings.nodeGroupCreated
            : strings.nodeGroupUpdated,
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
        success: strings.nodeGroupSynchronized,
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
              ? strings.youSureYouWantToDelete2(ids.length.toString())
              : strings.youSureYouWantToDelete3(group.values.name.toString()),
          save: () => api.remove(ids, batch: group == null),
        ),
        success: group == null
            ? strings.nodesHaveBeenDeleted(ids.length.toString())
            : strings.nodeGroupDeleted,
        dismissible: false,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context);
    final mobile = t.mobile || SystemVpnScope.maybeOf(context) != null;
    final page = _groups.skip(_offset).take(_size).toList(growable: false);
    final currentIds = page.map((group) => group.id).toSet();
    final all = currentIds.isNotEmpty && _selected.containsAll(currentIds);
    final partial = _selected.any(currentIds.contains);
    final canEdit = _canChange && _facets != null && !_facetsFailed;
    Widget selectPage({bool caption = false}) => AckwrapTableCheckbox(
      label: strings.selectCurrentPage,
      value: all || !partial ? all : null,
      caption: caption,
      onChanged: !_canChange || page.isEmpty
          ? null
          : (_) => setState(() {
              if (all) {
                _selected.removeAll(currentIds);
              } else {
                _selected.addAll(currentIds);
              }
            }),
    );

    Widget select(NodeGroup group, {bool card = false}) => AckwrapTableCheckbox(
      label: strings.selection2(group.values.name.toString()),
      value: _selected.contains(group.id),
      large: card,
      onChanged: !_canChange
          ? null
          : (_) => setState(() {
              if (!_selected.remove(group.id)) _selected.add(group.id);
            }),
    );

    List<Widget> rowActions(NodeGroup group) => [
      SourceGroupButton(
        strings.details,
        width: 64,
        icon: Icons.visibility_outlined,
        onPressed: widget.active ? () => _details(group) : null,
      ),
      SourceGroupButton(
        strings.edit,
        width: 64,
        icon: Icons.edit_outlined,
        onPressed: canEdit && group.editable ? () => _edit(group) : null,
      ),
      SourceGroupButton(
        strings.delete,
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
                strings.byDefaultAutomaticallyGroupGroupsBy,
                style: theme.textTheme.bodyMedium?.copyWith(color: t.secondary),
              ),
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (_selected.isNotEmpty)
                  SourceGroupButton(
                    strings.batchRemove,
                    width: 98,
                    icon: Icons.delete_outline,
                    onPressed: _canChange ? _remove : null,
                  ),
                SourceGroupButton(
                  strings.smartQuickConfiguration,
                  width: 124,
                  icon: Icons.bolt_outlined,
                  onPressed: canEdit ? _quick : null,
                ),
                SourceGroupButton(
                  strings.addNodeGroup,
                  width: 111,
                  icon: Icons.add,
                  onPressed: canEdit ? _edit : null,
                ),
              ],
            ),
          ],
        ),
        if (_loading && _groups.isEmpty)
          AckwrapEmptyState(
            message: strings.readingNodeGrouping,
            loading: true,
          ),
        if (_failed || _facetsFailed)
          AckwrapNotice(
            message: _failed
                ? strings.readLatestNodeGroupsFailed
                : strings.readProtocolAndSubscriptionFiltersFailed,
            isError: true,
            actionLabel: strings.tryAgain,
            onAction: _loading ? null : _load,
          ),
        if (mobile || MediaQuery.sizeOf(context).width < 640)
          AckwrapMobileTable(
            key: const ValueKey('node-groups-table'),
            columns: [
              AckwrapMobileColumn(
                '',
                width: 34,
                heading: selectPage(),
                cellAlignment: Alignment.center,
                scaleWidth: false,
              ),
              AckwrapMobileColumn(strings.name),
              AckwrapMobileColumn(
                strings.matchNode,
                width: 54,
                align: TextAlign.center,
                cellAlignment: Alignment.center,
              ),
              AckwrapMobileColumn(
                strings.operation,
                width: 60,
                align: TextAlign.center,
                cellAlignment: Alignment.center,
                horizontalPadding: 2,
              ),
            ],
            rowCount: page.length + 1,
            selected: (index) =>
                index > 0 && _selected.contains(page[index - 1].id),
            rowKey: (index) => ValueKey(index == 0 ? 0 : page[index - 1].id),
            cells: (context, index, scope) {
              if (index == 0) {
                return [
                  AckwrapTableCheckbox(
                    label: strings.globalDirectBuiltIn,
                    value: false,
                  ),
                  AckwrapMobileTitleCell(
                    title: strings.globalDirectLink,
                    leading: const Icon(Icons.language_outlined, size: 14),
                    badge: AckwrapMobilePill(strings.internal2),
                    subtitle: '${strings.direct} · ${strings.enableAlways}',
                  ),
                  const Text('—'),
                  AckwrapMobileChevron(
                    expanded: scope.expanded,
                    onTap: scope.toggleExpanded,
                    label: strings.details,
                    width: 26,
                  ),
                ];
              }
              final group = page[index - 1];
              final data = group.values;
              final protocolText = data.protocols.isEmpty
                  ? strings.all
                  : data.protocols.join(',');
              return [
                select(group),
                AckwrapMobileTitleCell(
                  title: data.name,
                  dimmed: !data.enabled,
                  subtitle:
                      '${data.kind.label} · $protocolText · ${data.enabled ? strings.enable : strings.disable}',
                ),
                Text(
                  strings.text(group.count.toString()),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: data.enabled ? t.text : t.tertiary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    if (group.editable)
                      AckwrapMobileIconBtn(
                        icon: Icons.edit_outlined,
                        label: strings.edit,
                        width: 26,
                        onPressed: canEdit ? () => _edit(group) : null,
                      ),
                    AckwrapMobileChevron(
                      expanded: scope.expanded,
                      onTap: scope.toggleExpanded,
                      label: strings.details,
                      width: 26,
                    ),
                  ],
                ),
              ];
            },
            expandedBuilder: (context, index) {
              if (index == 0) {
                return AckwrapMobileDetailDrawer(
                  items: [
                    AckwrapMobileDetailItem(
                      strings.nodeFilter,
                      Text(_directText),
                      fullWidth: true,
                    ),
                  ],
                );
              }
              final group = page[index - 1];
              return AckwrapMobileDetailDrawer(
                items: [
                  for (final (label, text) in _fields(group))
                    AckwrapMobileDetailItem(
                      label,
                      AckwrapFlagText(text),
                      fullWidth: text.length > 20,
                    ),
                ],
                actions: rowActions(group),
              );
            },
          )
        else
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
                  AckwrapTableCheckbox(
                    label: strings.globalDirectBuiltIn,
                    value: false,
                  ),
                  const _BuiltinGroupTitle(),
                  Text(strings.direct),
                  AckwrapTableSpan(
                    columns: 4,
                    child: AckwrapTableText(_directText),
                  ),
                  const Text('—'),
                  Text(strings.enableAlways),
                  Text(
                    strings.setBuiltInGroup,
                    style: TextStyle(color: t.tertiary),
                  ),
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
                return AckwrapTableCard(
                  title: strings.globalDirect,
                  leading: Icon(Icons.language_outlined, size: 16),
                  trailing: AckwrapTableCheckbox(
                    label: strings.globalDirectBuiltIn,
                    value: false,
                    large: true,
                  ),
                  fields: [
                    AckwrapTableField(strings.typeLabel, Text(strings.direct)),
                    AckwrapTableField(strings.nodeFilter, Text(_directText)),
                    AckwrapFormColumns(
                      columns: 2,
                      minViewportWidth: 0,
                      minColumnWidth: 80,
                      children: [
                        AckwrapTableField(strings.matchNode, Text('—')),
                        AckwrapTableField(
                          strings.status,
                          Text(strings.enableAlways),
                        ),
                      ],
                    ),
                  ],
                  actions: [Text(strings.setBuiltInGroup)],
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
          labels: desktopPaginationLabels,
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
      (strings.typeLabel, data.kind.label),
      (
        strings.agreedLimitations,
        data.protocols.isEmpty ? strings.all : data.protocols.join(','),
      ),
      (
        strings.subscriptionRestrictions,
        groupSubscriptionLabel(data.subscriptions, _subscriptions),
      ),
      (strings.includeKeywords, data.include.isEmpty ? '-' : data.include),
      (strings.excludeKeywords, data.exclude.isEmpty ? '-' : data.exclude),
      (strings.matchNode, strings.text(group.count.toString())),
      (strings.status, data.enabled ? strings.enable : strings.disable),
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
      Flexible(
        child: Text(
          strings.globalDirectLink,
          softWrap: false,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      Text(
        strings.internal2,
        style: TextStyle(
          fontSize: 10,
          color: AckwrapTokens.of(context).tertiary,
        ),
      ),
    ],
  );
}
