import 'dart:async';
import 'dart:math' as math;

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../ackwrap_api.dart' show RealtimeEvent;
import '../library_node_actions.dart';
import '../library_options_api.dart';
import '../management_api.dart';
import '../node_inspections_api.dart';
import 'desktop_session.dart';
import 'proxy_groups_page.dart';
import 'source_node_filters.dart';
import 'source_node_groups.dart';
import 'source_node_inspections.dart';
import 'source_widgets.dart';
import 'workspace_page_insets.dart';
import '../l10n/desktop_language.dart';
import '../l10n/desktop_ui_labels.dart';

part 'source_node_commands.dart';
part 'source_node_dialogs.dart';
part 'source_node_rows.dart';

enum _NodeTab { list, groups, policy }

class SourceNodes extends StatefulWidget {
  const SourceNodes({
    super.key,
    required this.api,
    required this.active,
    required this.refreshRevision,
    this.groupRevision = 0,
    this.realtimeEvents,
    this.realtimeReady,
    this.session,
    this.optionsApi,
    this.initialSubscriptionId,
  });

  final LibraryApi api;
  final DesktopSession? session;
  final LibraryOptionsApi? optionsApi;
  final bool active;
  final int refreshRevision;
  final int groupRevision;
  final Stream<RealtimeEvent>? realtimeEvents;
  final bool Function()? realtimeReady;
  final int? initialSubscriptionId;

  @override
  State<SourceNodes> createState() => _SourceNodesState();
}

class _SourceNodesState extends State<SourceNodes> {
  static String get _probeLabel => strings.nodeSpeedMeasurementExecutedByBack;
  final _search = TextEditingController();
  final _scroll = ScrollController();
  final _groupsScroll = ScrollController();
  // Keep one moving indicator as the independently scrolled headers swap.
  final _activeIndicator = GlobalKey();
  final _listTabFocus = FocusNode();
  final _groupsTabFocus = FocusNode();
  final _policyTabFocus = FocusNode();
  final _selected = <String>{};
  final _flagCodes = <String, String>{};
  final _filters = <SourceNodeFilter, String>{};
  final _dialogs = SourceDialogScope();
  Timer? _searchDelay;
  Set<String> _testing = const {};

  int _readVersion = 0;
  int _listRevision = 0;
  int _facetReadVersion = 0;
  int _actionVersion = 0;
  String _keyword = '';
  int _offset = 0;
  int _pageSize = 50;
  DesktopNodePage? _page;
  LibraryNodeFacets? _facets;
  bool _loading = true;
  bool _readFailed = false;
  bool _facetsFailed = false;
  String? _action;
  _NodeTab _tab = _NodeTab.list;
  DesktopSession? _workbench;
  bool _visitedGroups = false;
  int _manualGroupRefresh = 0;

  bool get _listActive => widget.active && _tab == _NodeTab.list;

  void _syncWorkbench() {
    final next = widget.active && _tab == _NodeTab.policy
        ? widget.session
        : null;
    if (identical(next, _workbench)) return;
    _workbench?.exitGroupWorkbench();
    _workbench = next;
    next?.enterGroupWorkbench();
  }

  @override
  void initState() {
    super.initState();
    if (widget.initialSubscriptionId case final id?) {
      _filters[SourceNodeFilter.subscription] = '$id';
    }
    if (_listActive) unawaited(_refresh());
  }

  @override
  void didUpdateWidget(SourceNodes oldWidget) {
    super.didUpdateWidget(oldWidget);
    final apiChanged =
        !identical(oldWidget.api, widget.api) ||
        !identical(oldWidget.optionsApi, widget.optionsApi);
    if (apiChanged) {
      _readVersion++;
      _facetReadVersion++;
      _actionVersion++;
      _action = null;
      _testing = const {};
      _filters.clear();
      _facets = null;
      _facetsFailed = false;
      _page = null;
      _flagCodes.clear();
      _selected.clear();
    }
    if ((_tab == _NodeTab.groups && widget.optionsApi == null) ||
        (_tab == _NodeTab.policy && widget.session == null)) {
      _tab = _NodeTab.list;
    }
    _syncWorkbench();
    if (!widget.active) _searchDelay?.cancel();
    if (apiChanged || (oldWidget.active && !widget.active)) _dialogs.dispose();
    if (_listActive &&
        (!oldWidget.active ||
            oldWidget.refreshRevision != widget.refreshRevision ||
            apiChanged)) {
      unawaited(_refresh());
    }
  }

