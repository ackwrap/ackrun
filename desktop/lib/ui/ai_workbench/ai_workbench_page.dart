import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show max;
import 'dart:typed_data' show BytesBuilder;

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart' show ValueListenable, mapEquals;
import 'package:flutter/services.dart';

import '../../ackwrap_api.dart';
import '../../ai_workbench/ai_tray.dart';
import '../window_title_bar.dart';
import '../../ai_workbench/ai_client_environment.dart';
import '../../ai_workbench/ai_client_integrator.dart';
import '../../ai_workbench/ai_local_model_services.dart';
import '../../ai_workbench/ai_provider_presets.dart';
import '../../ai_workbench/ai_local_sessions.dart';
import '../../ai_workbench/ai_local_report.dart';
import '../../ai_workbench/ai_local_insights.dart';
import '../../ai_workbench/native_compaction.dart';
import '../../ai_workbench/session_monitor.dart';
import '../../desktop_preferences.dart';
import '../../ai_workbench/ai_model_metadata.dart';
import '../../ai_workbench/ai_subscription_scanner.dart';
import '../../l10n/desktop_language.dart';
import '../advanced_tool_widgets.dart';

export '../../ai_workbench/ai_provider_presets.dart';

part 'ai_clients_panel.dart';
part 'ai_model_catalog.dart';
part 'ai_backup.dart';
part 'ai_network_exit.dart';
part 'ai_reminders.dart';
part 'ai_client_projects.dart';
part 'ai_gateway_metrics.dart';
part 'ai_library.dart';
part 'ai_editors.dart';
part 'ai_history.dart';
part 'ai_sessions.dart';
part 'ai_resources.dart';
part 'ai_resource_editor.dart';
part 'ai_provider_accounts.dart';
part 'ai_model_picker.dart';
part 'ai_gateway_settings.dart';
part 'ai_route_topology.dart';
part 'ai_usage_analytics.dart';
part 'ai_local_insights.dart';
part 'ai_session_monitor.dart';

typedef AiCall = Future<Object?> Function(
  ManagementRoute route, {
  Object? body,
  Map<String, String>? query,
});
typedef _Row = Map<String, dynamic>;
List<_Row> _rows(Object? items) =>
    (items as List? ?? const []).map((v) => _Row.from(v as Map)).toList();

// Match the painted height of the picker and the search field. A minimum
// height on InputDecorator alone can leave an unpainted gap below the fill.
const _aiFieldPadding = EdgeInsets.symmetric(horizontal: 10, vertical: 8);

// Use the same field geometry for page actions and dialog actions.
Widget _aiAction({
  Key? key,
  required String label,
  required VoidCallback? onPressed,
  IconData? icon,
  AckwrapButtonVariant variant = AckwrapButtonVariant.secondary,
}) => AckwrapActionButton(
  key: key,
  label: label,
  icon: icon,
  variant: variant,
  size: AckwrapButtonSize.field,
  onPressed: onPressed,
);

Future<T?> _showAiDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
}) => showDialog<T>(
  context: context,
  barrierDismissible: barrierDismissible,
  builder: (dialog) {
    final theme = Theme.of(dialog);
    ButtonStyle action(AckwrapButtonVariant variant) => ackwrapButtonStyle(
      dialog,
      size: AckwrapButtonSize.field,
      variant: variant,
    );
    return Theme(
      data: theme.copyWith(
        dialogTheme: theme.dialogTheme.copyWith(
          titleTextStyle: theme.textTheme.titleMedium,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(
              AckwrapTokens.of(dialog).radiusMedium,
            ),
          ),
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: action(AckwrapButtonVariant.primary),
        ),
        textButtonTheme: TextButtonThemeData(
          style: action(AckwrapButtonVariant.ghost),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: action(AckwrapButtonVariant.secondary),
        ),
      ),
      child: Builder(builder: builder),
    );
  },
);

Widget _aiSwitch(
  BuildContext context, {
  Key? key,
  Widget? title,
  required bool value,
  required ValueChanged<bool>? onChanged,
}) {
  final t = AckwrapTokens.of(context);
  final control = Transform.scale(
    scale: t.compact ? .76 : 1,
    alignment: title == null
        ? Alignment.center
        : AlignmentDirectional.centerEnd.resolve(Directionality.of(context)),
    transformHitTests: false,
    child: Switch(
      key: title == null ? key : null,
      value: value,
      onChanged: onChanged,
      materialTapTargetSize: t.tapTargets,
      activeTrackColor: t.buttonPrimary,
      activeThumbColor: t.buttonText,
      inactiveTrackColor: t.border,
      inactiveThumbColor: t.secondary,
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
    ),
  );
  if (title == null) return control;
  return MergeSemantics(
    key: key,
    child: ListTile(
      contentPadding: EdgeInsets.zero,
      title: title,
      trailing: control,
      enabled: onChanged != null,
      onTap: onChanged == null ? null : () => onChanged(!value),
    ),
  );
}

Widget _aiSelect({
  Key? key,
  String? label,
  required String? value,
  required List<DropdownMenuItem<String>> items,
  required ValueChanged<String?>? onChanged,
}) => AckwrapSelect<String>(
  key: key,
  label: label,
  controlled: true,
  contentPadding: _aiFieldPadding,
  value: value,
  items: items,
  onChanged: onChanged,
);

Widget _itemWithActions({
  required List<Widget> summary,
  required List<Widget> actions,
}) => LayoutBuilder(
  builder: (context, box) {
    if (box.maxWidth >= 540) return Row(children: [...summary, ...actions]);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 6,
      children: [
        Row(children: summary),
        Wrap(
          alignment: WrapAlignment.end,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: actions,
        ),
      ],
    );
  },
);

enum _Tab {
  overview,
  usage,
  sessions,
  monitor,
  insights,
  clients,
  resources,
  providers,
  models,
  routes,
  history,
  settings,
}

class AiWorkbenchPage extends StatefulWidget {
  const AiWorkbenchPage({
    super.key,
    required this.call,
    this.refreshRevision = 0,
    this.clientIntegrator,
    this.clientPlatform = const AiClientPlatform(),
    this.onOpenMcpSettings,
    this.tray,
    this.backupFiles = const AiBackupFiles(),
    this.realtimeEvents,
    this.windowVisibility,
    this.localModelServicesProbe,
    this.localReport,
  });
  final AiCall? call;
  final AiTrayController? tray;
  final AiBackupFiles backupFiles;
  final int refreshRevision;
  final AiClientIntegrator? clientIntegrator;
  final AiClientPlatform clientPlatform;
  final VoidCallback? onOpenMcpSettings;
  final Stream<RealtimeEvent>? realtimeEvents;
  final ValueListenable<bool>? windowVisibility;
  final LocalModelServiceProbe? localModelServicesProbe;
  final AiLocalReport? localReport;
  @override
  State<AiWorkbenchPage> createState() => _AiWorkbenchPageState();
}

class _AiWorkbenchPageState extends State<AiWorkbenchPage> {
  _Tab _tab = _Tab.overview;
  _Row _status = {}, _history = {};
  List<_Row>? _quotaSnapshot;
  Timer? _quotaTicker;
  int _quotaGeneration = 0;
  bool _quotaBusy = false;
  String? _quotaError;
  final Map<String, _Row> _providerTests = {};
  int _exitRevision = 0;
  String? _coreStatus;
  String? _networkSignature;
  final _modelFetches = <String, Object>{};
  bool _importingAccounts = false;
  final _modelRefresh = <String, ({String signature, DateTime time})>{};
  List<AiClientStatus> _cliStatuses = const [];
  GrokDefaults? _grok;
  bool get _grokInstalled => _grok != null;
  String? _error, _key, _historyError;
  bool _busy = false;
  int _revision = 0;
  final _port = TextEditingController(text: '3426');
  StreamSubscription<RealtimeEvent>? _realtimeSub;
  Timer? _realtimeTimer, _recoveryTimer, _summaryTimer;
  int _cliRevision = 0;
  Map<AiCliClient, bool?> _cliChecks = {};
  bool _realtimePending = false;
  bool _liveReading = false;
  bool _historyDirty = false;
  bool _prefsLoaded = false;
  int _pickerGeneration = 0;
  Future<void> _prefsQueue = Future<void>.value();

