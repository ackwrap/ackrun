import 'dart:async';
import 'dart:convert';

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../ackwrap_api.dart' show ApiException, RealtimeEvent;
import '../library_label.dart' show hasLibraryControlCharacters;
import '../node_groups_api.dart' show NodeGroupKind;
import '../reorder_ids.dart';
import '../routing_api.dart';
import 'source_group_members.dart' show SourceGroupPicker;
import 'source_group_widgets.dart' show SourceGroupChoice;
import 'source_widgets.dart' show SourceDialogScope, mobileActionSheetRoute;
import 'table_row_reorder.dart';
import 'workspace_page_insets.dart';
import '../l10n/desktop_language.dart';

part 'routing_geo.dart';
part 'routing_geo_queries.dart';
part 'routing_geo_schedule.dart';
part 'routing_rule_editor.dart';
part 'routing_rule_emoji.dart';
part 'routing_rule_geo_tags.dart';
part 'routing_rule_list.dart';
part 'routing_rule_mixed.dart';
part 'routing_rule_rows.dart';
part 'routing_rule_sharing.dart';
part 'routing_strategy_editor.dart';
part 'routing_subscriptions.dart';
part 'routing_subscription_dialogs.dart';

class RoutingPage extends StatefulWidget {
  const RoutingPage({
    super.key,
    required this.api,
    this.refreshRevision = 0,
    this.realtimeEvents,
  });

  final RoutingApi api;
  final int refreshRevision;
  final Stream<RealtimeEvent>? realtimeEvents;

  @override
  State<RoutingPage> createState() => _RoutingPageState();
}

enum _RuleStatus {
  all,
  enabled,
  disabled;

  const _RuleStatus();

  String get label => switch (this) {
    all => strings.allStatus,
    enabled => strings.enabled,
    disabled => strings.disabled,
  };
}

class _RoutingPageState extends State<RoutingPage> {
  final _scroll = ScrollController();
  final _search = TextEditingController();
  final _strategyDialogs = SourceDialogScope();
  List<DesktopRouteRule>? _rules;

  var _geoKey = GlobalKey<_RoutingGeoSectionState>();
  final _geoSets = ValueNotifier<List<DesktopGeoRuleSet>>([]);
  final _watched = <int>{};
  bool _checkingGeo = false, _geoReadFailed = false;

  void _watchGeo(int id) {
    setState(() {
      _watched.add(id);
      _checkingGeo = true;
      _geoReadFailed = false;
    });
    _geoKey.currentState?.reloadRules();
  }

  void _acceptGeo(List<DesktopGeoRuleSet>? sets) {
    if (!mounted) return;
    if (sets == null) {
      if (_watched.isNotEmpty || _geoSets.value.isNotEmpty) {
        setState(() => _geoReadFailed = true);
      }
      return;
    }
    if (sets.isEmpty && _geoSets.value.isEmpty && _watched.isEmpty) return;
    _geoReadFailed = false;
    _geoSets.value = sets;
    final watched = sets
        .where((r) => r.ruleIds.any(_watched.contains))
        .toList();
    if (_watched.isNotEmpty && !watched.any((r) => r.pending || r.failed)) {
      _watched.clear();
      if (watched.isNotEmpty) {
        AckwrapToastHost.show(
          context,
          '${strings.geoSaved} · Geo ${strings.geoReady}',
          kind: AckwrapToastKind.success,
        );
      }
    }
    setState(() => _checkingGeo = false);
  }

  void _retryGeo(DesktopGeoRuleSet r) => _geoKey.currentState?.retryRule(r);
  int _metadataRevision = 0;
  String? _loadError;
  String _keyword = '';
  String _typeFilter = '';
  _RuleStatus _statusFilter = _RuleStatus.all;
  bool _filtersOpen = false;
  bool _reading = false;
  bool _writing = false;
  bool _sharing = false;
  bool _dialogOpen = false;
  bool _refreshQueued = false;
  int _connectionRevision = 0;
  Route<Object?>? _dialogRoute;