  @override
  void dispose() {
    _searchDelay?.cancel();
    _dialogs.dispose();
    _search.dispose();
    _scroll.dispose();
    _groupsScroll.dispose();
    _listTabFocus.dispose();
    _groupsTabFocus.dispose();
    _policyTabFocus.dispose();
    _workbench?.exitGroupWorkbench();
    super.dispose();
  }

  Future<void> _refresh() async {
    _searchDelay?.cancel();
    final word = _search.text.trim();
    await Future.wait([
      _load(keyword: word, offset: word == _keyword ? _offset : 0),
      _loadFacets(),
    ]);
  }

  Future<void> _loadFacets() async {
    final api = widget.optionsApi;
    if (api == null) return;
    final version = ++_facetReadVersion;
    if (_facetsFailed) setState(() => _facetsFailed = false);
    try {
      final facets = await api.getNodeFacets();
      if (mounted && version == _facetReadVersion && api == widget.optionsApi) {
        setState(() => _facets = facets);
      }
    } catch (_) {
      if (mounted && version == _facetReadVersion && api == widget.optionsApi) {
        setState(() => _facetsFailed = true);
      }
    }
  }

  Future<void> _load({
    String? keyword,
    int? offset,
    int? pageSize,
    (SourceNodeFilter, String)? filter,
  }) async {
    final version = ++_readVersion;
    final query = keyword ?? _keyword;
    final limit = pageSize ?? _pageSize;
    var start = offset ?? _offset;
    setState(() {
      if (query != _keyword ||
          start != _offset ||
          limit != _pageSize ||
          filter != null) {
        _page = null;
        _listRevision++;
        _selected.clear();
      }
      if (filter case (final key, final value)) {
        if (value.isEmpty) {
          _filters.remove(key);
        } else {
          _filters[key] = value;
        }
      }
      _keyword = query;
      _offset = start;
      _pageSize = limit;
      _loading = true;
      _readFailed = false;
    });
    final optionsApi = widget.optionsApi;
    final subscription = int.tryParse(
      _filters[SourceNodeFilter.subscription] ?? '',
    );
    final protocol = _filters[SourceNodeFilter.protocol] ?? '';
    final status = LibraryNodeStatus.values
        .asNameMap()[_filters[SourceNodeFilter.status]];
    bool? readBool(SourceNodeFilter key) => switch (_filters[key]) {
      'true' => true,
      'false' => false,
      _ => null,
    };
    final enabled = readBool(SourceNodeFilter.enabled);
    final preferred = readBool(SourceNodeFilter.preferred);
    try {
      while (true) {
        final page =
            await (optionsApi?.listNodes(
                  keyword: query,
                  subscriptionId: subscription,
                  protocol: protocol,
                  status: status,
                  enabled: enabled,
                  preferred: preferred,
                  offset: start,
                  limit: limit,
                ) ??
                widget.api.listNodes(
                  keyword: query,
                  offset: start,
                  limit: limit,
                ));
        if (!mounted || version != _readVersion) return;
        if (start > 0 && start >= page.total) {
          // A refresh can shrink the result set while on a later page.
          start = page.total == 0 ? 0 : ((page.total - 1) ~/ limit) * limit;
          continue;
        }
        setState(() {
          _page = page;
          _offset = start;
          _loading = false;
          _selected.retainAll(page.items.map(_selectionKey));
        });
        unawaited(_loadFlags(page, version));
        return;
      }
    } catch (_) {
      if (!mounted || version != _readVersion) return;
      setState(() {
        _loading = false;
        _readFailed = true;
      });
    }
  }