  void _persistPicker() {
    final call = widget.call;
    if (call == null || !_prefsLoaded) return;
    final generation = _pickerGeneration;
    final next = {
      'favorites': _favoriteModels.toList(),
      'recent_models': _recentModels.toList(),
    };
    _prefsQueue = _prefsQueue.then((_) async {
      if (generation != _pickerGeneration) return;
      try {
        await call(
          ManagementRoute.postAiWorkspace,
          body: {'action': 'model_preferences', 'settings': next},
        );
      } catch (e) {
        if (mounted && generation == _pickerGeneration) {
          setState(() => _error = advancedToolError(e));
        }
      }
    });
  }

  int _period = 7, _historyRevision = 0;
  String _dimension = '', _dimensionValue = '';
  bool _failedOnly = false, _compactionsOnly = false;
  String _sessionClient = '', _sessionProject = '';
  _Row _sessionData = {};
  List<_Row> _resources = [];
  int _resourceGeneration = 0, _resourceSearchGeneration = 0;
  String _resourceScope = '', _resourceKind = '', _resourceQuery = '';
  bool _resourceLoading = false;
  String? _resourceError, _resourceNotice;
  final _sessionCursors = <_Row>[];
  bool _loadingPage = false;
  _Row _pageData = {};
  final _cursors = <_Row>[];
  Timer? _searchTimer;
  bool get _partialRetention {
    final days = workspaceSettings['retention_days'] as int? ?? 0;
    return days > 0 && days < _period;
  }

  Future<void> _reloadHistory({bool live = false}) async {
    final call = widget.call;
    if (_tab == _Tab.sessions) return _reloadSessions(live: live);
    final page = _tab == _Tab.history;
    if (call == null ||
        !available ||
        (page && live && (_cursors.isNotEmpty || _searchTimer != null))) {
      return;
    }
    final stamp = ++_historyRevision;
    if (page && !live && !_loadingPage) setState(() => _loadingPage = true);
    try {
      final data = _Row.from(
        await (page
                ? call(
                    ManagementRoute.postAiHistory,
                    query: {'days': '$_period'},
                    body: {
                      'dimension': _dimension,
                      'value': _dimensionValue,
                      'failed': _failedOnly,
                      'query': _historyQuery,
                      if (_compactionsOnly) 'compactions_only': true,
                      if (_cursors.isNotEmpty) ..._cursors.last,
                    },
                  )
                : call(
                    ManagementRoute.getAiHistory,
                    query: {
                      'days': _period == 90 ? '180' : '90',
                      'window': '$_period',
                    },
                  ))
            as Map,
      );
      if (!mounted || stamp != _historyRevision) return;
      setState(() {
        _historyError = null;
        if (page) {
          _loadingPage = false;
          _pageData = data;
        } else {
          _history = data;
        }
      });
    } catch (e) {
      if (mounted && stamp == _historyRevision) {
        setState(() {
          _loadingPage = false;
          _historyError = advancedToolError(e);
        });
      }
    }
  }

  void _changePeriod(int days) {
    if (days == _period) return;
    setState(() {
      _period = days;
      _sessionCursors.clear();
      _sessionData = {};
      _history = {};
    });
    _changePage();
  }

  void _changePage({int delta = 0, bool defer = false}) {
    _searchTimer?.cancel();
    _searchTimer = null;
    setState(() {
      if (delta > 0) {
        _cursors.add({
          'before_time': _pageData['next_time'],
          'before_id': _pageData['next_id'],
        });
      } else if (delta < 0) {
        _cursors.removeLast();
      } else {
        _cursors.clear();
      }
      _historyRevision++;
      _historyError = null;
      _loadingPage = _tab == _Tab.history;
      _pageData = {};
    });
    if (defer) {
      _searchTimer = Timer(const Duration(milliseconds: 300), () {
        _searchTimer = null;
        unawaited(_reloadHistory());
      });
    } else {
      unawaited(_reloadHistory());
    }
  }

  String _keyName(String id) {
    for (final k in _gatewayKeys) {
      if (k['id'] == id) return k['name'] as String? ?? id;
    }
    return id;
  }

  final Set<String> _favoriteModels = {};
  final List<String> _recentModels = [];
  String _providerSearch = '';
  String _modelSearch = '';
  bool _modelOnlyFav = false;
  final _installedReader = AiLocalReport.installed();
  AiLocalReport get _localReport => widget.localReport ?? _installedReader;
  AiLocalUsageBucket? _localSessionsBucket;
  int _localGeneration = 0, _previewRevision = 0;
  bool _localScanning = false, _localServer = false, _localSaving = false;
  bool _localRefreshing = false;
  bool _localPrefsReady = false;
  bool _localReportReady = false;
  bool _clearingIndex = false;
  bool get _localBusy => _localScanning || _localRefreshing || _localSaving;
  String? _localError;
  LocalPreferences _localPrefs = const LocalPreferences();
  late final SessionMonitor _monitor = _createMonitor();
  NativeCompaction? _monitorClient;
  MonitorOrder _monitorOrder = MonitorOrder.pressure;
  int _monitorLimit = 20;
  LocalInsights _insights = LocalInsights.analyze(
    const [],
    const LocalPreferences(),
  );
  final _localSummaries = <int, AiLocalUsageSummary>{};
  String _localSummaryDay = '';
  int _localDays = 7;
  bool _localSessionsEnabled = false;
  String _localSessionsQuery = '';
  List<AiLocalSessionEntry> _localSessionsItems = const [];
  List<AiLocalSessionEntry> _localSource = const [];
  Map<String, LocalModelPrices?> _localPrices = const {};
  String _environment = 'native';
  List<String> _distributions = const [];
  AiClientIntegrator? _wslIntegrator;
  String? _environmentError, _projectNotice, _launching;
  bool _projectFailed = false;
  final _restartByEnvironment = <String, Set<AiCliClient>>{};
  Set<AiCliClient> get _cliRestartNeeded =>
      _restartByEnvironment.putIfAbsent(_environment, () => <AiCliClient>{});
  final _knownDependencies = <String, List<AiClientStatus>>{};
  String _historyQuery = '';

  void _openHistoryFiltered(
    String dimension,
    String value, {
    bool compactionsOnly = false,
  }) {
    _compactionsOnly = compactionsOnly;
    _dimension = dimension;
    _dimensionValue = value;
    _historyQuery = '';
    _failedOnly = false;
    _tab = _Tab.history;
    _changePage();
  }

  void _toggleFavoriteModel(String key) {
    if (!_prefsLoaded) {
      setState(() => _error = strings.aiStoreFailed);
      return;
    }
    setState(() {
      if (!_favoriteModels.add(key)) _favoriteModels.remove(key);
    });
    _persistPicker();
  }

  void _recordRecentModel(String key) {
    if (!_prefsLoaded) return;
    setState(() {
      _recentModels.remove(key);
      _recentModels.insert(0, key);
      if (_recentModels.length > 12) _recentModels.removeLast();
    });
    _persistPicker();
  }

  Future<AiModelSelection?> _pickGlobalModel({
    bool allowRoutes = true,
    bool allowCustom = true,
    String? filterProviderId,
    String? initialValue,
    String? title,
  }) async {
    final picked = await showAiModelPicker(
      context,
      providers: providers,
      routes: routes,
      providerTests: _providerTests,
      favorites: _favoriteModels,
      recentKeys: _recentModels,
      onToggleFavorite: _toggleFavoriteModel,
      allowRoutes: allowRoutes,
      allowCustom: allowCustom,
      filterProviderId: filterProviderId,
      initialValue: initialValue,
      title: title,
    );
    if (mounted && picked != null && !picked.isCustom) {
      _recordRecentModel(picked.uniqueKey);
    }
    return picked;
  }

  Future<void> _quickSwitchGateway() async {
    final picked = await _pickGlobalModel(
      allowRoutes: true,
      allowCustom: false,
      initialValue: _status['model'] == null
          ? 'route:$source'
          : '$source:${_status['model']}',
      title: strings.aiQuickSwitch,
    );
    if (!mounted || picked == null) return;
    if (picked.isRoute) {
      final group = routes.where((r) => r['id'] == picked.routeId).firstOrNull;
      if (group != null) await _activate(group);
    } else if (picked.providerId != null) {
      final prov = providers
          .where((p) => p['id'] == picked.providerId)
          .firstOrNull;
      if (prov != null) await _activate(prov, model: picked.modelId);
    }
  }