  bool get _busy => _reading || _writing || _dialogOpen;
  bool get _canWrite =>
      !_reading && !_writing && _rules != null && _loadError == null;
  bool get _filtered =>
      _keyword.isNotEmpty ||
      _typeFilter.isNotEmpty ||
      _statusFilter != _RuleStatus.all;

  @override
  void initState() {
    super.initState();
    _requestRefresh();
  }

  @override
  void didUpdateWidget(RoutingPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.api, widget.api)) {
      _connectionRevision++;
      _geoKey = GlobalKey<_RoutingGeoSectionState>();
      _geoSets.value = [];
      _geoReadFailed = false;
      _checkingGeo = false;
      _watched.clear();
      _rules = null;
      _loadError = null;
      _reading = false;
      _writing = false;
      _sharing = false;
      _dismissDialog();
      _requestRefresh();
    } else if (oldWidget.refreshRevision != widget.refreshRevision) {
      _refreshPage();
    }
  }

  @override
  void dispose() {
    _dismissDialog();
    _search.dispose();
    _geoSets.dispose();
    _scroll.dispose();
    super.dispose();
  }

  bool _isCurrent(int revision) => mounted && revision == _connectionRevision;

  void _refreshPage() {
    setState(() => _metadataRevision++);
    _requestRefresh();
  }

  void _requestRefresh() {
    _refreshQueued = true;
    _flushRefresh();
  }

  void _flushRefresh() {
    if (!_refreshQueued || _busy) return;
    _refreshQueued = false;
    setState(() => _reading = true);
    unawaited(_load(widget.api, _connectionRevision));
  }

  Future<void> _load(RoutingApi api, int revision) async {
    List<DesktopRouteRule>? rules;
    String? error;
    try {
      rules = await api.listRules();
    } catch (failure) {
      error = _safeRoutingError(failure, strings.readRouteRulesFailed);
    }
    if (!_isCurrent(revision)) return;
    setState(() {
      if (rules != null) _rules = rules;
      _loadError = error;
      _reading = false;
    });
    _flushRefresh();
  }

  Future<void> _withDialog<T>(
    Widget Function(BuildContext, int) builder, {
    Future<void> Function(int, T?)? onClose,
  }) async {
    if (_dialogOpen) return;
    final revision = _connectionRevision;
    final vpn = context.getInheritedWidgetOfExactType<SystemVpnScope>();
    final navigator = Navigator.of(context, rootNavigator: true);
    final route = DialogRoute<T>(
      context: context,
      themes: InheritedTheme.capture(from: context, to: navigator.context),
      barrierColor: AckwrapTokens.of(context).overlay,
      traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
      builder: (dialogContext) {
        final child = builder(dialogContext, revision);
        if (vpn == null ||
            dialogContext.getInheritedWidgetOfExactType<SystemVpnScope>() !=
                null) {
          return child;
        }
        return SystemVpnScope(
          connected: vpn.connected,
          pending: vpn.pending,
          label: vpn.label,
          toggle: vpn.toggle,
          child: child,
        );
      },
    );
    _dialogRoute = route;
    setState(() => _dialogOpen = true);
    try {
      final result = await navigator.push(route);
      if (_isCurrent(revision)) await onClose?.call(revision, result);
    } finally {
      if (identical(_dialogRoute, route)) _dialogRoute = null;
      if (mounted) {
        setState(() => _dialogOpen = false);
        _flushRefresh();
      }
    }
  }

  void _dismissDialog() {
    _strategyDialogs.dispose();
    final route = _dialogRoute;
    _dialogRoute = null;
    if (route == null) return;
    // A route may belong to the old API even when the workbench is rebuilt
    // in place. Remove its match values and unsaved edits from view.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final navigator = route.navigator;
      if (navigator != null && navigator.mounted && route.isActive) {
        navigator.removeRoute(route);
      }
    });
  }

  Future<String?> _write(
    int revision,
    Future<void> Function() action, {
    required String success,
    required String failure,
    bool refreshOnSuccess = true,
  }) async {
    if (!_isCurrent(revision)) {
      return strings.connectionsHaveBeenSwitchedTryAgain;
    }
    if (_writing) return strings.previousOperationHasNotBeenCompleted;
    try {
      await _runWrite(revision, action, refreshOnSuccess: refreshOnSuccess);
      if (!mounted || revision != _connectionRevision) {
        return strings.connectionsHaveBeenSwitchedTryAgain;
      }
      AckwrapToastHost.show(context, success, kind: AckwrapToastKind.success);
      return null;
    } catch (error) {
      return _safeRoutingError(error, failure);
    }
  }

  Future<void> _runWrite(
    int revision,
    Future<void> Function() action, {
    required bool refreshOnSuccess,
  }) async {
    if (!_isCurrent(revision) || _writing) throw const RouteRuleChanged();
    setState(() => _writing = true);
    var completed = false;
    try {
      await action();
      completed = true;
    } finally {
      if (_isCurrent(revision)) {
        setState(() => _writing = false);
        // The server may renumber priorities, even for rows we didn't edit.
        // On uncertain outcomes, read back rather than retrying a write.
        if (!completed || refreshOnSuccess) _requestRefresh();
      }
    }
  }

  Future<void> _confirmRuleDraft(
    RoutingApi api,
    int revision,
    RouteRuleDraft draft,
    Future<DesktopRouteRule> Function() save,
  ) async {
    final saved = await save();
    if (!_isCurrent(revision)) throw const RouteRuleChanged();
    List<DesktopRouteRule> items;
    try {
      items = await api.listRules();
    } catch (_) {
      throw const RouteRuleWriteUnconfirmed();
    }
    if (!_isCurrent(revision)) throw const RouteRuleChanged();
    if (!items.any((item) => item.id == saved.id && draft.matches(item))) {
      throw const RouteRuleWriteUnconfirmed();
    }
    if (draft.type.isGeoOrMixed && draft.enabled) {
      _watchGeo(saved.id);
    } else {
      _geoKey.currentState?.reloadRules();
    }
    setState(() {
      _rules = items;
      _loadError = null;
    });
  }

  Future<bool> _configureRuleStrategy(
    RoutingApi api,
    int revision,
    RouteRuleDraft draft,
  ) async {
    if (!_isCurrent(revision) || _strategyDialogs.isOpen) return false;
    final result = await _strategyDialogs.show<bool>(
      context,
      (_) => _RuleStrategyDialog.forNewRule(
        name: draft.name,
        requireEnabled: draft.enabled,
        load: api.loadRuleReferenceOptions,
        onSave: (strategy, options) => _runWrite(
          revision,
          () => _confirmRuleDraft(
            api,
            revision,
            draft,
            () => api.createRule(draft, strategy: strategy, options: options),
          ),
          refreshOnSuccess: false,
        ),
        pick: (selected, onChanged) =>
            _pickRuleStrategyNodes(api, selected, onChanged),
      ),
      dismissible: true,
    );
    if (result != true || !mounted || revision != _connectionRevision) {
      return false;
    }
    AckwrapToastHost.show(
      context,
      widget.api.savedMessage(strings.rulesAndProxyStrategiesHaveBeen),
      kind: AckwrapToastKind.success,
    );
    return true;
  }

  Future<void> _editRuleStrategy(DesktopRouteRule rule) async {
    if (!_canWrite || !rule.canEditStrategy) return;
    final api = widget.api;
    await _withDialog<bool>(
      (_, revision) => _RuleStrategyDialog.forExistingRule(
        load: () => api.loadRuleStrategy(rule),
        onSave: (edit, draft) => _runWrite(
          revision,
          () => api.saveRuleStrategy(
            edit,
            draft,
            isCurrent: () => _isCurrent(revision),
          ),
          refreshOnSuccess: true,
        ),
        pick: (selected, onChanged, {required single}) =>
            _pickRuleStrategyNodes(api, selected, onChanged, single: single),
      ),
      onClose: (_, saved) async {
        if (saved != true) return;
        AckwrapToastHost.show(
          context,
          widget.api.savedMessage(strings.proxyStrategyHasBeenRetainedAs),
          kind: AckwrapToastKind.success,
        );
      },
    );
  }

  Future<void> _pickRuleStrategyNodes(
    RoutingApi api,
    Set<String> selected,
    ValueChanged<Set<String>> onChanged, {
    bool single = false,
  }) => _strategyDialogs.show<void>(
    context,
    (_) => SourceGroupPicker(
      options: api.referenceNodes,
      selected: selected,
      onChanged: onChanged,
      single: single,
    ),
    nested: true,
    dismissible: true,
  );

  Future<void> _addGeo() => _edit(null, true);

  Future<void> _edit([DesktopRouteRule? rule, bool newGeo = false]) async {
    if (!_canWrite || (rule != null && !rule.canEdit)) return;
    final api = widget.api;
    await _withDialog<bool>(
      (_, revision) => _RuleEditor(
        api: api,
        newGeo: newGeo,
        existing: rule,
        configureProxy: (draft) => _configureRuleStrategy(api, revision, draft),
        onSave: (draft) {
          Future<DesktopRouteRule> save() => rule == null
              ? api.createRule(draft)
              : api.updateRule(rule, draft);
          final verify =
              !draft.action.isSimple ||
              draft.type.isGeoOrMixed ||
              rule?.manualType?.isGeoOrMixed == true;
          return _write(
            revision,
            () =>
                verify ? _confirmRuleDraft(api, revision, draft, save) : save(),
            success: rule == null
                ? widget.api.savedMessage(strings.draftRulesHaveBeenAddedAnd)
                : widget.api.savedMessage(strings.draftRulesHaveBeenUpdatedAnd),
            failure: strings.ruleSaveUnconfirmedCheckMatchers,
            refreshOnSuccess: !verify,
          );
        },
      ),
    );
  }

  Future<void> _toggle(DesktopRouteRule rule) async {
    if (!_canWrite || _dialogOpen || !rule.canEdit) return;
    final api = widget.api;
    final revision = _connectionRevision;
    final enabled = !rule.enabled;
    final error = await _write(
      revision,
      () => api.setEnabled(rule, enabled),
      success: enabled
          ? widget.api.savedMessage(strings.rulesHaveBeenActivatedInDrafts)
          : widget.api.savedMessage(strings.ruleHasBeenDiscontinuedInDraft),
      failure: strings.couldNotConfirmRuleStatusUpdated,
    );
    if (error == null &&
        _isCurrent(revision) &&
        rule.manualType?.isGeoOrMixed == true) {
      if (enabled) {
        _watchGeo(rule.id);
      } else {
        _geoKey.currentState?.reloadRules();
      }
    }
    _showWriteError(revision, error);
  }

  Future<void> _delete(DesktopRouteRule rule) async {
    if (!_canWrite || !rule.canDelete) return;
    final api = widget.api;
    await _withDialog<bool>(
      (_, _) => _DeleteRuleDialog(rule: rule),
      onClose: (revision, confirmed) async {
        if (confirmed != true) return;
        final error = await _write(
          revision,
          () => api.deleteRule(rule),
          success: widget.api.savedMessage(
            strings.rulesHaveBeenDeletedFromDraft,
          ),
          failure: strings.ruleDeleteUnconfirmed,
        );
        if (error == null && _isCurrent(revision)) {
          _geoKey.currentState?.reloadRules();
        }
        _showWriteError(revision, error);
      },
    );
  }

  void _showWriteError(int revision, String? error) {
    if (error != null && _isCurrent(revision)) {
      AckwrapToastHost.show(context, error, kind: AckwrapToastKind.error);
    }
  }

  Future<void> _details(DesktopRouteRule rule) => _withDialog<void>(
    (_, _) => _RuleDetails(rule: rule, geo: _geoSets, onRetry: _retryGeo),
  );

  Future<void> _showRuleActions(int position, DesktopRouteRule rule) async {
    if (_dialogOpen || _strategyDialogs.isOpen) return;
    final revision = _connectionRevision;
    final route = mobileActionSheetRoute<ValueChanged<DesktopRouteRule>>(
      context,
      sheetKey: const ValueKey('routing-action-sheet'),
      title: _ruleName(rule),
      subtitle: [
        '#${position + 1}',
        if (rule.isProtected) strings.systemDefault,
        _tableRuleType(rule),
        _phoneRuleAction(rule),
      ].join(' · '),
      builder: (context) {
        final theme = Theme.of(context);
        Widget action(
          String key,
          IconData icon,
          String label,
          ValueChanged<DesktopRouteRule>? select, {
          Color? color,
        }) => ListTile(
          key: ValueKey('routing-$key:${rule.id}'),
          leading: Icon(icon, size: 21, color: color),
          title: Text(
            label,
            style: theme.textTheme.bodyLarge?.copyWith(color: color),
          ),
          enabled: select != null,
          onTap: select == null ? null : () => Navigator.pop(context, select),
        );
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(strings.matchValue, style: theme.textTheme.bodySmall),
              subtitle: Text(
                _matchSummary(rule),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (rule.canEdit)
              action(
                'edit',
                Icons.edit_outlined,
                strings.edit,
                _canWrite ? _edit : null,
              ),
            if (rule.canEditStrategy)
              action(
                'edit-strategy',
                Icons.tune,
                strings.editPolicy,
                _canWrite ? _editRuleStrategy : null,
              ),
            action(
              'details',
              Icons.visibility_outlined,
              strings.view,
              _details,
            ),
            if (rule.canDelete)
              action(
                'delete',
                Icons.delete_outline,
                strings.delete,
                _canWrite ? _delete : null,
                color: AckwrapTokens.of(context).error,
              ),
          ],
        );
      },
    );
    _strategyDialogs.track(route);
    final selected = await Navigator.of(
      context,
      rootNavigator: true,
    ).push(route);
    if (!_isCurrent(revision) || selected == null) return;
    // A refresh may have replaced or removed the rule while the sheet was open.
    final current = _rules?.where((item) => item.id == rule.id).firstOrNull;
    if (current != null) selected(current);
  }

  bool get _canShareOrImport => _canWrite && !_dialogOpen && !_sharing;

  Future<void> _shareRules() async {
    if (!_canShareOrImport) return;
    final revision = _connectionRevision;
    final api = widget.api;
    setState(() => _sharing = true);
    try {
      final share = await api.shareRules();
      if (!_isCurrent(revision)) return;
      try {
        await Clipboard.setData(ClipboardData(text: share.code));
      } catch (_) {
        _showWriteError(revision, strings.cannotCopyRuleSharingCodeCheck);
        return;
      }
      if (!mounted || revision != _connectionRevision) return;
      AckwrapToastHost.show(
        context,
        strings.ruleSharingCodesHaveBeenCopied(share.ruleCount.toString()),
        kind: AckwrapToastKind.success,
      );
    } catch (error) {
      _showWriteError(
        revision,
        _safeRoutingError(error, strings.rulesSharingFailedTryAgain),
      );
    } finally {
      if (_isCurrent(revision)) setState(() => _sharing = false);
    }
  }

  Future<void> _openRuleImport() async {
    if (!_canShareOrImport) return;
    final api = widget.api;
    await _withDialog<RuleImportResult>(
      (_, revision) => _RuleImportDialog(
        commit: (code) => _importRules(api, revision, code),
      ),
      onClose: (revision, result) async {
        if (result == null || !mounted || revision != _connectionRevision) {
          return;
        }
        AckwrapToastHost.show(
          context,
          strings.ruleImportCompletedNewUpdate(
            result.created.toString(),
            result.updated.toString(),
          ),
          kind: AckwrapToastKind.success,
        );
      },
    );
  }

  Future<RuleImportResult> _importRules(
    RoutingApi api,
    int revision,
    String code,
  ) async {
    late RuleImportResult result;
    await _runWrite(revision, () async {
      result = await api.importRules(code);
      if (!_isCurrent(revision)) throw const RouteRuleChanged();
      List<DesktopRouteRule> rules;
      try {
        rules = await api.listRules();
      } catch (_) {
        throw const _RuleImportReadbackFailed();
      }
      if (!_isCurrent(revision)) throw const RouteRuleChanged();
      setState(() {
        _rules = rules;
        _loadError = null;
      });
    }, refreshOnSuccess: false);
    return result;
  }

  Future<void> _reorder(List<DesktopRouteRule> snapshot, List<int> ids) async {
    if (!_canWrite ||
        _dialogOpen ||
        _filtered ||
        !identical(snapshot, _rules)) {
      return;
    }
    final revision = _connectionRevision;
    final api = widget.api;
    setState(() {
      _writing = true;
      _rules = rowsInIdOrder(snapshot, ids, (row) => row.id);
    });
    try {
      final latest = await api.reorderRules(snapshot, ids);
      if (!mounted || revision != _connectionRevision) return;
      setState(() => _rules = latest);
      AckwrapToastHost.show(
        context,
        widget.api.savedMessage(strings.orderOfRulesHasBeenKept),
        kind: AckwrapToastKind.success,
      );
    } catch (error) {
      if (!_isCurrent(revision)) return;
      setState(() => _rules = snapshot);
      _refreshQueued = true;
      _showWriteError(
        revision,
        error is RouteRuleChanged
            ? strings.orderOfRulesOrFixedEntries
            : _safeRoutingError(error, strings.ruleOrderUnconfirmedReloading),
      );
    } finally {
      if (_isCurrent(revision)) {
        setState(() => _writing = false);
        _flushRefresh();
      }
    }
  }

  bool _matches(DesktopRouteRule rule) {
    if (_statusFilter != _RuleStatus.all &&
        rule.enabled != (_statusFilter == _RuleStatus.enabled)) {
      return false;
    }
    if (_typeFilter == 'other'
        ? rule.manualType != null
        : _typeFilter.isNotEmpty && rule.ruleType != _typeFilter) {
      return false;
    }
    if (_keyword.isEmpty) return true;
    bool contains(String value) => value.toLowerCase().contains(_keyword);
    return [
          rule.name,
          _ruleName(rule),
          rule.ruleType,
          _ruleTypeLabel(rule),
          rule.outbound,
          _ruleActionLabel(rule.outbound),
        ].any(contains) ||
        rule.values.any(contains) ||
        rule.directDomains.any(contains);
  }

  @override
  Widget build(BuildContext context) {
    final rules = _rules;
    final visible =
        rules?.indexed.where((entry) => _matches(entry.$2)).toList() ?? [];
    final error = _loadError;
    final mobile = SystemVpnScope.maybeOf(context) != null;
    final width = MediaQuery.sizeOf(context).width;
    final narrow = width < 640;
    final inset = width >= 1024 ? 28.0 : (narrow ? 16.0 : 24.0);
    // The deployed page reserves the vertical scroll gutter on these layouts.
    final end = inset + (mobile && narrow ? 0 : (width < 1600 ? 15 : 0));
    final view = SingleChildScrollView(
      key: const ValueKey('routing-scroll'),
      controller: _scroll,
      padding:
          WorkspacePageInsets.maybeOf(context) ??
          EdgeInsets.fromLTRB(inset, narrow ? 16 : 20, end, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _RoutingGeoSection(
            key: _geoKey,
            onRules: _acceptGeo,
            api: widget.api,
            refreshRevision: _metadataRevision,
            events: widget.realtimeEvents,
          ),
          SizedBox(height: mobile ? 10 : 16),
          _RoutingSection(
            key: const ValueKey('routing-list-section'),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _RoutingActionBar(
                  title: Text(
                    strings.proxyRouteAndEquipmentRules,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  menuLabel: _filtered
                      ? strings.ruleOperationFiltering
                      : strings.ruleOperation,
                  compactWidth: 780,
                  actions: [
                    (
                      _filtersOpen
                          ? strings.closeFilter
                          : _filtered
                          ? strings.filterEnable
                          : strings.filter,
                      Icons.filter_alt_outlined,
                      () => setState(() => _filtersOpen = !_filtersOpen),
                    ),
                    (
                      _sharing ? strings.sharing : strings.share,
                      Icons.share_outlined,
                      _canShareOrImport ? _shareRules : null,
                    ),
                    (
                      strings.importData,
                      Icons.file_upload_outlined,
                      _canShareOrImport ? _openRuleImport : null,
                    ),
                    (strings.geoRules, Icons.add, _canWrite ? _addGeo : null),
                    (strings.customRules, Icons.add, _canWrite ? _edit : null),
                    (
                      strings.refresh,
                      Icons.refresh,
                      _reading || _writing ? null : _refreshPage,
                    ),
                  ],
                ),
                if (_filtersOpen) ...[
                  SizedBox(height: mobile ? 10 : 12),
                  _RuleFilters(
                    search: _search,
                    status: _statusFilter,
                    type: _typeFilter,
                    visibleCount: visible.length,
                    totalCount: rules?.length,
                    onSearch: (text) =>
                        setState(() => _keyword = text.trim().toLowerCase()),
                    onStatus: (value) => setState(() => _statusFilter = value),
                    onType: (value) => setState(() => _typeFilter = value),
                    onClear: _filtered
                        ? () => setState(() {
                            _search.clear();
                            _keyword = _typeFilter = '';
                            _statusFilter = _RuleStatus.all;
                          })
                        : null,
                  ),
                ],
                if (error != null) ...[
                  const SizedBox(height: 10),
                  AckwrapNotice(
                    message: rules == null
                        ? error
                        : strings.belowLastResultAndCannotBe(error.toString()),
                    isError: true,
                  ),
                ],
                SizedBox(height: mobile ? 10 : 16),
                _RoutingTable(
                  geo: _geoSets.value,
                  rows: visible,
                  message: rules == null
                      ? (_reading
                            ? strings.readingRouteRules2
                            : strings.noDataAvailable)
                      : rules.isEmpty
                      ? strings.noWayOutOfIt
                      : strings.thereNoRulesThatMeetCurrent,
                  onDetails: _details,
                  onShowActions: _showRuleActions,
                  onEdit: _canWrite ? _edit : null,
                  onEditStrategy: _canWrite ? _editRuleStrategy : null,
                  onToggle: _canWrite ? _toggle : null,
                  onDelete: _canWrite ? _delete : null,
                  sort: rules == null
                      ? null
                      : TableRowReorder(
                          snapshot: rules,
                          ids: [for (final rule in rules) rule.id],
                          locked: {
                            for (final rule in rules)
                              if (rule.fixedOrder) rule.id,
                          },
                          onSave: _canWrite && !_filtered && !_dialogOpen
                              ? (ids) => _reorder(rules, ids)
                              : null,
                        ),
                ),
              ],
            ),
          ),
          if (_geoSets.value.isNotEmpty) ...[
            SizedBox(height: mobile ? 10 : 16),
            _RoutingSection(
              key: const ValueKey('routing-geo-usage'),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: mobile ? 10 : 16,
                children: [
                  Row(
                    spacing: 8,
                    children: [
                      const Icon(Icons.layers_outlined, size: 17),
                      Expanded(
                        child: Text(
                          strings.geoReferenced,
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                      ),
                      if (!_geoReadFailed)
                        _GeoPill(
                          '${strings.geoReady} '
                          '${_geoSets.value.where((r) => r.status == "ready").length}/${_geoSets.value.length}',
                        ),
                    ],
                  ),
                  if (_geoReadFailed)
                    AckwrapNotice(
                      message: strings.geoReadFailed,
                      isError: true,
                      actionLabel: strings.refreshStatus,
                      onAction: _geoKey.currentState?.reloadRules,
                    )
                  else
                    _GeoSetList(
                      sets: _geoSets.value,
                      ruleNames: {
                        for (final rule in rules ?? const <DesktopRouteRule>[])
                          rule.id: _ruleName(rule),
                      },
                      onRetry: _retryGeo,
                    ),
                ],
              ),
            ),
          ],
          SizedBox(height: mobile ? 10 : 16),
          _RoutingSubscriptionsSection(
            key: ObjectKey(widget.api),
            api: widget.api,
            refreshRevision: _metadataRevision,
            events: widget.realtimeEvents,
            onRulesChanged: () {
              _geoKey.currentState?.reloadRules();
              _requestRefresh();
            },
          ),
        ],
      ),
    );
    final watched = _geoSets.value
        .where((r) => r.ruleIds.any(_watched.contains))
        .toList();
    final failed = watched.where((r) => r.failed).firstOrNull;
    final active = watched.where((r) => r.status == 'syncing').firstOrNull;
    final summary = _geoReadFailed
        ? strings.geoReadFailed
        : _checkingGeo || watched.isEmpty
        ? strings.geoPreparing
        : failed != null
        ? "${failed.tag} · ${_geoState(failed)}"
        : "${active?.tag ?? 'Geo'} · ${_geoSummary(watched)}";
    return Stack(
      children: [
        AckwrapScrollbar(controller: _scroll, child: view),
        if (_watched.isNotEmpty)
          Positioned(
            left: inset,
            right: inset,
            bottom: 12,
            child: SafeArea(
              top: false,
              child: Align(
                alignment: Alignment.bottomCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: Material(
                    color: Theme.of(context).colorScheme.surface,
                    borderRadius: BorderRadius.circular(12),
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        AckwrapNotice(
                          message: '${strings.geoSaved} · $summary',
                          isError: _geoReadFailed || failed != null,
                          actionLabel: _geoReadFailed || failed != null
                              ? strings.tryAgain
                              : null,
                          onAction: _geoReadFailed
                              ? _geoKey.currentState?.reloadRules
                              : failed == null
                              ? null
                              : () => _retryGeo(failed),
                          onDismiss: () => setState(_watched.clear),
                        ),
                        if (!_geoReadFailed && failed == null)
                          LinearProgressIndicator(
                            minHeight: 3,
                            value: active != null && active.progress >= 0
                                ? active.progress / 100
                                : null,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

String _safeRoutingError(Object error, String fallback) => switch (error) {
  RouteRuleWriteUnconfirmed() => strings.submittedButNotConfirmedFromList,
  RouteRuleChanged() => strings.rulesHaveBeenChangedOrCannot,
  ApiException(statusCode: 401) => strings.accessDeniedCheckTotokenInConnection,
  ApiException(statusCode: 403) => strings.serviceHasRefusedThisOperationAnd,
  ApiException(statusCode: 404) => strings.serviceHasNotFoundMatchingFunction,
  ApiException(statusCode: 409) => strings.changeNameOfRuleToExisting,
  TimeoutException() => strings.serverRespondedTimedOut(fallback.toString()),
  _ => fallback,
};