  Future<void> _loadFlags(DesktopNodePage page, int version) async {
    final api = widget.optionsApi?.nodeActions;
    if (api == null) return;
    final names = {
      for (final node in page.items)
        if (node.name.isNotEmpty &&
            AckwrapCountryFlag.firstCodeInText(node.name) == null)
          node.name,
    };
    _flagCodes.removeWhere((name, _) => !names.contains(name));
    final missing = names.where((n) => !_flagCodes.containsKey(n)).toList();
    if (missing.isEmpty) return;
    try {
      final flags = await api.inferFlags(missing);
      if (!mounted || version != _readVersion || flags.isEmpty) return;
      setState(() {
        for (final entry in flags.entries) {
          if (AckwrapCountryFlag.codeForEmoji(entry.value) case final code?) {
            _flagCodes[entry.key] = code;
          }
        }
      });
    } catch (_) {
      // Flag inference is optional. Keep the loaded page usable.
    }
  }

  void _submitSearch() {
    if (!_canFilter) return;
    _searchDelay?.cancel();
    final query = _search.text.trim();
    if (query == _keyword && _offset == 0 && !_readFailed) return;
    unawaited(_load(keyword: query, offset: 0));
  }

  void _searchChanged(String _) {
    _searchDelay?.cancel();
    setState(_selected.clear);
    _searchDelay = Timer(const Duration(milliseconds: 250), _submitSearch);
  }

  void _setFilter(SourceNodeFilter key, String value) {
    if (!_canFilter) return;
    final keyword = _search.text.trim();
    if (value == (_filters[key] ?? '') && keyword == _keyword && _offset == 0) {
      return;
    }
    _searchDelay?.cancel();
    unawaited(_load(keyword: keyword, offset: 0, filter: (key, value)));
  }

  bool get _canFilter => _listActive && _action == null;

  bool get _canChange =>
      _canFilter &&
      !_loading &&
      !_readFailed &&
      _search.text.trim() == _keyword;

  void _changeSelection(VoidCallback update) => setState(update);

  Future<void> _change({
    required String working,
    required String failure,
    required Future<SourceNotice> Function(bool Function() isCurrent) request,
    List<DesktopNode> targets = const [],
    bool refreshFacets = false,
    bool testNodes = false,
  }) async {
    final items = _page?.items;
    if (!_canChange ||
        targets.any((node) => !(items?.contains(node) ?? false))) {
      return;
    }
    final version = ++_actionVersion;
    bool isCurrent() => mounted && version == _actionVersion;
    setState(() {
      _action = working;
      if (testNodes) _testing = targets.map((node) => node.uid).toSet();
    });
    try {
      final notice = await request(isCurrent);
      if (!mounted || version != _actionVersion) return;
      AckwrapToastHost.show(
        context,
        notice.message,
        kind: notice.isError
            ? AckwrapToastKind.error
            : AckwrapToastKind.success,
      );
      if (_listActive) {
        if (refreshFacets) {
          await _refresh();
        } else {
          await _load();
        }
      }
    } catch (_) {
      if (mounted && version == _actionVersion) {
        AckwrapToastHost.show(context, failure, kind: AckwrapToastKind.error);
      }
    } finally {
      if (isCurrent()) {
        setState(() {
          _action = null;
          _testing = const {};
        });
      }
    }
  }

  Future<void> _setEnabled(DesktopNode node) => _change(
    targets: [node],
    working: strings.updatingState,
    failure: strings.updateNodeEnabledStatusFailed,
    request: (_) async {
      await widget.api.setNodeEnabled(node.uid, !node.enabled, id: node.id);
      return (
        message: node.enabled ? strings.nodeDisabled : strings.nodeEnabled,
        isError: false,
      );
    },
  );

  Future<void> _setPreferred(DesktopNode node) => _change(
    targets: [node],
    working: strings.updatingNodePriority,
    failure: strings.updateNodePreferredStatusFailed,
    request: (_) async {
      await widget.api.setNodePreferred(node.uid, !node.preferred, id: node.id);
      return (
        message: node.preferred
            ? strings.nodePriorityRemoved
            : strings.nodesHaveBeenPrioritized,
        isError: false,
      );
    },
  );