  static Future<String> _windowsLoginPath() async {
    try {
      return await ackwrapWindowChannel.invokeMethod<String>('aiClientPath') ??
          '';
    } on PlatformException {
      return '';
    }
  }

  AiClientIntegrator get _nativeIntegrator =>
      widget.clientIntegrator ??
      const AiClientIntegrator(windowsLoginPath: _windowsLoginPath);

  AiClientIntegrator get _integrator => _wslIntegrator ?? _nativeIntegrator;

  void _updateState(VoidCallback fn) => setState(fn);

  bool get running => _status['running'] == true;
  bool get available => widget.call != null && _status['available'] == true;
  List<_Row> get providers => _rows(_status['workspace']?['providers']);
  List<_Row> get routes => _rows(_status['workspace']?['routes']);
  _Row get workspaceSettings => _status['workspace']?['settings'] is Map
      ? _Row.from(_status['workspace']!['settings'] as Map)
      : const {'retention_days': 30};
  String get source => _status['source'] ?? '';
  String get _destination => [
    _name(source),
    if (_status['model'] != null) _status['model'],
  ].join('  /  ');
  String get endpoint =>
      'http://127.0.0.1:${_status['port']}${_status['protocol'] == 'openai' ? '/v1' : ''}';
  String _name(String id) =>
      [
        ...providers,
        ...routes,
      ].where((p) => p['id'] == id).firstOrNull?['name'] ??
      '—';
  bool _active(String id) {
    if (!running) return false;
    final intent = workspaceSettings['intent'] is Map
        ? _Row.from(workspaceSettings['intent'] as Map)
        : const <String, dynamic>{};
    final roots = <String>{
      if (source.isNotEmpty) source,
      for (final project in _allProjects)
        if ((project['source'] ?? '') != '') project['source'] as String,
      for (final binding in _clientBindings)
        if (binding['enabled'] == true &&
            (binding['source'] as String? ?? '').isNotEmpty)
          binding['source'] as String,
      for (final rule in _conditionRules)
        if (rule['enabled'] == true &&
            (rule['target_source'] as String? ?? '').isNotEmpty)
          rule['target_source'] as String,
      if (intent['enabled'] == true) ...[
        if ((intent['classifier_source'] as String? ?? '').isNotEmpty)
          intent['classifier_source'] as String,
        if (intent['intent_targets'] is Map)
          for (final v in (intent['intent_targets'] as Map).values)
            if (v is String && v.isNotEmpty) v,
      ],
    };
    final visited = <String>{};
    bool uses(String targetId) {
      if (targetId == id) return true;
      if (!visited.add(targetId)) return false;
      final r = routes.where((x) => x['id'] == targetId).firstOrNull;
      if (r == null) return false;
      for (final m in _rows(r['members'])) {
        final childRoute = m['route'] as String? ?? '';
        if (childRoute.isNotEmpty && uses(childRoute)) return true;
        if (m['provider'] == id) return true;
      }
      return false;
    }

    return roots.any(uses);
  }

  @override
  void initState() {
    super.initState();
    widget.windowVisibility?.addListener(_visibilityChanged);
    _subscribeRealtime();
    widget.tray?.intent.addListener(_trayRequested);
    _refresh();
    unawaited(_restoreIndex());
  }

  void _trayRequested() {
    if (!mounted || _busy || widget.tray?.intent.value == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || _busy) return;
      final request = widget.tray?.intent.value;
      if (request == null) return;
      widget.tray?.intent.value = null;
      if (request.kind == 'open') return;
      if (request.kind == 'usage' || request.kind == 'history') {
        _go(request.kind == 'usage' ? _Tab.usage : _Tab.history);
        return;
      }
      if (ModalRoute.of(context)?.isCurrent == false) return;
      final fresh = await _sendAndReturn(ManagementRoute.getAiStatus);
      if (!mounted || fresh == null) return;
      if (!running ||
          fresh['instance'] != request.instance ||
          fresh['switch_revision'] != request.revision) {
        setState(() => _error = strings.aiModelsChanged);
        return;
      }
      if (request.kind == 'picker') {
        await _quickSwitchGateway();
        return;
      }
      final p = _profiles
          .where(
            (v) =>
                v['id'] == request.profile &&
                v['updated_at'] == request.updated,
          )
          .firstOrNull;
      if (p == null) {
        setState(() => _error = strings.aiModelsChanged);
        return;
      }
      setState(() => _tab = _Tab.clients);
      await _refreshCliStatuses();
      if (mounted &&
          _status['instance'] == request.instance &&
          _status['switch_revision'] == request.revision) {
        await _applyProfile(p);
      }
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  bool get _visible => widget.windowVisibility?.value ?? true;
  bool _resourcesDirty = false;

  void _visibilityChanged() {
    if (!_visible) {
      _realtimeTimer?.cancel();
      _realtimeTimer = null;
      _recoveryTimer?.cancel();
      // An inactive timer can still own an in-flight history read.
      if (_summaryTimer?.isActive == true) {
        _summaryTimer!.cancel();
        _summaryTimer = null;
      }
      return;
    }
    if (_resourcesDirty && _tab == _Tab.resources) {
      unawaited(_loadResources());
    }
    _resourcesDirty = false;
    if (_realtimePending || _tab == _Tab.routes) _queueLiveRefresh();
    _scheduleHistory();
  }

  void _subscribeRealtime() {
    _realtimeSub?.cancel();
    _realtimeSub = widget.realtimeEvents?.listen((event) {
      if (_exitChanged(event)) {
        _updateState(() {
          _coreStatus = event.runtimeStatus;
          _invalidateExitTests();
        });
      }
      if (!event.type.startsWith('ai.') &&
          event.type != 'local.realtime.connected') {
        return;
      }
      if (event.type == 'ai.request' ||
          event.type == 'local.realtime.connected') {
        _historyDirty = true;
      }
      if (_tab == _Tab.resources &&
          (event.type == 'ai.gateway' ||
              event.type == 'local.realtime.connected')) {
        if (_visible) {
          unawaited(_loadResources());
        } else {
          _resourcesDirty = true;
        }
      }
      _queueLiveRefresh();
    });
  }

  void _scheduleRecovery() {
    _recoveryTimer?.cancel();
    if (!_visible || !running || _tab != _Tab.routes) return;
    final remaining = [
      for (final seat in _rows(_telemetry?['members']))
        if ((seat['cooldown_sec'] as int? ?? 0) > 0)
          seat['cooldown_sec'] as int,
    ];
    if (remaining.isEmpty) return;
    remaining.sort();
    _recoveryTimer = Timer(
      Duration(seconds: remaining.first),
      _queueLiveRefresh,
    );
  }

  void _scheduleHistory() {
    if (!_visible || !_historyDirty || _summaryTimer != null) return;
    if (![
      _Tab.overview,
      _Tab.usage,
      _Tab.history,
      _Tab.sessions,
    ].contains(_tab)) {
      return;
    }
    _summaryTimer = Timer(const Duration(seconds: 1), () async {
      if (!mounted) return;
      _historyDirty = false;
      await _reloadHistory(live: true);
      _summaryTimer = null;
      if (mounted) _scheduleHistory();
    });
  }

  void _queueLiveRefresh() {
    _realtimePending = true;
    if (!_visible || _busy || _liveReading || _realtimeTimer != null) return;
    _realtimeTimer = Timer(const Duration(milliseconds: 350), () async {
      _realtimeTimer = null;
      final call = widget.call;
      if (_busy || call == null || !mounted) return;
      _realtimePending = false;
      _liveReading = true;
      final revision = _revision;
      try {
        final next = _Row.from(await call(ManagementRoute.getAiStatus) as Map);
        if (!mounted || revision != _revision) {
          _realtimePending = true;
          return;
        }
        if (next['running'] != true ||
            next['instance'] != _status['instance']) {
          _key = null;
        }
        setState(() => _setWorkbenchStatus(next));
        _scheduleRecovery();
        _scheduleHistory();
      } catch (e) {
        if (mounted && revision == _revision) {
          setState(() => _error = advancedToolError(e));
        }
      } finally {
        _liveReading = false;
        if (mounted && _realtimePending) _queueLiveRefresh();
      }
    });
  }

  @override
  void didUpdateWidget(AiWorkbenchPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.windowVisibility != oldWidget.windowVisibility) {
      oldWidget.windowVisibility?.removeListener(_visibilityChanged);
      widget.windowVisibility?.addListener(_visibilityChanged);
      _visibilityChanged();
    }
    if (widget.tray != oldWidget.tray) {
      oldWidget.tray?.intent.removeListener(_trayRequested);
      widget.tray?.intent.addListener(_trayRequested);
      _trayRequested();
    }
    if (widget.localReport != oldWidget.localReport ||
        widget.clientIntegrator?.homeDirectoryOverride?.path !=
            oldWidget.clientIntegrator?.homeDirectoryOverride?.path) {
      (oldWidget.localReport ?? _installedReader).cancel();
      _resetLocalSessions();
      unawaited(_restoreIndex());
    }
    if (widget.realtimeEvents != oldWidget.realtimeEvents) {
      _subscribeRealtime();
    }
    // The parent keys this page by connectionIdentity. Rebuilding the same
    // connection may create another callback without changing the gateway.
    if ((widget.call == null) != (oldWidget.call == null)) {
      _revision++;
      _busy = false;
      _key = null;
      _status = {};
      _history = {};
      _historyRevision++;
      _recoveryTimer?.cancel();
      _summaryTimer?.cancel();
      _summaryTimer = null;
      _searchTimer?.cancel();
      _searchTimer = null;
      _pageData = {};
      _loadingPage = false;
      _cursors.clear();
      _sessionCursors.clear();
      _sessionData = {};
      _resourceGeneration++;
      _resourceLoading = false;
      _resources = [];
      _resourceScope = '';
      _resourceKind = '';
      _resourceQuery = '';
      _resourceError = null;
      _resourceNotice = null;
      _sessionProject = '';
      _sessionClient = '';
      if (_localServer) _resetLocalSessions();
      _updateLocalPrices();
      _compactionsOnly = false;
      _prefsLoaded = false;
      _pickerGeneration++;
      _prefsQueue = Future<void>.value();
      _favoriteModels.clear();
      _recentModels.clear();
      _invalidateExitTests();
      _coreStatus = null;
      _networkSignature = null;
      _quotaGeneration++;
      _quotaTicker?.cancel();
      _quotaSnapshot = null;
      _quotaError = null;
      _quotaBusy = false;
      _modelFetches.clear();
      _modelRefresh.clear();
      _historyError = null;
      _error = null;
      _refresh();
    } else if (widget.refreshRevision != oldWidget.refreshRevision) {
      _refresh();
    }
  }