  Future<void> _probe(List<DesktopNode> targets) => _change(
    targets: targets,
    testNodes: true,
    working: strings.testingNode,
    failure: strings.nodeLatencyTestFailed,
    request: (isCurrent) async {
      var tested = 0;
      var reached = 0;
      final probed = <String>{};
      for (final node in targets) {
        if (!isCurrent() || !_listActive) break;
        if (!probed.add(node.uid)) continue;
        tested++;
        try {
          if (await widget.api.testNode(node.uid) != null) reached++;
        } catch (_) {
          // A single failed request should not discard results for the others.
        }
      }
      return (
        message: strings.speedOfNodesCompletedToBe(
          reached.toString(),
          tested.toString(),
        ),
        isError: reached < tested,
      );
    },
  );

  Widget _searchField() => TextField(
    key: const ValueKey('node-search'),
    controller: _search,
    enabled: _canFilter,
    onChanged: _searchChanged,
    onSubmitted: (_) => _submitSearch(),
    autocorrect: false,
    enableSuggestions: false,
    enableIMEPersonalizedLearning: false,
    textInputAction: TextInputAction.search,
    decoration: InputDecoration(hintText: strings.searchNameAddressUid),
  );

  @override
  Widget build(BuildContext context) {
    final options = widget.optionsApi;
    Widget pane(_NodeTab tab, Widget child) => ExcludeFocus(
      excluding: _tab != tab,
      child: TickerMode(
        enabled: _tab == tab,
        child: _pageView(context, tab: tab, content: child),
      ),
    );

    return IndexedStack(
      index: _tab.index,
      sizing: StackFit.expand,
      children: [
        pane(_NodeTab.list, _buildListCard(context)),
        if (_visitedGroups && options != null)
          pane(
            _NodeTab.groups,
            SourceNodeGroups(
              options: options,
              active: widget.active && _tab == _NodeTab.groups,
              revision:
                  widget.refreshRevision +
                  widget.groupRevision +
                  _manualGroupRefresh,
            ),
          )
        else
          const SizedBox.shrink(),
        if (_workbench case final session?)
          pane(_NodeTab.policy, ProxyGroupsWorkbench(session: session))
        else
          const SizedBox.shrink(),
      ],
    );
  }