  @override
  void dispose() {
    widget.windowVisibility?.removeListener(_visibilityChanged);
    _monitor.reset();
    _localReport.cancel();
    _recoveryTimer?.cancel();
    _summaryTimer?.cancel();
    _searchTimer?.cancel();
    _quotaTicker?.cancel();
    _realtimeTimer?.cancel();
    _realtimeSub?.cancel();
    widget.tray?.intent.removeListener(_trayRequested);
    _port.dispose();
    super.dispose();
  }

  void _refresh() {
    unawaited(_send(ManagementRoute.getAiStatus));
    unawaited(_refreshCliStatuses());
  }

  Future<void> _send(
    ManagementRoute route, {
    Object? body,
    bool propagate = false,
  }) async {
    final result = await _sendAndReturn(
      route,
      body: body,
      propagate: propagate,
    );
    if (propagate && result == null) throw ApiException(strings.aiUnavailable);
  }

  Future<_Row?> _sendAndReturn(
    ManagementRoute route, {
    Object? body,
    bool propagate = false,
  }) async {
    final call = widget.call;
    if (call == null || _busy) {
      if (propagate) throw ApiException(strings.aiUnavailable);
      return null;
    }
    final revision = ++_revision;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = _Row.from(await call(route, body: body) as Map);
      if (!mounted || revision != _revision) return null;
      final createdKey = result.remove('created_key') as String?;
      if (result['instance'] != _status['instance'] ||
          result['running'] != true) {
        _key = null;
      }
      if (route == ManagementRoute.postAiStart) {
        _key = result.remove('access_key') as String?;
      }
      _setWorkbenchStatus(result);
      _scheduleRecovery();
      if (!_prefsLoaded &&
          result['workspace'] is Map &&
          result['workspace_error'] != true) {
        final favorites = List<String>.from(
          workspaceSettings['favorites'] ?? [],
        );
        final recent = List<String>.from(
          workspaceSettings['recent_models'] ?? [],
        );
        _prefsLoaded = true;
        _favoriteModels.addAll(favorites);
        _recentModels.addAll(recent);
      }
      if (running) _port.text = '${result['port']}';
      if (result['workspace_error'] == true) _error = strings.aiStoreFailed;
      if (result['available'] == true &&
          result['workspace'] == null &&
          _error == null) {
        _error = strings.aiBackendNeeded;
      }
      if (propagate && _error != null) throw ApiException(_error!);
      if (route == ManagementRoute.getAiStatus && available) {
        _historyDirty = false;
        if (_tab == _Tab.resources) {
          await _loadResources();
        } else {
          await _reloadHistory();
        }
      }
      if (route == ManagementRoute.postAiStart ||
          route == ManagementRoute.postAiStop) {
        unawaited(_refreshCliStatuses());
      }
      return {
        ...result,
        if (createdKey != null && createdKey.isNotEmpty)
          'created_key': createdKey,
      };
    } catch (e) {
      if (!mounted || revision != _revision) return null;
      final accountMessage = _accountError(e);
      if (propagate) {
        if (accountMessage != null) throw ApiException(accountMessage);
        rethrow;
      }
      _error =
          accountMessage ??
          (e is ApiException && e.statusCode == 404
              ? strings.aiUnavailable
              : advancedToolError(e));
      return null;
    } finally {
      if (mounted && revision == _revision) {
        setState(() => _busy = false);
        _trayRequested();
        if (_realtimePending) _queueLiveRefresh();
      }
    }
  }

  Future<bool> _edit(_Row body) async {
    final result = await _sendAndReturn(
      ManagementRoute.postAiWorkspace,
      body: body,
      propagate: true,
    );
    if (result == null ||
        result['workspace_error'] == true ||
        result['workspace'] == null) {
      throw ApiException(strings.aiStoreFailed);
    }
    if (body['action'] == 'provider' || body['action'] == 'network_exit') {
      _updateState(_invalidateExitTests);
    }
    return true;
  }

  Future<void> _activate(_Row item, {String? model}) async {
    final initialRunning = running;
    final observed = _status;
    final id = item['id'];
    await _showAiDialog<bool>(
      context: context,
      builder: (dialog) => AdvancedEditDialog<bool>(
        actionSize: AckwrapButtonSize.field,
        title:
            '${initialRunning ? strings.aiSwitch : strings.aiStart} · ${item['name']}',
        active: () => mounted,
        label: initialRunning ? strings.aiSwitch : strings.aiStart,
        content: (saving) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            if (model != null) Text('${strings.aiModel} · $model'),
            if (item.containsKey('members')) ...[
              Text(strings.aiRouteHint),
              for (final m in _rows(item['members']))
                Text(
                  (m['route'] as String? ?? '').isNotEmpty
                      ? '${strings.aiNestedGroupTag}  ·  ${_name(m['route'])}'
                      : '${_name(m['provider'])}  /  ${m['model']}',
                ),
            ],
            if (initialRunning)
              Text(strings.aiSwitchHint)
            else
              advancedTextField(
                strings.aiPort,
                _port,
                enabled: !saving,
                keyboardType: TextInputType.number,
              ),
          ],
        ),
        submit: () async {
          final port = int.tryParse(_port.text) ?? 0;
          if (!initialRunning && (port < 1 || port > 65535)) {
            throw ApiException(strings.aiInvalid);
          }
          await _send(
            initialRunning
                ? ManagementRoute.postAiSwitch
                : ManagementRoute.postAiStart,
            body: initialRunning
                ? aiSwitchBody(observed, id, model)
                : {'source': id, 'port': port, 'model': ?model},
            propagate: true,
          );
          if (!mounted ||
              !running ||
              source != id ||
              initialRunning && _status['instance'] != observed['instance'] ||
              model != null && model != _status['model']) {
            throw ApiException(strings.aiModelsChanged);
          }
          if (!initialRunning) {
            setState(() => _tab = _Tab.clients);
          } else {
            AckwrapToastHost.show(
              context,
              '${strings.aiSwitch} · $_destination',
            );
          }
          return true;
        },
      ),
    );
  }

  Future<void> _stop() async {
    final dependent = <AiCliClient>{
      ...await _integrator.dependentClients(_runningPort),
      for (final env in _knownDependencies.entries)
        if (env.key != _environment)
          for (final status in env.value)
            if (status.dependsOnGateway(_runningPort)) status.client,
    };
    if (!mounted) return;
    final warning = dependent.isEmpty
        ? null
        : strings.aiCliStopDependentWarning(
            dependent.map((c) => c.displayName).join(', '),
          );
    final yes = await _showAiDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(strings.aiStop),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 10,
          children: [
            Text(strings.aiConfirm),
            if (warning != null) AckwrapNotice(message: warning, isError: true),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d, false),
            child: Text(strings.aiCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(d, true),
            child: Text(strings.aiStop),
          ),
        ],
      ),
    );
    if (mounted && yes == true) await _send(ManagementRoute.postAiStop);
  }

  Future<void> _copy(String value, String message) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (mounted) AckwrapToastHost.show(context, message);
  }

  void _go(_Tab tab) {
    if (tab == _Tab.providers || tab == _Tab.models) {
      scheduleMicrotask(_syncModelDirectories);
    }
    _searchTimer?.cancel();
    _searchTimer = null;
    setState(() {
      _historyRevision++;
      _tab = tab;
      if (tab == _Tab.sessions) _projectNotice = null;
      _loadingPage = false;
    });
    _scheduleRecovery();
    if (tab == _Tab.clients) {
      _refreshCliStatuses();
    } else if (tab == _Tab.resources) {
      unawaited(_loadResources());
    } else if (tab == _Tab.sessions ||
        tab == _Tab.history ||
        tab == _Tab.usage ||
        tab == _Tab.overview) {
      _historyDirty = false;
      unawaited(_reloadHistory());
    } else if (tab == _Tab.routes) {
      _queueLiveRefresh();
    }
  }

  Widget _navigation() {
    final t = AckwrapTokens.of(context);
    final items = [
      (strings.aiOverview, Icons.space_dashboard_outlined),
      (strings.aiUsage, Icons.bar_chart_rounded),
      (strings.aiSessions, Icons.forum_outlined),
      (strings.aiSessionMonitor, Icons.monitor_heart_outlined),
      (strings.aiLocalInsights, Icons.tips_and_updates_outlined),
      (strings.aiClients, Icons.terminal_rounded),
      (strings.aiResources, Icons.inventory_2_outlined),
      (strings.aiProviders, Icons.dns_outlined),
      (strings.aiModels, Icons.view_in_ar_outlined),
      (strings.aiRouting, Icons.alt_route_rounded),
      (strings.aiHistory, Icons.receipt_long_outlined),
      (strings.aiGatewaySettings, Icons.settings_outlined),
    ];
    final refreshButton = _aiAction(
      key: const ValueKey('ai-refresh-btn'),
      variant: AckwrapButtonVariant.ghost,
      label: strings.aiRefresh,
      icon: Icons.refresh_rounded,
      onPressed: _busy || (widget.call == null && _tab != _Tab.overview)
          ? null
          : _refresh,
    );
    Widget menuButton(Iterable<_Tab> hidden) => PopupMenuButton<_Tab>(
      key: const ValueKey('ai-nav-menu'),
      tooltip: strings.more,
      onSelected: _go,
      itemBuilder: (context) => [
        for (final tab in hidden)
          PopupMenuItem<_Tab>(
            key: ValueKey('ai-nav-menu-${tab.name}'),
            value: tab,
            child: Row(
              spacing: 10,
              children: [
                Icon(items[tab.index].$2, size: 16, color: t.secondary),
                Expanded(child: Text(items[tab.index].$1)),
              ],
            ),
          ),
      ],
      child: SizedBox.square(
        dimension: t.fieldHeight,
        child: Icon(Icons.more_horiz_rounded, size: 20, color: t.secondary),
      ),
    );
    final style = ackwrapButtonStyle(
      context,
      size: AckwrapButtonSize.table,
    ).textStyle!.resolve({});
    final painter = TextPainter(
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    );
    final widths = <_Tab, double>{};
    for (final tab in _Tab.values) {
      painter.text = TextSpan(text: items[tab.index].$1, style: style);
      painter.layout();
      // AckwrapChoice has 12px padding per side, a 14px icon and a 6px gap.
      widths[tab] = max(96.0, painter.width.ceilToDouble() + 44);
    }
    painter.dispose();

    // Glass shares the widest tab's width across the track. Plain tabs
    // use their own widths and a gap between neighbours.
    List<_Tab> visibleTabs(double width) {
      final all = widths.values;
      final fullWidth = t.glass
          ? all.reduce(max) * all.length + 6
          : all.reduce((a, b) => a + b) + (all.length - 1) * 6;
      if (fullWidth <= width) return _Tab.values;

      final budget = width - t.fieldHeight - 4;
      final visible = [_tab];
      var widest = widths[_tab]!;
      var used = widest;
      for (final tab in _Tab.values) {
        if (tab == _tab) continue;
        widest = max(widest, widths[tab]!);
        used = t.glass
            ? widest * (visible.length + 1) + 6
            : used + widths[tab]! + 6;
        if (used > budget) break;
        visible.add(tab);
      }
      return visible..sort((a, b) => a.index.compareTo(b.index));
    }

    Widget tabStrip(List<_Tab> tabs) => AckwrapTabStrip(
      selected: tabs.indexOf(_tab),
      wrap: false,
      children: [
        for (final tab in tabs)
          AckwrapChoice(
            key: ValueKey('ai-tab-${tab.name}'),
            label: items[tab.index].$1,
            icon: items[tab.index].$2,
            selected: _tab == tab,
            tab: true,
            minimumHeight: t.fieldHeight,
            onPressed: () => _go(tab),
          ),
      ],
    );

    return Row(
      spacing: 8,
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, box) {
              final visible = visibleTabs(box.maxWidth);
              return Row(
                spacing: 4,
                children: [
                  Expanded(
                    child: FittedBox(
                      alignment: AlignmentDirectional.centerStart,
                      fit: BoxFit.scaleDown,
                      child: tabStrip(visible),
                    ),
                  ),
                  if (visible.length < _Tab.values.length)
                    menuButton(
                      _Tab.values.where((tab) => !visible.contains(tab)),
                    ),
                ],
              );
            },
          ),
        ),
        Container(width: 1, height: 18, color: t.line),
        refreshButton,
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final localTab = const {
      _Tab.overview,
      _Tab.sessions,
      _Tab.usage,
      _Tab.monitor,
      _Tab.insights,
    }.contains(_tab);
    return AdvancedToolScroll(
      children: [
        _navigation(),
        if (localTab) ...[
          if (_localSessionsEnabled || _localError != null) ..._localNotices(),
          if (!_localSessionsEnabled || _localReportReady) ...[
            if (_tab == _Tab.overview)
              LayoutBuilder(
                builder: (context, box) {
                  final summary = _overviewLocalAgentsCard();
                  if (_cliStatuses.isEmpty && !_grokInstalled) return summary;
                  final clients = _overviewClientsCard();
                  if (box.maxWidth <
                      MediaQuery.textScalerOf(context).scale(1640)) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: 13,
                      children: [summary, clients],
                    );
                  }
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 20,
                    children: [
                      Expanded(flex: 11, child: summary),
                      Expanded(flex: 9, child: clients),
                    ],
                  );
                },
              ),
            if (_tab == _Tab.sessions) _localSessionsSection(),
            if (_tab == _Tab.monitor) _monitorCard(),
            if (_tab == _Tab.insights) _localInsightsCard(),
            if (_tab == _Tab.usage)
              _AiLocalAgentsUsageCard(
                enabled: _localSessionsEnabled,
                summary: _localSummary(_localDays),
                window: _localDays,
                onPeriod: (days) => setState(() => _localDays = days),
                onEnable: () => _toggleLocalSessions(true),
                onRefresh: _localBusy ? null : _refreshLocalSessions,
                onDrillDown: _openLocalSessionFiltered,
              ),
          ],
          if (_tab == _Tab.overview &&
              _localSessionsEnabled &&
              !_localReportReady &&
              (_cliStatuses.isNotEmpty || _grokInstalled))
            _overviewClientsCard(),
        ],
        if (_error != null) AckwrapNotice(message: _error!, isError: true),
        if (available && _rows(_status['alerts']).isNotEmpty)
          _AiRecentNotice(
            items: _rows(_status['alerts']),
            onOpen: (failure) => _go(failure ? _Tab.history : _Tab.usage),
          ),
        if (!available &&
            !_busy &&
            _error == null &&
            (widget.call != null || !localTab))
          AckwrapNotice(message: strings.aiUnavailable, isError: true),
        if (available) ...[
          if (_historyError != null &&
              [
                _Tab.overview,
                _Tab.usage,
                _Tab.history,
                _Tab.sessions,
              ].contains(_tab))
            AckwrapNotice(message: _historyError!, isError: true),
          if (_tab != _Tab.usage &&
              _tab != _Tab.insights &&
              _tab != _Tab.monitor)
            ..._quotaReminders(),
          if (_tab == _Tab.overview) ...[
            AdvancedToolSection(
              title: strings.aiGateway,
              description: running
                  ? '${strings.aiRunning}  ·  $_destination'
                  : strings.aiStopped,
              actions: running
                  ? [
                      _aiAction(
                        key: const ValueKey('ai-overview-quick-switch'),
                        label: strings.aiQuickSwitch,
                        icon: Icons.swap_horiz_rounded,
                        variant: AckwrapButtonVariant.primary,
                        onPressed: _busy ? null : _quickSwitchGateway,
                      ),
                      _aiAction(
                        label: strings.aiClients,
                        icon: Icons.terminal,
                        onPressed: () => _go(_Tab.clients),
                      ),
                      _stopButton(),
                    ]
                  : [
                      if (providers.isNotEmpty)
                        _aiAction(
                          key: const ValueKey('ai-overview-quick-switch'),
                          label: strings.aiQuickSwitch,
                          icon: Icons.play_arrow_rounded,
                          variant: AckwrapButtonVariant.primary,
                          onPressed: _busy ? null : _quickSwitchGateway,
                        ),
                      _aiAction(
                        label: providers.isEmpty
                            ? strings.aiProviderAdd
                            : strings.aiProviders,
                        variant: providers.isEmpty
                            ? AckwrapButtonVariant.primary
                            : AckwrapButtonVariant.secondary,
                        icon: Icons.add,
                        onPressed: _busy
                            ? null
                            : () {
                                if (providers.isEmpty) {
                                  _openProvider();
                                } else {
                                  _go(_Tab.providers);
                                }
                              },
                      ),
                    ],
              child: running
                  ? _GatewayMetrics(status: _status)
                  : Text(strings.aiStartHint),
            ),
            _overviewLiveRequestsCard(),
            _AiTrend(
              budget: _status['budget'] is Map
                  ? _Row.from(_status['budget'] as Map)
                  : null,
              window: _period,
              onWindow: _changePeriod,
              days: _rows(_history['days']),
              recent: _rows(_history['recent']),
              settings: workspaceSettings,
              compact: true,
            ),
            _AiRequests(
              rows: _rows(_history['recent']),
              onAll: () => _go(_Tab.history),
              onOpenSession: (id) => _openHistoryFiltered('session', id),
            ),
          ],
          if (_tab == _Tab.providers) _library(false),
          if (_tab == _Tab.models) ..._modelPage(),
          if (_tab == _Tab.routes) ...[
            ..._routeTopologySections(),
            _conditionRulesSection(),
            _intentRoutingSection(),
            _library(true),
          ],
          if (_tab == _Tab.clients) ..._clients(),
          if (_tab == _Tab.usage) ...[
            _AiTrend(
              budget: _status['budget'] is Map
                  ? _Row.from(_status['budget'] as Map)
                  : null,
              window: _period,
              onWindow: _changePeriod,
              days: _rows(_history['days']),
              recent: _rows(_history['recent']),
              settings: workspaceSettings,
            ),
            _AiBudgetAndCacheCard(
              budget: _status['budget'] is Map
                  ? _Row.from(_status['budget'] as Map)
                  : null,
              window: _period,
              days: _rows(_history['days']),
              settings: workspaceSettings,
            ),
            _AiDimensionBreakdown(
              history: _history,
              keyName: _keyName,
              accountName: _accountName,
              onDrillDown: _openHistoryFiltered,
            ),
            if (widget.call != null)
              _AiQuotasCard(
                rows: _visibleQuotas,
                busy: _quotaBusy,
                error: _quotaError,
                check: _checkQuotas,
              ),
            _AiBudgetSettingsCard(
              settings: workspaceSettings,
              busy: _busy,
              save: (cfg) async {
                final toast = strings.aiSettingsSaved;
                await _edit({'action': 'settings', 'settings': cfg});
                if (!mounted) return;
                AckwrapToastHost.show(this.context, toast);
              },
            ),
          ],
          if (_tab == _Tab.resources) _resourceSection(),
          if (_tab == _Tab.sessions) ...[
            if (_partialRetention)
              AckwrapNotice(message: strings.aiRetentionPartial),
            _sessionsSection(),
          ],
          if (_tab == _Tab.history) ...[
            if (_partialRetention)
              AckwrapNotice(message: strings.aiRetentionPartial),
            _AiRequests(
              rows: _rows(_pageData['recent']),
              loading: _loadingPage,
              initialQuery: _historyQuery,
              window: _period,
              onWindow: _changePeriod,
              failed: _failedOnly,
              onOpenSession: (id) => _openHistoryFiltered('session', id),
              filter: _dimension.isEmpty
                  ? ''
                  : _dimension == 'session'
                  ? "${_compactionsOnly ? strings.aiSessionEvents : strings.aiSessions} · ${_shortSession(_dimensionValue)}"
                  : '${_dimensionLabel(_dimension)} · ${_dimension == 'key'
                        ? _keyName(_dimensionValue)
                        : _dimension == 'account'
                        ? _accountName(_dimensionValue)
                        : _dimensionValue}',
              onClearFilter: () {
                _dimension = '';
                _dimensionValue = '';
                _compactionsOnly = false;
                _changePage();
              },
              onToggleFailed: () {
                _failedOnly = !_failedOnly;
                _changePage();
              },
              page: _cursors.length + 1,
              previous: _cursors.isEmpty ? null : () => _changePage(delta: -1),
              next: _pageData['next_id'] == null
                  ? null
                  : () => _changePage(delta: 1),
              onQueryChanged: (q) {
                _historyQuery = q;
                _changePage(defer: true);
              },
            ),
          ],
          if (_tab == _Tab.settings) ..._gatewaySettingsPage(),
        ],
      ],
    );
  }

  Widget _overviewLocalAgentsCard() {
    final t = AckwrapTokens.of(context);
    if (!_localSessionsEnabled) {
      return AdvancedToolSection(
        key: const ValueKey('ai-overview-local-agents'),
        title: strings.aiLocalOverviewTitle,
        description: strings.aiLocalOverviewHint,
        actions: [
          _aiAction(
            key: const ValueKey('ai-overview-local-scan'),
            label: strings.aiLocalOverviewScan,
            icon: Icons.radar_rounded,
            variant: AckwrapButtonVariant.primary,
            onPressed: () => _toggleLocalSessions(true),
          ),
          if (available) _serverScanButton(),
        ],
        child: Text(
          strings.aiLocalUsageHint,
          style: Theme.of(context).textTheme.bodySmall,
        ),
      );
    }
    final summary = _localSummary(7);
    final today = _localSummary(1);
    final pending = _insights.pending;
    final baseline = _usageBaseline(_localSummary(8));

    final topBranches = summary.byBranch.take(3).toList();
    final topProjects = summary.byProject.take(3).toList();
    final totalTokens = summary.totalTokens;

    Widget statCell(String label, String value, {bool highlight = false}) =>
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            color: t.panelInset(context),
            border: Border.all(color: t.line),
            borderRadius: BorderRadius.circular(t.radiusSmall),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 3,
            children: [
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: t.tertiary),
              ),
              Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: highlight ? t.accent : t.text,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        );

    Widget branchRow(
      AiLocalUsageBucket b, {
      Key? key,
      bool showProject = true,
    }) {
      final share = totalTokens > 0
          ? (b.totalTokens / totalTokens).clamp(0.0, 1.0)
          : (summary.sessions > 0
                ? (b.sessions / summary.sessions).clamp(0.0, 1.0)
                : 0.0);
      return Material(
        color: t.panelInset(context),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(t.radiusSmall),
          side: BorderSide(color: t.line),
        ),
        child: InkWell(
          key: key,
          borderRadius: BorderRadius.circular(t.radiusSmall),
          onTap: () => _openLocalSessionFiltered(b),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 6,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: RichText(
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        text: TextSpan(
                          style: Theme.of(context).textTheme.titleSmall,
                          children: [
                            if (showProject && b.secondary.isNotEmpty)
                              TextSpan(
                                text: '${b.secondary}  /  ',
                                style: TextStyle(
                                  color: t.tertiary,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            TextSpan(text: b.label),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      b.totalTokens > 0
                          ? '${_count(b.totalTokens)} Token'
                          : '${strings.aiSessions} ${_count(b.sessions)}',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: t.secondary,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    if (b.costUsd > 0) ...[
                      const SizedBox(width: 10),
                      Text(
                        _cost(b.costUsd),
                        style: Theme.of(context).textTheme.titleSmall?.copyWith(
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                    const SizedBox(width: 4),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 16,
                      color: t.tertiary,
                    ),
                  ],
                ),
                ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: LinearProgressIndicator(
                    minHeight: 4,
                    value: share,
                    backgroundColor: t.card,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return AdvancedToolSection(
      key: const ValueKey('ai-overview-local-agents'),
      title: strings.aiLocalOverviewTitle,
      description: strings.aiLocalOverviewHint,
      actions: [
        _aiAction(
          label: strings.aiLocalSessionsScan,
          icon: Icons.refresh_rounded,
          onPressed: _localBusy ? null : _refreshLocalSessions,
        ),
        if (!_localServer)
          _aiAction(
            key: const ValueKey('ai-overview-monitor'),
            label: '${strings.aiSessionMonitor} · $_monitorWarnings',
            icon: Icons.monitor_heart_outlined,
            onPressed: () => _go(_Tab.monitor),
          ),
        _aiAction(
          key: const ValueKey('ai-overview-insights'),
          label: '${strings.aiLocalInsights} · ${pending.length}',
          icon: Icons.tips_and_updates_outlined,
          onPressed: () => _go(_Tab.insights),
        ),
        _aiAction(
          label: strings.aiLocalOverviewAnalytics,
          icon: Icons.analytics_outlined,
          onPressed: () => _go(_Tab.usage),
        ),
        _aiAction(
          label: strings.aiLocalOverviewSessions,
          icon: Icons.forum_outlined,
          onPressed: () => _go(_Tab.sessions),
        ),
        if (available || _localServer) _serverScanButton(),
        if (available && providers.isNotEmpty)
          _aiAction(
            label: strings.aiCatalogSync,
            icon: Icons.sync_rounded,
            onPressed: _busy ? null : _openCatalogSyncDialog,
          ),
        _stopScanButton(),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          LayoutBuilder(
            builder: (context, box) {
              final tiles = [
                statCell(
                  '${strings.aiToday} · Token',
                  _count(today.totalTokens),
                  highlight: today.totalTokens > 0,
                ),
                statCell('${strings.aiLast7} · Token', _count(totalTokens)),
                statCell(
                  strings.aiLocalAll,
                  _count(_localSessionsItems.length),
                ),
                statCell(strings.aiLocalBytes, localSize(_insights.bytes)),
                statCell(
                  '${strings.aiLast7} · ${strings.aiSessions}',
                  _count(summary.sessions),
                ),
                statCell(
                  '${strings.aiLocalUsageActiveProjects} / ${strings.aiLocalUsageActiveBranches}',
                  '${_count(summary.activeProjects)} / ${_count(summary.activeBranches)}',
                ),
                statCell(
                  strings.aiLocalPending,
                  _count(pending.length),
                  highlight: pending.isNotEmpty,
                ),
                statCell(
                  '${strings.aiLast7} · ${strings.aiLocalUsageEstimatedCost}',
                  summary.pricedSessions > 0
                      ? _cost(summary.estimatedCostUsd)
                      : '—',
                ),
              ];
              final cols = box.maxWidth >= 1680
                  ? 8
                  : (box.maxWidth >= 680 ? 4 : 2);
              final rows = <Widget>[];
              for (var i = 0; i < tiles.length; i += cols) {
                rows.add(
                  Row(
                    spacing: 10,
                    children: [
                      for (final tile in tiles.sublist(
                        i,
                        (i + cols).clamp(0, tiles.length),
                      ))
                        Expanded(child: tile),
                    ],
                  ),
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 10,
                children: rows,
              );
            },
          ),
          if (baseline > 0 && today.totalTokens > 2 * baseline)
            AckwrapNotice(
              message:
                  '${strings.aiLocalSpike} · ${strings.aiLocalAverage} ${_count(baseline)} Token',
            ),
          if (pending.isNotEmpty) _findingRow(pending.first, compact: true),
          if (_insights.unknownUsage > 0 ||
              _insights.partial > 0 ||
              summary.undatedTokens > 0)
            Wrap(
              spacing: 14,
              runSpacing: 6,
              children: [
                if (_insights.unknownUsage > 0)
                  Text('${strings.aiLocalUnknown} · ${_insights.unknownUsage}'),
                if (_insights.partial > 0)
                  Text('${strings.aiLocalPartial} · ${_insights.partial}'),
                if (summary.undatedTokens > 0)
                  Text(
                    '${strings.aiLocalUndated} · ${_count(summary.undatedTokens)}',
                  ),
              ],
            )
          else if (_localSessionsItems.isEmpty &&
              !_localScanning &&
              _localError == null)
            Text(strings.aiLocalSessionsEmpty),
          if (topBranches.isNotEmpty || topProjects.isNotEmpty)
            Text(
              "${strings.aiLast7} · ${topBranches.isNotEmpty ? strings.aiLocalUsageByBranch : strings.aiLocalUsageByProject}",
              style: Theme.of(context).textTheme.titleSmall,
            ),
          if (topBranches.isNotEmpty)
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 8,
              children: [
                for (final b in topBranches)
                  branchRow(b, key: ValueKey('ai-overview-branch-${b.key}')),
              ],
            )
          else if (topProjects.isNotEmpty)
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 8,
              children: [
                for (final p in topProjects) branchRow(p, showProject: false),
              ],
            )
          else if (_localSessionsItems.isNotEmpty)
            Text(
              strings.aiLocalUsageEmpty,
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: t.tertiary),
            ),
        ],
      ),
    );
  }

  Widget _stopButton() => _aiAction(
    label: strings.aiStop,
    icon: Icons.stop_circle_outlined,
    variant: AckwrapButtonVariant.dangerAction,
    onPressed: _busy ? null : _stop,
  );

  Future<void> _saveModel(String id, String model) async {
    final revision = _revision + 1;
    await _send(
      ManagementRoute.postAiWorkspace,
      body: {'action': 'save_model', 'id': id, 'model': model},
    );
    if (!mounted || revision != _revision || _error != null) return;
    final provider = providers.where((p) => p['id'] == id).firstOrNull;
    if (List<String>.from(provider?['models'] ?? []).contains(model)) {
      AckwrapToastHost.show(context, strings.aiModelSaved);
    } else {
      setState(() => _error = strings.aiStoreFailed);
    }
  }

  Widget _catalog() {
    final group = routes.where((r) => r['id'] == source).firstOrNull;
    final id = group == null
        ? source
        : _rows(group['members']).first['provider'];
    final provider = providers.where((p) => p['id'] == id).firstOrNull;
    return AiModelCatalog(
      key: ValueKey((_status['instance'], source)),
      instance: _status['instance'] as String?,
      saved: List<String>.from(provider?['models'] ?? []),
      onSave: provider == null || _busy
          ? null
          : (model) => _saveModel(id as String, model),
      load: () async {
        try {
          return await widget.call!(ManagementRoute.getAiModels);
        } on ApiException catch (e) {
          throw ApiException(_accountError(e) ?? e.message);
        }
      },
      copy: (model) => _copy(model, strings.aiIdCopied),
    );
  }

  _Row? _modelSpecOf(_Row provider, String modelId) {
    for (final s in _rows(provider['model_catalog'])) {
      if (s['id'] == modelId) return s;
    }
    return null;
  }

  Future<void> _openModelSpec(_Row provider, String modelId) =>
      _showAiDialog<bool>(
        context: context,
        builder: (_) => _ModelSpecEditor(
          providerId: provider['id'] as String,
          modelId: modelId,
          spec: _modelSpecOf(provider, modelId),
          save: _edit,
          active: () => mounted,
        ),
      );

  List<Widget> _modelPage() {
    final q = _modelSearch.trim().toLowerCase();
    final saved =
        [
          for (final p in providers)
            for (final id in List<String>.from(p['models'] ?? [])) (p, id),
        ].where((entry) {
          final (p, id) = entry;
          final key = '${p['id']}:$id';
          if (_modelOnlyFav && !_favoriteModels.contains(key)) return false;
          if (q.isEmpty) return true;
          final spec = _modelSpecOf(p, id);
          final alias = (spec?['alias'] as String? ?? '').toLowerCase();
          return id.toLowerCase().contains(q) ||
              alias.contains(q) ||
              (p['name'] ?? '').toString().toLowerCase().contains(q) ||
              (p['protocol'] ?? '').toString().toLowerCase().contains(q);
        }).toList();
    return [
      AdvancedToolSection(
        title: strings.aiSavedModels,
        description: strings.aiPinHint,
        actions: [
          _aiAction(
            key: const ValueKey('ai-catalog-sync-btn'),
            label: strings.aiCatalogSync,
            icon: Icons.sync_rounded,
            onPressed: _busy || providers.isEmpty
                ? null
                : _openCatalogSyncDialog,
          ),
          _aiAction(
            key: const ValueKey('ai-models-quick-switch'),
            label: strings.aiQuickSwitch,
            icon: Icons.search_rounded,
            variant: AckwrapButtonVariant.primary,
            onPressed: _busy || providers.isEmpty ? null : _quickSwitchGateway,
          ),
          _aiAction(
            label: strings.aiProviders,
            icon: Icons.dns_outlined,
            onPressed: () => _go(_Tab.providers),
          ),
        ],
        child: Column(
          spacing: 10,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              spacing: 8,
              children: [
                Expanded(
                  child: TextField(
                    onChanged: (v) => setState(() => _modelSearch = v),
                    decoration: InputDecoration(
                      prefixIcon: const Icon(Icons.search_rounded),
                      hintText: strings.aiModelSearch,
                    ),
                  ),
                ),
                AckwrapChoice(
                  label: strings.aiPickerFavorites,
                  selected: _modelOnlyFav,
                  minimumHeight: AckwrapTokens.of(context).fieldHeight,
                  onPressed: () =>
                      setState(() => _modelOnlyFav = !_modelOnlyFav),
                ),
              ],
            ),
            if (saved.isEmpty) Text(strings.aiNoSavedModels),
            for (final (p, id) in saved)
              Builder(
                builder: (context) {
                  final t = AckwrapTokens.of(context);
                  final spec = _modelSpecOf(p, id);
                  final isDisabled = spec?['disabled'] == true;
                  final alias = spec?['alias'] as String? ?? '';
                  final ctxWindow = (spec?['context_window'] as num? ?? 0)
                      .toInt();
                  final favKey = '${p['id']}:$id';
                  final isFav = _favoriteModels.contains(favKey);
                  final inP = _effectivePrice(spec, p, 'input');
                  final outP = _effectivePrice(spec, p, 'output');
                  return _itemWithActions(
                    summary: [
                      IconButton(
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 28,
                          minHeight: 28,
                        ),
                        key: ValueKey('ai-favorite-$favKey'),
                        onPressed: _prefsLoaded
                            ? () => _toggleFavoriteModel(favKey)
                            : null,
                        icon: Icon(
                          isFav
                              ? Icons.star_rounded
                              : Icons.star_outline_rounded,
                          size: 18,
                          color: isFav ? t.warning : t.secondary,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          spacing: 2,
                          children: [
                            Text(
                              alias.isEmpty ? id : '$id  ($alias)',
                              style: Theme.of(context).textTheme.titleSmall,
                            ),
                            Wrap(
                              spacing: 8,
                              runSpacing: 4,
                              children: [
                                Text(
                                  "${p['name']}  ·  ${p['protocol']}",
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                                if ((spec?['api_format'] as String? ?? '')
                                    .isNotEmpty)
                                  _tag(context, 'api:${spec!['api_format']}'),
                                if (ctxWindow > 0)
                                  _tag(context, '${_count(ctxWindow)} ctx'),
                                if (spec?['supports_tools'] == true)
                                  _tag(context, strings.aiModelTools),
                                if (spec?['supports_vision'] == true)
                                  _tag(context, strings.aiModelVision),
                                if (spec?['supports_reasoning'] == true)
                                  _tag(context, strings.aiModelReasoning),
                                if (inP != null || outP != null)
                                  _tag(
                                    context,
                                    '${_priceLabel(inP)} / ${_priceLabel(outP)}',
                                  ),
                                if (isDisabled)
                                  _tag(context, strings.aiModelDisabled),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                    actions: [
                      IconButton(
                        tooltip: strings.aiModelSpecEdit,
                        onPressed: _busy ? null : () => _openModelSpec(p, id),
                        icon: const Icon(Icons.tune_rounded, size: 17),
                      ),
                      IconButton(
                        tooltip: strings.aiCopyId,
                        onPressed: () => _copy(id, strings.aiIdCopied),
                        icon: const Icon(Icons.copy_rounded, size: 16),
                      ),
                      if (source == p['id'] && _status['model'] == id)
                        _tag(context, strings.aiActive, active: true)
                      else
                        _aiAction(
                          label: running ? strings.aiSwitch : strings.aiStart,
                          onPressed:
                              p['enabled'] == true && !isDisabled && !_busy
                              ? () => _activate(p, model: id)
                              : null,
                        ),
                    ],
                  );
                },
              ),
          ],
        ),
      ),
      if (running) _catalog(),
    ];
  }

  List<Widget> _clients() {
    if (!running) {
      return [
        AdvancedToolSection(
          title: strings.aiClient,
          description: strings.aiClientOff,
          actions: [
            _aiAction(
              label: strings.aiProviders,
              onPressed: () => _go(_Tab.providers),
            ),
          ],
          child: Text(strings.aiClientHint),
        ),
        _projectsSection(),
        _cliIntegrationsSection(),
        _profilesSection(),
      ];
    }
    final proto = _status['protocol'] as String? ?? 'openai';
    final capabilityLabels = switch (proto) {
      'openai' => [
        strings.aiOpenClient,
        strings.aiChatClient,
        strings.aiMessagesTranslatedClient,
        strings.aiGeminiTranslatedClient,
      ],
      'anthropic' => [
        strings.aiMessagesClient,
        strings.aiResponsesTranslatedClient,
        strings.aiChatTranslatedClient,
        strings.aiGeminiTranslatedClient,
      ],
      _ => [
        strings.aiGeminiTranslatedClient,
        strings.aiOpenClient,
        strings.aiChatClient,
        strings.aiMessagesClient,
      ],
    };
    return [
      AdvancedToolSection(
        title: '${strings.aiClient} · $_destination',
        description: strings.aiClientHint,
        actions: [_stopButton()],
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 12,
          children: [
            Wrap(
              spacing: 12,
              runSpacing: 8,
              children: [
                for (final label in capabilityLabels) _tag(context, label),
              ],
            ),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SelectableText(endpoint),
                _aiAction(
                  label: strings.aiCopyUrl,
                  icon: Icons.copy,
                  onPressed: () => _copy(endpoint, strings.aiUrlCopied),
                ),
                if (_key != null)
                  _aiAction(
                    label: strings.aiAccess,
                    icon: Icons.key_rounded,
                    variant: AckwrapButtonVariant.primary,
                    onPressed: () => _copy(_key!, strings.aiCopied),
                  ),
              ],
            ),
            Text(
              _key == null ? strings.aiLost : strings.aiOneTime,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            if (routes.any((r) => r['id'] == source))
              Text(strings.aiFirstProvider),
          ],
        ),
      ),
      _projectsSection(),
      _cliIntegrationsSection(),
      _profilesSection(),
      _catalog(),
    ];
  }
}

Widget _tag(BuildContext context, String label, {bool active = false}) {
  final t = AckwrapTokens.of(context);
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
    decoration: BoxDecoration(
      color: active ? t.successWash : t.panelInset(context),
      borderRadius: BorderRadius.circular(16),
    ),
    child: Text(
      label,
      style: Theme.of(context).textTheme.bodySmall
          ?.copyWith(color: active ? t.success : t.secondary),
    ),
  );
}