  void _selectTab(_NodeTab tab) {
    if (!widget.active || _tab == tab || _dialogs.isOpen) return;
    _searchDelay?.cancel();
    setState(() {
      _tab = tab;
      _visitedGroups |= tab == _NodeTab.groups;
    });
    _syncWorkbench();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.active || _tab != tab) return;
      final focus = switch (tab) {
        _NodeTab.list => _listTabFocus,
        _NodeTab.groups => _groupsTabFocus,
        _NodeTab.policy => _policyTabFocus,
      };
      focus.requestFocus();
    });
    if (tab == _NodeTab.list) unawaited(_refresh());
  }

  Widget _pageView(
    BuildContext context, {
    required _NodeTab tab,
    required Widget content,
  }) {
    final groups = tab == _NodeTab.groups;
    final policy = tab == _NodeTab.policy;
    final width = MediaQuery.sizeOf(context).width;
    final narrow = width < 640;
    final mobile = SystemVpnScope.maybeOf(context) != null;
    final inset = width >= 1024
        ? 28.0
        : narrow
        ? 16.0
        : 24.0;
    final padding =
        WorkspacePageInsets.maybeOf(context) ??
        EdgeInsets.fromLTRB(
          inset,
          narrow ? 16 : 20,
          inset + (!policy && (groups ? narrow : width < 1200) ? 15 : 0),
          24,
        );
    final header = Row(
      spacing: 8,
      children: [
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: AckwrapTabStrip(
              selected: tab.index,
              indicatorKey: tab == _tab ? _activeIndicator : null,
              children: [
                for (final (id, label, icon, focus) in [
                  (_NodeTab.list, strings.nodeList, Icons.list, _listTabFocus),
                  (
                    _NodeTab.groups,
                    strings.groupNodes,
                    Icons.layers_outlined,
                    _groupsTabFocus,
                  ),
                  if (widget.session != null)
                    (
                      _NodeTab.policy,
                      strings.policyPanel,
                      Icons.folder_special_outlined,
                      _policyTabFocus,
                    ),
                ])
                  AckwrapChoice(
                    label: label,
                    selected: tab == id,
                    tab: true,
                    icon: icon,
                    focusNode: tab == id ? focus : null,
                    onPressed:
                        widget.active &&
                            (id != _NodeTab.groups || widget.optionsApi != null)
                        ? () => _selectTab(id)
                        : null,
                  ),
              ],
            ),
          ),
        ),
        AckwrapIconAction(
          label: policy
              ? strings.refresh
              : groups
              ? strings.refreshNodeGroup
              : strings.refreshNode,
          icon: Icons.refresh,
          size: narrow ? AckwrapButtonSize.row : AckwrapButtonSize.regular,
          variant: AckwrapButtonVariant.ghost,
          onPressed: switch (tab) {
            _NodeTab.policy => _workbench?.refresh,
            _NodeTab.groups =>
              widget.active
                  ? () => setState(() => _manualGroupRefresh++)
                  : null,
            _NodeTab.list => _loading || !_canFilter ? null : _refresh,
          },
        ),
      ],
    );
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        header,
        SizedBox(height: mobile ? 10 : 24),
        if (policy) Expanded(child: content) else content,
      ],
    );
    // The workbench scrolls its own columns below the search controls.
    if (policy) return Padding(padding: padding, child: body);
    final controller = groups ? _groupsScroll : _scroll;
    final view = SingleChildScrollView(
      key: PageStorageKey(groups ? 'node-groups-scroll' : 'nodes-scroll'),
      controller: controller,
      primary: false,
      padding: padding,
      child: body,
    );
    return AckwrapScrollbar(controller: controller, child: view);
  }

  Widget _buildListCard(BuildContext context) {
    final mobile = SystemVpnScope.maybeOf(context) != null;
    return AckwrapCard(
      key: const ValueKey('node-list-card'),
      child: Padding(
        padding: EdgeInsets.all(mobile ? 11 : 21),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: mobile ? 10 : 16,
          children: [
            _NodeActionBar(
              total: _page?.total ?? 0,
              status: _action,
              actions: _commands,
            ),
            if (_facetsFailed)
              AckwrapNotice(
                message: strings.readFilterCountsFailed,
                isError: true,
                actionLabel: strings.retryStatistics,
                onAction: _loadFacets,
              ),
            if (widget.optionsApi != null)
              SourceNodeFilters(
                search: _searchField(),
                facets: _facets,
                selected: _filters,
                onChanged: _canFilter ? _setFilter : null,
              )
            else
              _searchField(),
            if (_readFailed)
              AckwrapNotice(
                message: strings.readNodesFailed,
                isError: true,
                actionLabel: strings.tryAgain,
                onAction: _refresh,
              ),
            LayoutBuilder(
              builder: (_, constraints) =>
                  _buildList(_page?.items ?? const [], constraints.maxWidth),
            ),
            _buildPagination(_page?.total ?? 0),
          ],
        ),
      ),
    );
  }

  Widget _buildList(List<DesktopNode> items, double maxWidth) {
    final empty = Padding(
      padding: EdgeInsets.symmetric(
        vertical: MediaQuery.sizeOf(context).width < 640 ? 24 : 56,
      ),
      child: Center(
        child: Text(
          _loading
              ? strings.readingNode
              : _readFailed
              ? strings.untiedResults
              : _filters.isNotEmpty || _keyword.isNotEmpty
              ? strings.noMatchingNodeWasFound
              : strings.noNodesAvailable,
        ),
      ),
    );
    final mobile =
        AckwrapTokens.of(context).mobile ||
        SystemVpnScope.maybeOf(context) != null;
    final canDelete = _canChange && widget.optionsApi != null;
    if (mobile || MediaQuery.sizeOf(context).width < 640) {
      return _MobileNodeTable(
        key: ValueKey(('mobile-node-table', _listRevision)),
        mobileDialogs: mobile ? _dialogs : null,
        swipeActions: mobile && widget.optionsApi != null,
        flagCodes: _flagCodes,
        onDelete: canDelete ? _deleteNode : null,
        items: items,
        offset: _offset,
        selected: _selected,
        testing: _testing,
        pageSelection: _pageSelection,
        onTogglePage: _canSelect ? (_) => _togglePage() : null,
        onToggleNode: _canChange ? _toggleNode : null,
        onEnabled: _canChange ? _setEnabled : null,
        onPreferred: _canChange ? _setPreferred : null,
        onProbe: _canChange ? (node) => _probe([node]) : null,
        onDetails: _listActive ? _openNode : null,
        empty: empty,
      );
    }
    _NodeRow row(int index) {
      final node = items[index];
      return _NodeRow(
        // A UID can occur in several subscriptions. Do not show it in
        // widget diagnostics.
        key: ObjectKey(node),
        node: node,
        flagCode: _flagCodes[node.name],
        selected: _selected.contains(_selectionKey(node)),
        testing: _testing.contains(node.uid),
        onSelect: _canChange ? (_) => _toggleNode(node) : null,
        onEnabled: _canChange ? () => _setEnabled(node) : null,
        onDelete: canDelete && _canDeleteNode(node)
            ? () => _deleteNode(node)
            : null,
        onProbe: _canChange ? () => _probe([node]) : null,
        onDetails: _listActive ? (view) => _openNode(node, view) : null,
      );
    }

    final english = _NodeRow._english;
    final compact =
        english && maxWidth < MediaQuery.textScalerOf(context).scale(1252);
    final columns = [
      ('', english ? 32 : 40),
      (strings.name, english ? 156 : 192),
      (strings.agreement, english ? 72 : 80),
      (strings.address, english ? 136 : 224),
      (strings.subscriptions5, english ? 100 : 96),
      (strings.delay, english ? 82 : 96),
      (strings.status, 88),
      (english ? strings.enabled : strings.enable, english ? 86 : 80),
      (strings.updateTime, compact ? 84 : 144),
      (strings.operation, compact ? 272 : _NodeRow.actionColumnWidth),
    ];
    return AckwrapTable(
      listKey: ValueKey((_listRevision, _offset)),
      rowKey: (index) => ObjectKey(items[index]),
      rowCount: items.length,
      cellInset: english ? 6 : 12,
      cardViewportWidth: 640,
      minimumWidth: columns.fold<double>(0, (sum, column) => sum + column.$2),
      shrinkWrap: true,
      pinLastColumn: true,
      selected: (index) => _selected.contains(_selectionKey(items[index])),
      firstHeading: AckwrapTableCheckbox(
        density: AckwrapCheckboxDensity.compact,
        label: strings.selectCurrentPage,
        value: _pageSelection,
        onChanged: _canSelect ? (_) => _togglePage() : null,
      ),
      cardHeading: items.isEmpty
          ? null
          : AckwrapTableCheckbox(
              density: AckwrapCheckboxDensity.compact,
              label: strings.selectCurrentPage,
              caption: true,
              value: _pageSelection,
              onChanged: _canSelect ? (_) => _togglePage() : null,
            ),
      columns: columns,
      cells: (context, index) => row(index).cells(context),
      compactRow: (_, index) => row(index),
      empty: empty,
    );
  }

  Widget _buildPagination(int total) => AckwrapPagination(
    labels: desktopPaginationLabels,
    webSpacing: true,
    offset: _offset,
    pageSize: _pageSize,
    total: total,
    pageSizeKey: const ValueKey('node-page-size'),
    onOffsetChanged: _canChange ? (offset) => _load(offset: offset) : null,
    onPageSizeChanged: _canChange
        ? (size) => _load(offset: 0, pageSize: size)
        : null,
  );
}
