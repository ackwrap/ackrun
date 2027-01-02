import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

import '../ackwrap_api.dart';
import '../management_api.dart';
import '../workspace_request.dart';
import '../l10n/desktop_language.dart';

enum DesktopPage {
  overview,
  subscriptions,
  nodes,
  routing,
  dns,
  configuration,
  logs,
  settings,
  nodeEntries,
  sshHosts,
  ackTier,
  aiWorkbench,
  groups,
}

enum ConnectionStatus { checking, online, offline }

enum ManagedMode {
  proxy,
  inbound;

  const ManagedMode();

  String get label => switch (this) {
    proxy => strings.proxyMode,
    inbound => strings.inboundMode,
  };

  Map<String, String> get options => switch (this) {
    proxy => {
      'rule': strings.rule,
      'global': strings.global,
      'direct': strings.direct,
    },
    inbound => {'tun_mixed': 'TUN + Mixed', 'tun': 'TUN', 'mixed': 'Mixed'},
  };
}

enum EndpointError implements Exception {
  invalidAddress,
  missingPort;

  String get message => switch (this) {
    invalidAddress => strings.enterManagementAddress,
    missingPort => strings.enterManagementPort,
  };
}

Uri parseDesktopEndpoint(String input) {
  final value = input.trim();
  final address = value.contains('://') ? value : 'http://$value';
  final uri = Uri.tryParse(address);
  const invalid = EndpointError.invalidAddress;
  if (uri == null || uri.host.isEmpty) throw invalid;

  // The Uri object can normalize an explicitly entered default port away.
  final authority = address
      .substring(address.indexOf('://') + 3)
      .split(RegExp(r'[/#?]'))
      .first;
  final hostAndPort = authority.split('@').last;
  final portPart = hostAndPort.startsWith('[')
      ? hostAndPort.substring(hostAndPort.indexOf(']') + 1)
      : hostAndPort;
  if (!portPart.contains(':') || portPart.endsWith(':')) {
    throw EndpointError.missingPort;
  }

  try {
    return AckwrapApi.parseBaseUri(address);
  } catch (_) {
    throw invalid;
  }
}

String describeEndpoint(Uri uri) {
  final host = uri.host.contains(':') ? '[${uri.host}]' : uri.host;
  return '${uri.scheme}://$host:${uri.port}';
}

typedef DesktopApiFactory = DesktopApi Function(Uri baseUri, String? token);

typedef OperationResult = ({String message, bool succeeded});

/// UI state and request ownership for one desktop window.
class DesktopSession extends ChangeNotifier {
  DesktopSession(this._createApi, {this.createManagedApi, this.onOperation});

  static const logLimit = 200;
  static const _fallbackInterval = Duration(seconds: 10);
  static const _usagePollInterval = Duration(minutes: 1);
  static const _eventDebounce = Duration(milliseconds: 250);
  static const _logDebounce = Duration(milliseconds: 100);

  final DesktopApiFactory _createApi;
  final DesktopApi Function(String? token)? createManagedApi;
  final ValueChanged<OperationResult>? onOperation;
  final _workspaceUpdates = StreamController<RealtimeEvent>.broadcast();
  _Connection? _connection;
  String Function()? _setupError;
  final _windowVisible = ValueNotifier(true);
  int _iosSuspensions = 0;
  int _viewRevision = 0;
  int _groupWorkbenches = 0;
  DesktopPage _page = DesktopPage.overview;
  LogSource _logSource = LogSource.core;

  DesktopPage get page => _page;
  LogSource get logSource => _logSource;
  Uri? get endpoint => switch (_connection?.api) {
    AckwrapApi(:final resolvedEndpoint) => resolvedEndpoint,
    _ => _connection?.endpoint,
  };
  bool get supportsManagedService => createManagedApi != null;
  bool get usesManagedService =>
      supportsManagedService && _connection?.endpoint == null;
  Map<String, dynamic>? get reconcile => _connection?.reconcile;

  bool get supportsAutoApply => _connection?.reconcile != null;

  void _updateReconcile(
    _Connection connection,
    Map<String, dynamic> state, {
    bool announce = true,
  }) {
    if (!_current(connection) || state['status'] is! String) return;
    connection.reviewSequence++;
    final previous = connection.reconcile;
    connection.reconcile = state;
    if (state['status'] == 'succeeded' &&
        (previous?['status'] != 'succeeded' ||
            previous?['proxy_mode'] != state['proxy_mode'])) {
      // Core commands and the updater already report their own result.
      final reason = state['reason'];
      if (announce &&
          previous != null &&
          !(reason is String && reason.startsWith('core.'))) {
        final message = switch (state['applied']) {
          'hot' => strings.configHotApplied,
          'restart' => strings.configRestartApplied,
          _ => null,
        };
        if (message != null && message != connection.visibleApplyNotice) {
          // Match the lifetime of a success toast in AckwrapToastHost.
          connection.visibleApplyNotice = message;
          connection.applyNoticeTimer?.cancel();
          connection.applyNoticeTimer = Timer(const Duration(seconds: 3), () {
            connection.visibleApplyNotice = null;
          });
          onOperation?.call((message: message, succeeded: true));
        }
      }
      _debounceReads(connection, [
        _Read.runtime,
        _Read.config,
        if (state['proxy_mode'] != null) _Read.modes,
        if (_showsGroups) _Read.groups,
      ]);
    }
    notifyListeners();
  }

  Future<void> _readReconcile(
    _Connection connection, {
    bool force = false,
  }) async {
    final send = connection.workspaceRequest;
    if (send == null ||
        !_current(connection) ||
        (!force && (connection.readingReview || connection.submittingReview))) {
      return;
    }
    final id = ++connection.reviewSequence;
    connection.readingReview = true;
    try {
      final state = await send('GET', const ['config', 'reconcile']);
      if (id == connection.reviewSequence && state is Map<String, dynamic>) {
        _updateReconcile(connection, state, announce: false);
      }
    } on ApiException catch (error) {
      if (error.statusCode == 404 &&
          _current(connection) &&
          id == connection.reviewSequence) {
        connection.reconcile = null;
        notifyListeners();
      }
    } catch (_) {
      // Keep the last known review if only this request fails.
    } finally {
      connection.readingReview = false;
    }
  }

  Future<void> resolveConfig(Map<String, dynamic> review) async {
    final connection = _connection;
    final send = workspaceRequest;
    if (connection == null || send == null || connection.submittingReview) {
      return;
    }
    final current = connection.reconcile;
    if (current == null ||
        !const [
          'status',
          'revision',
          'selected',
          'proxy_mode',
          'error',
        ].every((key) => current[key] == review[key])) {
      throw ApiException(strings.operationNotCompleteRefreshAndTry);
    }
    connection.submittingReview = true;
    final id = ++connection.reviewSequence;
    try {
      final reply = await send(
        'POST',
        const ['config', 'reconcile'],
        body: {'revision': review['revision'] ?? ''},
      );
      if (!_current(connection)) return;
      if (reply is Map<String, dynamic> &&
          (id == connection.reviewSequence ||
              connection.reconcile?['status'] == 'started')) {
        _updateReconcile(connection, reply);
      } else {
        await _readReconcile(connection, force: true);
      }
    } catch (_) {
      await _readReconcile(connection, force: true);
      rethrow;
    } finally {
      connection.submittingReview = false;
    }
  }

  Object? get connectionIdentity => _connection;
  ConnectionStatus get status =>
      _connection?.status ?? ConnectionStatus.offline;
  bool get isOnline => status == ConnectionStatus.online;
  bool get windowVisible => _windowVisible.value;
  bool get _iosSuspended =>
      !windowVisible && defaultTargetPlatform == TargetPlatform.iOS;
  ValueListenable<bool> get windowVisibility => _windowVisible;
  DashboardApi? get dashboardApi => _capability<DashboardApi>();
  LibraryApi? get libraryApi => _capability<LibraryApi>();
  DesktopConfigApi? get configApi => _capability<DesktopConfigApi>();
  WorkspaceRequest? get workspaceRequest =>
      isOnline ? _connection?.workspaceRequest : null;
  WorkspaceManagementCall? get managementCall =>
      _capability<WorkspaceTransport>()?.managementCall;
  AckwrapApi? get managementTransport => _capability<AckwrapApi>();
  ModeSettingsApi? get _modeApi => _capability<ModeSettingsApi>();

  T? _capability<T>() {
    final Object? api = _connection?.api;
    return isOnline && api is T ? api : null;
  }

  bool get realtimeLive => _connection?.realtimeLive ?? false;
  bool get refreshing => _connection?.toolbarRefresh ?? false;
  bool get hasSeenRealtime => _connection?.hasSeenEvents ?? false;
  late final Stream<RealtimeEvent> workspaceUpdates = _workspaceUpdates.stream;
  int get nodeGroupRevision => _connection?.nodeGroupRevision ?? 0;
  String? get connectionError => (_connection?.error ?? _setupError)?.call();
  RuntimeInfo? get runtime => _connection?.runtime;
  ConfigInfo? get config => _connection?.config;
  String? get configError => _connection?.configError?.call();
  String? get proxyMode => _connection?.proxyMode;
  String? get inboundMode => _connection?.inboundMode;
  DashboardUsage? get usage => _connection?.usage;
  bool get usageUnavailable => _connection?.usageUnavailable ?? false;
  DashboardConnections? get activity => _connection?.activity;
  List<DesktopFlow> get recentFlows => _connection?.recentFlows ?? const [];
  bool get activityUnavailable => _connection?.activityUnavailable ?? false;
  List<ProxyGroup>? get groups => _connection?.groups;
  String? get groupsError => _connection?.groupsError?.call();
  bool isTestingGroup(String name) =>
      _connection?.testingGroups.containsKey(name) ?? false;
  bool isTestingProxy(String name) =>
      _connection?.testingProxies.contains(name) ?? false;
  bool get testingAllGroups => _connection?.testingAllGroups ?? false;
  bool get logsLoaded => _connection?.logsLoaded ?? false;
  String? get logsError => _connection?.logsError?.call();
  List<LogEntry> get logs => _connection?.logs.latestFirst ?? const [];
  bool get clearingVisibleLogs => switch (_connection?.write) {
    _ClearLogsWrite(:final source) => source == logSource,
    _ => false,
  };
  bool get canClearLogs =>
      isOnline &&
      page == DesktopPage.logs &&
      _connection!.logs.entries.isNotEmpty &&
      pendingAction == null;
  String? get pendingAction => _connection?.write?.label;
  CoreAction? get pendingCoreAction => switch (_connection?.write) {
    _CoreWrite(:final action) => action,
    _ => null,
  };
  bool get coreStopped =>
      isOnline && pendingAction == null && _isStopped(runtime);

  String? get modeChangeBlockReason {
    if (_connection?.modeChangeRejected != true || !isOnline) return null;
    if (runtime?.status != 'error') return strings.modeCanBeModifiedWhenCore;
    if (runtime?.platform == 'windows' &&
        (inboundMode == 'tun' || inboundMode == 'tun_mixed')) {
      return strings.windowsTunModeChangeBlocked;
    }
    return strings.coreErrorModeChangeBlocked;
  }

  static bool _isStopped(RuntimeInfo? runtime) => switch (runtime?.status) {
    'stopped' || 'no_config' || 'error' => true,
    _ => false,
  };

  void connectInitial(String address, String? token) {
    try {
      connect(parseDesktopEndpoint(address), token);
    } on EndpointError catch (error) {
      _setupError = () => error.message;
      notifyListeners();
    }
  }

  void connect(Uri endpoint, String? token) =>
      _connect(endpoint, () => _createApi(endpoint, token));

  void connectManaged(String? token) =>
      _connect(null, () => createManagedApi!(token));

  void _connect(Uri? endpoint, DesktopApi Function() createApi) {
    _detach();
    _setupError = null;
    try {
      final connection = _Connection(endpoint, createApi());
      _connection = connection;
      connection.fallback = Timer.periodic(_fallbackInterval, (_) {
        if (!_current(connection) || connection.realtimeLive) return;
        if (_iosSuspended) return;
        unawaited(_readReconcile(connection));
        _requestVisible(connection, includeUsage: false);
      });
      connection.dashboardPoll = Timer.periodic(
        const Duration(milliseconds: 2500),
        (_) {
          if (_current(connection) &&
              _overviewVisible &&
              dashboardApi != null &&
              runtime?.isRunning == true &&
              pendingAction == null) {
            _request(connection, const [_Read.activity]);
          }
        },
      );
      _requestVisible(connection, includeConfig: true);
    } catch (_) {
      _setupError = () => strings.couldNotUseCurrentConnectionSettings;
    }
    notifyListeners();
  }

  void goTo(DesktopPage page) {
    if (_page == page) return;
    _page = page;
    _changeView();
  }

  void setWindowVisible(bool visible) {
    if (windowVisible == visible) return;
    _windowVisible.value = visible;
    final connection = _connection;
    if (connection != null) {
      if (!visible) {
        // The iOS host can replace its loopback listener while suspended.
        // Discard in-flight runtime results and reconnect events on refresh.
        if (defaultTargetPlatform == TargetPlatform.iOS) {
          _iosSuspensions++;
          _dropEvents(connection);
        }
        connection.logUpdate?.cancel();
        connection.logUpdate = null;
        connection.usagePoll?.cancel();
        connection.pending.remove(_Read.usage);
        connection.eventReads.remove(_Read.usage);
        connection.pending.remove(_Read.activity);
        connection.eventReads.remove(_Read.activity);
      } else {
        final reads = [
          ...connection.deferredReads,
          if (_overviewVisible && dashboardApi != null) ...[
            _Read.usage,
            if (runtime?.isRunning == true && pendingAction == null)
              _Read.activity,
          ],
        ];
        connection.deferredReads.clear();
        if (reads.isNotEmpty) _request(connection, reads);
      }
    }
    notifyListeners();
  }

  void showLogs(LogSource source) {
    if (_logSource == source) return;
    _logSource = source;
    _changeView();
  }

  void clearVisibleLogs(Object? owner, LogSource source) {
    final connection = _connection;
    if (connection == null ||
        !identical(owner, connection) ||
        logSource != source ||
        !canClearLogs) {
      return;
    }
    _enqueueWrite(connection, _ClearLogsWrite(source));
  }

  void _changeView() {
    _viewRevision++;
    final connection = _connection;
    if (connection != null) {
      connection.usagePoll?.cancel();
      const pageReads = [
        _Read.modes,
        _Read.groups,
        _Read.logs,
        _Read.usage,
        _Read.activity,
      ];
      connection.deferredReads.clear();
      connection.pending.removeAll(pageReads);
      connection.eventReads.removeAll(pageReads);
      if (!_showsGroups) {
        connection.groups = null;
        connection.groupsError = null;
      }
      connection.clearLogs();
      if (page != DesktopPage.overview) connection.clearActivity();
      if (isOnline) {
        _request(connection, _visibleReads());
      }
    }
    notifyListeners();
  }

  void refresh() {
    if (_connection case final connection?) {
      unawaited(_readReconcile(connection));
      _requestVisible(connection);
    }
  }

  void refreshFromToolbar() {
    if (_connection case final connection? when !connection.toolbarRefresh) {
      connection.toolbarRefresh = true;
      unawaited(_readReconcile(connection));
      notifyListeners();
      _requestVisible(connection);
    }
  }

  bool get _overviewVisible => windowVisible && page == DesktopPage.overview;

  Iterable<_Read> _visibleReads({bool includeUsage = true}) => switch (page) {
    DesktopPage.overview => [
      _Read.config,
      if (dashboardApi != null) ...[
        _Read.modes,
        _Read.groups,
        if (includeUsage && _overviewVisible) _Read.usage,
        if (_overviewVisible) _Read.activity,
      ],
    ],
    DesktopPage.groups => [_Read.groups],
    DesktopPage.nodes when _groupWorkbenches > 0 => [_Read.groups],
    DesktopPage.configuration => [_Read.config],
    DesktopPage.subscriptions ||
    DesktopPage.nodes ||
    DesktopPage.routing ||
    DesktopPage.dns ||
    DesktopPage.nodeEntries ||
    DesktopPage.sshHosts ||
    DesktopPage.ackTier ||
    DesktopPage.aiWorkbench ||
    DesktopPage.settings => const [],
    DesktopPage.logs => [_Read.logs],
  };

  bool get _showsGroups =>
      page == DesktopPage.groups ||
      _groupWorkbenches > 0 ||
      (page == DesktopPage.overview && dashboardApi != null);

  void enterGroupWorkbench() {
    _groupWorkbenches++;
    final connection = _connection;
    if (connection != null &&
        isOnline &&
        runtime?.isRunning == true &&
        connection.groups == null) {
      _request(connection, const [_Read.groups]);
    }
  }

  void exitGroupWorkbench() {
    if (_groupWorkbenches == 0) return;
    _groupWorkbenches--;
    final connection = _connection;
    if (!_showsGroups && connection != null) {
      connection.deferredReads.remove(_Read.groups);
      connection.pending.remove(_Read.groups);
      connection.eventReads.remove(_Read.groups);
      connection.groups = null;
      connection.groupsError = null;
    }
  }

  void _requestVisible(
    _Connection connection, {
    bool includeConfig = false,
    bool includeUsage = true,
  }) {
    _request(connection, [
      _Read.runtime,
      if (includeConfig) _Read.config,
      ..._visibleReads(includeUsage: includeUsage),
    ]);
  }

  bool canRunCoreAction(CoreAction action) {
    final connection = _connection;
    return connection != null &&
        connection.write == null &&
        _coreActionAvailable(connection, action);
  }

  bool _coreActionAvailable(_Connection connection, CoreAction action) {
    final runtime = connection.runtime;
    if (connection.status != ConnectionStatus.online || runtime == null) {
      return false;
    }
    return switch (action) {
      CoreAction.start =>
        (runtime.status == 'stopped' || runtime.status == 'error') &&
            connection.config?.hasConfig == true,
      CoreAction.stop => runtime.isRunning,
      CoreAction.restart => runtime.isRunning,
      CoreAction.reload =>
        (runtime.isRunning ||
                runtime.status == 'stopped' ||
                runtime.status == 'error') &&
            connection.config?.hasConfig == true,
    };
  }

  void runCoreAction(CoreAction action) {
    if (!canRunCoreAction(action)) return;
    _enqueueWrite(_connection!, _CoreWrite(action));
  }

  bool get canGenerateDefault =>
      page == DesktopPage.overview &&
      configApi != null &&
      coreStopped &&
      config?.hasConfig == false;

  void generateDefault(Object? owner) {
    final connection = _connection;
    if (!identical(owner, connection) || !canGenerateDefault) return;
    _enqueueWrite(connection!, const _DefaultConfigWrite());
  }

  String? modeValue(ManagedMode mode) =>
      mode == ManagedMode.proxy ? proxyMode : inboundMode;

  bool canChangeMode(ManagedMode mode) =>
      coreStopped &&
      modeChangeBlockReason == null &&
      _modeApi != null &&
      mode.options.containsKey(modeValue(mode));

  void noteModeChangeConflict(Object? owner) {
    final connection = _connection;
    if (connection == null || !identical(connection, owner)) return;
    connection.modeChangeRejected = true;
    notifyListeners();
    _request(connection, const [_Read.runtime]);
  }

  void changeMode(Object? owner, ManagedMode mode, String value) {
    final connection = _connection;
    if (connection == null ||
        !identical(owner, connection) ||
        page != DesktopPage.overview ||
        !canChangeMode(mode) ||
        !mode.options.containsKey(value) ||
        modeValue(mode) == value) {
      return;
    }
    _enqueueWrite(connection, _ModeWrite(mode, value));
  }

  bool get canSelectProxy =>
      isOnline && runtime?.isRunning == true && pendingAction == null;

  void selectProxy(Object? owner, ProxyGroup group, String member) {
    final connection = _connection;
    if (connection == null ||
        !identical(owner, connection) ||
        !_showsGroups ||
        !canSelectProxy) {
      return;
    }
    final latest = _findGroup(connection, group.name);
    if (latest == null ||
        !latest.isSelectable ||
        !latest.members.contains(member)) {
      onOperation?.call((
        message: strings.proxyGroupHasBeenUpdatedRe,
        succeeded: false,
      ));
      return;
    }
    if (latest.selected != member) {
      _enqueueWrite(connection, _ProxyWrite(group.name, member));
    }
  }

  ProxyGroup? _findGroup(_Connection connection, String name) {
    return connection.groups?.where((group) => group.name == name).firstOrNull;
  }

  _Connection? _probeConnection(Object? owner) {
    final connection = _connection;
    if (connection == null ||
        !identical(owner, connection) ||
        !isOnline ||
        connection.runtime?.isRunning != true) {
      return null;
    }
    return connection;
  }

  bool _currentProbe(_Connection connection, int revision) =>
      _current(connection) && connection.groupProbeRevision == revision;

  Future<void> testProxyDelay(Object? owner, String proxyName) async {
    final connection = _probeConnection(owner);
    if (connection == null || !connection.testingProxies.add(proxyName)) return;
    final revision = connection.groupProbeRevision;
    notifyListeners();
    try {
      final delay = await connection.api.testProxyDelay(proxyName);
      if (!_currentProbe(connection, revision)) return;
      _applyProxyDelayToCache(connection, {proxyName: delay});
      onOperation?.call((
        message: '$proxyName ${strings.latencyMs(delay)}',
        succeeded: true,
      ));
      _request(connection, const [_Read.groups]);
    } catch (error) {
      if (!_currentProbe(connection, revision)) return;
      _applyProxyDelayFailureToCache(connection, proxyName);
      onOperation?.call((
        message: _errorMessage(
          error,
          () => strings.nodeLatencyFailed(proxyName),
        )(),
        succeeded: false,
      ));
      _request(connection, const [_Read.groups]);
    } finally {
      if (_currentProbe(connection, revision)) {
        connection.testingProxies.remove(proxyName);
        notifyListeners();
      }
    }
  }

  Future<void> testGroupDelay(Object? owner, String groupName) async {
    final connection = _probeConnection(owner);
    if (connection == null) return;
    await _testGroupDelay(connection, groupName, quiet: false);
  }

  Future<_GroupProbeOutcome> _testGroupDelay(
    _Connection connection,
    String groupName, {
    required bool quiet,
  }) {
    final active = connection.testingGroups[groupName];
    if (active != null) return active;
    final revision = connection.groupProbeRevision;
    final probe = Future<_GroupProbeOutcome>.microtask(
      () => _runGroupProbe(connection, groupName, revision, quiet),
    );
    connection.testingGroups[groupName] = probe;
    notifyListeners();
    return probe;
  }

  Future<_GroupProbeOutcome> _runGroupProbe(
    _Connection connection,
    String groupName,
    int revision,
    bool quiet,
  ) async {
    try {
      if (!_currentProbe(connection, revision)) {
        return _GroupProbeOutcome.canceled;
      }
      final delays = await connection.api.testGroupDelay(groupName);
      if (!_currentProbe(connection, revision)) {
        return _GroupProbeOutcome.canceled;
      }
      _applyGroupDelayToCache(connection, groupName, delays);
      if (!quiet) {
        onOperation?.call((
          message: strings.groupTestSummary(groupName, delays.length),
          succeeded: true,
        ));
      }
      _request(connection, const [_Read.groups]);
      return _GroupProbeOutcome.completed;
    } catch (error) {
      if (!_currentProbe(connection, revision)) {
        return _GroupProbeOutcome.canceled;
      }
      if (!quiet) {
        onOperation?.call((
          message: _errorMessage(
            error,
            () => strings.nodeLatencyFailed(groupName),
          )(),
          succeeded: false,
        ));
      }
      return _GroupProbeOutcome.failed;
    } finally {
      if (_currentProbe(connection, revision)) {
        connection.testingGroups.remove(groupName);
        notifyListeners();
      }
    }
  }

  Future<void> testAllGroups(Object? owner, List<String> groupNames) async {
    final connection = _probeConnection(owner);
    if (connection == null ||
        connection.testingAllGroups ||
        groupNames.isEmpty) {
      return;
    }
    final revision = connection.groupProbeRevision;
    connection.testingAllGroups = true;
    notifyListeners();
    var completed = 0;
    var failed = 0;
    try {
      for (final name in groupNames) {
        if (!_currentProbe(connection, revision)) return;
        switch (await _testGroupDelay(connection, name, quiet: true)) {
          case _GroupProbeOutcome.completed:
            completed++;
          case _GroupProbeOutcome.failed:
            failed++;
          case _GroupProbeOutcome.canceled:
            return;
        }
      }
      if (_currentProbe(connection, revision)) {
        onOperation?.call((
          message: strings.batchGroupTestSummary(completed, failed),
          succeeded: failed == 0,
        ));
      }
    } finally {
      if (_currentProbe(connection, revision)) {
        connection.testingAllGroups = false;
        notifyListeners();
      }
    }
  }

  void _applyProxyDelayToCache(
    _Connection connection,
    Map<String, int> delays,
  ) {
    final groups = connection.groups;
    if (groups == null || delays.isEmpty) return;
    connection.groups = List.unmodifiable([
      for (final group in groups) _updateGroupDelays(group, delays),
    ]);
  }

  void _applyProxyDelayFailureToCache(
    _Connection connection,
    String proxyName,
  ) {
    final groups = connection.groups;
    if (groups == null) return;
    connection.groups = List.unmodifiable([
      for (final group in groups)
        if (group.memberDetails.containsKey(proxyName))
          group.copyWith(
            clearDelay: group.selected == proxyName,
            memberDetails: {
              ...group.memberDetails,
              proxyName: group.memberDetails[proxyName]!.copyWith(
                clearDelay: true,
              ),
            },
          )
        else
          group,
    ]);
  }

  void _applyGroupDelayToCache(
    _Connection connection,
    String groupName,
    Map<String, int> delays,
  ) {
    final groups = connection.groups;
    if (groups == null) return;
    connection.groups = List.unmodifiable([
      for (final group in groups)
        if (group.name == groupName)
          _updateGroupDelays(group, delays, clearMissingMembers: true)
        else
          _updateGroupDelays(group, delays),
    ]);
  }

  ProxyGroup _updateGroupDelays(
    ProxyGroup group,
    Map<String, int> delays, {
    bool clearMissingMembers = false,
  }) {
    var changed = false;
    final nextDetails = <String, ProxyMemberDetail>{};
    for (final entry in group.memberDetails.entries) {
      final delay = delays[entry.key];
      if (delay != null && delay > 0) {
        nextDetails[entry.key] = entry.value.copyWith(delayMs: delay);
        changed = true;
      } else if (clearMissingMembers && !entry.value.isBuiltin) {
        nextDetails[entry.key] = entry.value.copyWith(clearDelay: true);
        changed = true;
      } else {
        nextDetails[entry.key] = entry.value;
      }
    }
    int? nextGroupDelay = group.delayMs;
    var clearGroupDelay = false;
    if (group.selected != null) {
      final selectedDelay = delays[group.selected!];
      if (selectedDelay != null && selectedDelay > 0) {
        nextGroupDelay = selectedDelay;
        changed = true;
      } else if (clearMissingMembers &&
          !(nextDetails[group.selected!]?.isBuiltin ?? false)) {
        clearGroupDelay = true;
        changed = true;
      }
    }
    if (!changed) return group;
    return group.copyWith(
      delayMs: nextGroupDelay,
      clearDelay: clearGroupDelay,
      memberDetails: Map<String, ProxyMemberDetail>.unmodifiable(nextDetails),
    );
  }

  bool _current(_Connection connection) => identical(connection, _connection);

  void _enqueueWrite(_Connection connection, _Write write) {
    connection.write = write;
    connection.writeQueued = true;
    notifyListeners();
    _startWork(connection);
  }

  void _request(_Connection connection, Iterable<_Read> reads) {
    if (!_current(connection)) return;
    connection.pending.addAll(reads);
    _startWork(connection);
  }

  // Serialize REST per connection. A Set coalesces repeated WS, timer and UI
  // requests while the worker is busy, without losing the last invalidation.
  void _startWork(_Connection connection) {
    if (!connection.working && _current(connection)) {
      connection.working = true;
      unawaited(_drain(connection));
    }
  }

  Future<void> _drain(_Connection connection) async {
    try {
      while (_current(connection)) {
        if (connection.writeQueued) {
          connection.writeQueued = false;
          await _applyWrite(connection, connection.write!);
          continue;
        }
        final read = _Read.values
            .where(connection.pending.contains)
            .firstOrNull;
        if (read == null) break;
        connection.pending.remove(read);
        // On iOS the local service itself may be stopped. Other platforms
        // keep runtime and explicit write readbacks live while hidden.
        if (_iosSuspended ||
            (!windowVisible &&
                (read == _Read.groups ||
                    read == _Read.logs ||
                    read == _Read.modes))) {
          connection.deferredReads.add(read);
          continue;
        }
        switch (read) {
          case _Read.runtime:
            await _readRuntime(connection);
          case _Read.config:
            await _readConfig(connection);
          case _Read.modes:
            await _readModes(connection);
          case _Read.groups:
            await _readGroups(connection);
          case _Read.logs:
            await _readLogs(connection);
          case _Read.usage:
            await _readUsage(connection);
          case _Read.activity:
            await _readActivity(connection);
        }
      }
    } finally {
      connection.working = false;
      if (connection.toolbarRefresh) {
        connection.toolbarRefresh = false;
        if (_current(connection)) notifyListeners();
      }
    }
  }

  Future<void> _readRuntime(_Connection connection) async {
    final suspension = _iosSuspensions;
    try {
      final runtime = await connection.api.getRuntime();
      if (!_current(connection) || suspension != _iosSuspensions) return;
      final wasOnline = isOnline;
      final coreChanged = connection.runtime?.status != runtime.status;
      final previousUptime = connection.runtime?.coreUptimeSeconds;
      if (!runtime.isRunning ||
          (previousUptime != null &&
              (runtime.coreUptimeSeconds ?? 0) < previousUptime)) {
        connection.clearActivity();
        connection.clearGroupProbes();
      }
      connection.runtime = runtime;
      if (runtime.status != 'error') connection.modeChangeRejected = false;
      connection.status = ConnectionStatus.online;
      connection.error = null;
      if (!wasOnline) {
        unawaited(_readReconcile(connection));
        connection.pending.add(_Read.config);
        connection.pending.addAll(_visibleReads());
      }
      if (!runtime.isRunning) {
        connection.groups = null;
        connection.groupsError = null;
      } else if (coreChanged && _showsGroups) {
        connection.pending.add(_Read.groups);
        if (_overviewVisible) {
          connection.pending.add(_Read.activity);
        }
      }
      _ensureEvents(connection);
    } catch (error) {
      if (!_current(connection) || suspension != _iosSuspensions) return;
      connection.status = ConnectionStatus.offline;
      connection.error = _errorMessage(
        error,
        () => strings.unableToReadAckwrapStateConfirm,
      );
      connection.runtime = null;
      connection.config = null;
      connection.configError = null;
      connection.proxyMode = null;
      connection.inboundMode = null;
      connection.usage = null;
      connection.usageUnavailable = false;
      connection.clearActivity();
      connection.groups = null;
      connection.groupsError = null;
      connection.clearGroupProbes();
      connection.clearLogs();
      _dropEvents(connection);
    }
    notifyListeners();
  }

  Future<void> _readConfig(_Connection connection) async {
    if (!isOnline) return;
    try {
      final config = await connection.api.getConfig();
      if (!_current(connection)) return;
      connection.config = config;
      connection.configError = null;
    } catch (error) {
      if (!_current(connection)) return;
      connection.config = null;
      connection.configError = _errorMessage(
        error,
        () => strings.failedToReadActiveConfigurationRefresh,
      );
    }
    notifyListeners();
  }

  Future<void> _readModes(
    _Connection connection, {
    bool readback = false,
  }) async {
    final api = dashboardApi;
    if (api == null || (!readback && page != DesktopPage.overview)) return;
    try {
      final [proxy, inbound] = await Future.wait([
        api.getProxyMode(),
        api.getInboundMode(),
      ]);
      if (!_current(connection)) return;
      connection.proxyMode = proxy;
      connection.inboundMode = inbound;
    } catch (_) {
      if (!_current(connection)) return;
      connection.proxyMode = null;
      connection.inboundMode = null;
    }
    notifyListeners();
  }

  Future<void> _readUsage(_Connection connection) async {
    final api = dashboardApi;
    if (api == null || !_overviewVisible) return;
    connection.usagePoll?.cancel();
    connection.usagePoll = Timer(_usagePollInterval, () {
      _request(connection, const [_Read.usage]);
    });
    final revision = _viewRevision;
    bool visible() =>
        _current(connection) && _overviewVisible && revision == _viewRevision;
    try {
      final usage = await api.getUsage();
      if (!visible()) return;
      connection.usage = usage;
      connection.usageUnavailable = false;
    } catch (_) {
      if (!visible()) return;
      connection.usageUnavailable = true;
    }
    notifyListeners();
  }

  Future<void> _readActivity(_Connection connection) async {
    final api = dashboardApi;
    if (api == null || !_overviewVisible || runtime?.isRunning != true) return;
    final revision = _viewRevision;
    bool visible() =>
        _current(connection) && _overviewVisible && revision == _viewRevision;
    try {
      final activity = await api.getConnections();
      if (!visible()) return;
      connection.activity = activity;
      connection.activityUnavailable = false;
      final history =
          <String, DesktopFlow>{
            for (final row in connection.recentFlows) row.id: row,
            for (final row in activity.flows) row.id: row,
          }.values.toList()..sort(
            (a, b) => (b.startedAt?.millisecondsSinceEpoch ?? 0).compareTo(
              a.startedAt?.millisecondsSinceEpoch ?? 0,
            ),
          );
      connection.recentFlows = List.unmodifiable(
        history.take(DashboardConnections.flowLimit),
      );
    } catch (_) {
      if (!visible()) return;
      connection.activity = null;
      connection.activityUnavailable = true;
    }
    notifyListeners();
  }

  Future<void> _readGroups(_Connection connection) async {
    if (!_showsGroups || runtime?.isRunning != true) return;
    final revision = _viewRevision;
    bool currentView() =>
        _current(connection) && _showsGroups && revision == _viewRevision;
    try {
      final groups = await connection.api.getGroups();
      if (!currentView()) return;
      connection.groups = List.unmodifiable(groups);
      connection.groupsError = null;
    } catch (error) {
      if (!currentView()) return;
      connection.groups = null;
      connection.groupsError = _errorMessage(
        error,
        () => strings.readProxyGroupFailedRefreshRetry,
      );
    }
    notifyListeners();
  }

  Future<void> _readLogs(_Connection connection) async {
    if (page != DesktopPage.logs || !isOnline) return;
    final revision = _viewRevision;
    final source = logSource;
    final arrivedDuringHistory = _LogBuffer();
    connection.duringHistory = arrivedDuringHistory;
    bool currentView() => _current(connection) && revision == _viewRevision;
    try {
      final history = await connection.api.getLogs(source, limit: logLimit);
      if (!currentView()) return;
      connection.logs = _LogBuffer()
        ..addAll(history)
        ..addAll(arrivedDuringHistory.entries);
      connection.logsLoaded = true;
      connection.logsError = null;
    } catch (error) {
      if (!currentView()) return;
      connection.logsError = _errorMessage(
        error,
        () => strings.failedToReadLogHistoryRefresh,
      );
    } finally {
      if (identical(connection.duringHistory, arrivedDuringHistory)) {
        connection.duringHistory = null;
      }
    }
    notifyListeners();
  }

  Future<void> _applyWrite(_Connection connection, _Write write) async {
    var succeeded = false;
    var modeConflict = false;
    String message;
    try {
      switch (write) {
        case _CoreWrite(:final action):
          if (!_coreActionAvailable(connection, action)) {
            throw const _StaleWrite();
          }
          await connection.api.runCoreAction(action);
          message = strings.successful(write.label.toString());
        case _DefaultConfigWrite():
          final api = configApi;
          if (api == null || !_isStopped(connection.runtime)) {
            throw const _StaleWrite();
          }
          final latest = await connection.api.getConfig();
          if (!_current(connection)) return;
          if (latest.hasConfig) throw const _StaleWrite();
          await api.generateDefaultConfig();
          message = strings.defaultConfigurationWasGeneratedAndSelected;
        case _ProxyWrite(:final group, :final member):
          final latest = _findGroup(connection, group);
          // Leaving the page clears the visible cache, not an already
          // submitted command. The backend revalidates the Selector.
          if (connection.runtime?.isRunning != true ||
              (latest != null &&
                  (!latest.isSelectable || !latest.members.contains(member)))) {
            throw const _StaleWrite();
          }
          await connection.api.selectProxy(group, member);
          if (!_workspaceUpdates.isClosed && _current(connection)) {
            _workspaceUpdates.add(
              const RealtimeEvent(type: 'local.proxy.changed'),
            );
          }
          message = strings.groupMembersHaveBeenSwitchedAnd;
        case _ModeWrite(:final mode, :final value):
          final api = _modeApi;
          if (api == null || !_isStopped(connection.runtime)) {
            throw const _StaleWrite();
          }
          await (mode == ManagedMode.proxy
              ? api.setProxyMode(value)
              : api.setInboundMode(value));
          message = strings.savedForNextCoreStart(write.label.toString());
        case _ClearLogsWrite(:final source):
          if (!isOnline) throw const _StaleWrite();
          connection.clearingLogs = source;
          try {
            await connection.api.clearLogs(source);
          } finally {
            connection.clearingLogs = null;
          }
          message = strings.logsHaveBeenCleared(
            (source == LogSource.core ? strings.core : strings.apply)
                .toString(),
          );
      }
      succeeded = true;
    } on _StaleWrite {
      message = strings.serviceStatusHasChangedRefreshAnd;
    } catch (error) {
      modeConflict =
          write is _ModeWrite &&
          error is ApiException &&
          error.statusCode == 409 &&
          error.code != 'DEVICE_MODE_CONFIRMATION_REQUIRED';
      if (error is ApiException &&
          error.code == 'DEVICE_MODE_CONFIRMATION_REQUIRED') {
        unawaited(_readReconcile(connection));
      }
      message = modeConflict
          ? strings.modeCanBeModifiedWhenCore
          : strings.failed(
              write.label,
              _errorMessage(error, () => strings.readLogOrRefreshItAgain)(),
            );
    }
    if (!_current(connection)) return;

    // Keep writes disabled until REST confirms the new state.
    if (write is _CoreWrite || write is _DefaultConfigWrite) {
      if (succeeded &&
          write is _CoreWrite &&
          write.action == CoreAction.restart) {
        connection.clearActivity();
      }
      connection.pending.remove(_Read.runtime);
      await _readRuntime(connection);
      if (!_current(connection)) return;
      connection.pending.remove(_Read.config);
      await _readConfig(connection);
      if (write is _CoreWrite && write.action != CoreAction.stop) {
        await _readReconcile(connection, force: true);
      }
      if (succeeded &&
          write is _DefaultConfigWrite &&
          (!isOnline ||
              connection.config?.hasConfig != true ||
              connection.config?.fileName != 'config.json')) {
        succeeded = false;
        message = strings.couldNotConfirmThatDefaultConfiguration;
      }
      if (_current(connection) && _showsGroups) {
        connection.pending.add(_Read.groups);
      }
      if (_current(connection) && _overviewVisible) {
        connection.pending.add(_Read.activity);
      }
    } else if (write is _ModeWrite) {
      if (modeConflict) {
        connection.modeChangeRejected = true;
        connection.pending.remove(_Read.runtime);
        await _readRuntime(connection);
        if (!_current(connection)) return;
      }
      connection.pending.removeAll([_Read.config, _Read.modes]);
      await _readModes(connection, readback: true);
      if (!_current(connection)) return;
      if (succeeded && modeValue(write.mode) != write.value) {
        succeeded = false;
        message = strings.couldNotConfirmRefreshPostCheck(
          write.label.toString(),
        );
      }
      await _readConfig(connection);
    } else if (write is _ClearLogsWrite) {
      if (page == DesktopPage.logs && logSource == write.source) {
        if (succeeded) connection.clearLogs();
        await _readLogs(connection);
      }
    } else if (_showsGroups) {
      connection.pending.remove(_Read.groups);
      await _readGroups(connection);
    }
    if (!_current(connection)) return;
    connection.write = null;
    if (!modeConflict || modeChangeBlockReason == null) {
      onOperation?.call((message: message, succeeded: succeeded));
    }
    notifyListeners();
  }

  void _ensureEvents(_Connection connection) {
    if (connection.eventAttempt != null || connection.cancelingEvents) return;
    final attempt = Object();
    connection.eventAttempt = attempt;
    bool currentAttempt() =>
        _current(connection) && identical(connection.eventAttempt, attempt);
    void disconnected({bool closed = false}) {
      if (!currentAttempt()) return;
      _dropEvents(connection, cancelSubscription: !closed);
      notifyListeners();
    }

    // A valid Ackwrap socket sends an initial state on connect. The watchdog
    // also allows bounded polling if a peer opens a silent socket.
    connection.eventWatchdog = Timer(_fallbackInterval, disconnected);
    try {
      final events = connection.api.events(
        logSource: () => page == DesktopPage.logs ? logSource : null,
      );
      final subscription = events.listen(
        (event) {
          if (currentAttempt()) _onEvent(connection, event);
        },
        onError: (Object _, StackTrace _) => disconnected(closed: true),
        onDone: () => disconnected(closed: true),
        cancelOnError: true,
      );
      if (currentAttempt()) {
        connection.events = subscription;
      } else {
        _cancelEvents(connection, subscription);
      }
    } catch (_) {
      disconnected();
    }
  }

  void _onEvent(_Connection connection, RealtimeEvent event) {
    if (!connection.realtimeLive) {
      connection.eventWatchdog?.cancel();
      connection.realtimeLive = true;
      // A reconnect may have skipped log entries while the socket was down.
      if (connection.hasSeenEvents && page == DesktopPage.logs) {
        _debounceReads(connection, [_Read.logs]);
      }
      connection.hasSeenEvents = true;
      _workspaceUpdates.add(
        const RealtimeEvent(type: 'local.realtime.connected'),
      );
      notifyListeners();
    }

    if (event.runtimeStatus != null) _workspaceUpdates.add(event);
    switch (event.type) {
      case 'config.reconcile':
        if (event.reconcile case final state?) {
          _updateReconcile(connection, state);
        }
      case 'node.traceroute':
        _workspaceUpdates.add(event);
      case 'route_rule_subscription.sync':
      case 'route_rule_subscription.sync_all':
      case 'geo.rules':
      case 'geo.sync':
      case 'geo.sync_all':
        if (page == DesktopPage.routing) _workspaceUpdates.add(event);
      case 'ai.gateway':
      case 'ai.provider':
      case 'ai.route':
      case 'ai.alert':
      case 'ai.budget':
        _workspaceUpdates.add(event);
      case 'ai.request':
      case 'ai.inflight':
      case 'ai.quota':
        if (page == DesktopPage.aiWorkbench) _workspaceUpdates.add(event);
      case 'node_group.updated':
        connection.nodeGroupRevision++;
        if (page == DesktopPage.nodes) notifyListeners();
      case 'runtime.status':
        _debounceReads(connection, [_Read.runtime]);
      case 'core.status':
      case 'config.status':
        _debounceReads(connection, [
          _Read.runtime,
          _Read.config,
          if (_showsGroups) _Read.groups,
          if (page == DesktopPage.overview && dashboardApi != null) _Read.modes,
        ]);
      case 'core.log':
      case 'tool.log':
        final source = event.type == 'core.log'
            ? LogSource.core
            : LogSource.app;
        if (page == DesktopPage.logs &&
            logSource == source &&
            connection.clearingLogs != source &&
            event.log != null) {
          final log = event.log!;
          connection.logs.add(log);
          connection.duringHistory?.add(log);
          if (!windowVisible) return;
          connection.logUpdate ??= Timer(_logDebounce, () {
            connection.logUpdate = null;
            if (_current(connection)) notifyListeners();
          });
        }
      case 'subscription.sync':
      case 'subscription.sync_all':
        if (event.subscriptionStatus == 'updated') {
          connection.nodeGroupRevision++;
          if (page == DesktopPage.nodes) notifyListeners();
        }
        if (_overviewVisible && dashboardApi != null) {
          _debounceReads(connection, [_Read.usage]);
        }
    }
  }

  void _debounceReads(_Connection connection, Iterable<_Read> reads) {
    connection.eventReads.addAll(reads);
    connection.eventRefresh ??= Timer(_eventDebounce, () {
      connection.eventRefresh = null;
      final pending = connection.eventReads.toList();
      connection.eventReads.clear();
      _request(connection, pending);
    });
  }

  void _dropEvents(_Connection connection, {bool cancelSubscription = true}) {
    connection.eventAttempt = null;
    connection.eventWatchdog?.cancel();
    connection.eventRefresh?.cancel();
    connection.eventRefresh = null;
    connection.eventReads.clear();
    if (connection.realtimeLive && _current(connection)) {
      _workspaceUpdates.add(
        const RealtimeEvent(type: 'local.realtime.disconnected'),
      );
    }
    connection.realtimeLive = false;
    final subscription = connection.events;
    connection.events = null;
    if (subscription != null && cancelSubscription) {
      _cancelEvents(connection, subscription);
    }
  }

  void _cancelEvents(
    _Connection connection,
    StreamSubscription<RealtimeEvent> sub,
  ) {
    connection.cancelingEvents = true;
    unawaited(
      _quietCancel(sub).whenComplete(() => connection.cancelingEvents = false),
    );
  }

  Future<void> _quietCancel(StreamSubscription<RealtimeEvent> sub) async {
    try {
      await sub.cancel();
    } catch (_) {
      // Socket errors can include transport details; do not surface them.
    }
  }

  void _detach() {
    final previous = _connection;
    _connection = null;
    if (previous == null) return;
    previous.fallback?.cancel();
    previous.dashboardPoll?.cancel();
    previous.usagePoll?.cancel();
    previous.applyNoticeTimer?.cancel();
    previous.clearGroupProbes();
    previous.clearLogs();
    _dropEvents(previous);
    previous.api.close();
  }

  @override
  void dispose() {
    unawaited(_workspaceUpdates.close());
    _detach();
    _windowVisible.dispose();
    super.dispose();
  }
}

String Function() _errorMessage(Object error, String Function() fallback) {
  // Even server-supplied error summaries and FormatException strings can
  // include secrets. Only use locally authored messages.
  return switch (error) {
    ManagedServiceUnavailable() => () => strings.managedServiceUnavailable,
    ApiException(code: 'NO_ENABLED_NODES') => () => strings.enableNodeFirst,
    ApiException(
      code: 'DEVICE_MODE_CONFIRMATION_REQUIRED' ||
          'CONFIG_CONFIRMATION_REQUIRED',
    ) =>
      () => strings.configPending,
    ApiException(statusCode: 401 || 403) =>
      () => strings.accessDeniedCheckTotokenInConnection,
    ApiException(statusCode: 404) =>
      () => strings.resourceRequirementsNotFoundCheckManagement,
    ApiException(statusCode: 409) =>
      () => strings.requestConflictsWithServiceState,
    TimeoutException() => () => strings.thisServerHasRespondedLateAnd,
    _ => fallback,
  };
}

enum _Read { runtime, config, modes, groups, logs, usage, activity }

enum _GroupProbeOutcome { completed, failed, canceled }

sealed class _Write {
  String get label;
}

class _CoreWrite implements _Write {
  const _CoreWrite(this.action);

  final CoreAction action;

  @override
  String get label => switch (action) {
    CoreAction.start => strings.startCore,
    CoreAction.stop => strings.stopCore,
    CoreAction.restart => strings.restartCore,
    CoreAction.reload => strings.reloadConfiguration,
  };
}

class _DefaultConfigWrite implements _Write {
  const _DefaultConfigWrite();

  @override
  String get label => strings.generateDefaultConfig;
}

class _ProxyWrite implements _Write {
  const _ProxyWrite(this.group, this.member);

  final String group;
  final String member;

  @override
  String get label => strings.toggleProxyGroupMembers;
}

class _ModeWrite implements _Write {
  const _ModeWrite(this.mode, this.value);

  final ManagedMode mode;
  final String value;

  @override
  String get label => mode.label;
}

class _StaleWrite implements Exception {
  const _StaleWrite();
}

class _ClearLogsWrite implements _Write {
  const _ClearLogsWrite(this.source);

  final LogSource source;

  @override
  String get label => strings.clearLogsNotice;
}

class _LogBuffer {
  final _entries = SplayTreeMap<int, LogEntry>((a, b) => b.compareTo(a));

  Iterable<LogEntry> get entries => _entries.values;
  List<LogEntry>? _snapshot;
  List<LogEntry> get latestFirst =>
      _snapshot ??= List.unmodifiable(_entries.values);

  void add(LogEntry entry) {
    _snapshot = null;
    // Bound text as well as entry count so a few very large diagnostics do
    // not make the log view expensive to render or keep in memory.
    final message = _clip(entry.message, 8192);
    final level = _clip(entry.level, 64);
    final tag = entry.tag == null ? null : _clip(entry.tag!, 256);
    _entries[entry.id] =
        identical(message, entry.message) &&
            identical(level, entry.level) &&
            identical(tag, entry.tag)
        ? entry
        : LogEntry(
            id: entry.id,
            time: entry.time,
            level: level,
            message: message,
            tag: tag,
          );
    if (_entries.length > DesktopSession.logLimit) {
      _entries.remove(_entries.lastKey());
    }
  }

  void addAll(Iterable<LogEntry> entries) => entries.forEach(add);

  String _clip(String value, int limit) =>
      value.length <= limit ? value : '${value.substring(0, limit - 1)}…';
}

class _Connection {
  _Connection(this.endpoint, this.api);

  final Uri? endpoint;
  final DesktopApi api;
  Map<String, dynamic>? reconcile;
  String? visibleApplyNotice;
  Timer? applyNoticeTimer;
  int reviewSequence = 0;
  bool readingReview = false;
  bool submittingReview = false;
  late final WorkspaceRequest? workspaceRequest = switch (api as Object) {
    WorkspaceTransport(:final workspaceRequest) => workspaceRequest,
    _ => null,
  };
  final pending = <_Read>{};
  final eventReads = <_Read>{};
  final deferredReads = <_Read>{};
  ConnectionStatus status = ConnectionStatus.checking;
  String Function()? error;
  RuntimeInfo? runtime;
  ConfigInfo? config;
  String Function()? configError;
  String? proxyMode;
  String? inboundMode;
  bool modeChangeRejected = false;
  List<ProxyGroup>? groups;
  String Function()? groupsError;
  final testingGroups = <String, Future<_GroupProbeOutcome>>{};
  final testingProxies = <String>{};
  bool testingAllGroups = false;
  int groupProbeRevision = 0;
  DashboardUsage? usage;
  bool usageUnavailable = false;
  DashboardConnections? activity;
  bool activityUnavailable = false;
  List<DesktopFlow> recentFlows = const [];

  _LogBuffer logs = _LogBuffer();
  _LogBuffer? duringHistory;
  LogSource? clearingLogs;
  bool logsLoaded = false;
  String Function()? logsError;

  _Write? write;
  bool writeQueued = false;
  bool working = false;
  bool toolbarRefresh = false;

  StreamSubscription<RealtimeEvent>? events;
  Object? eventAttempt;
  bool cancelingEvents = false;
  bool realtimeLive = false;
  int nodeGroupRevision = 0;
  bool hasSeenEvents = false;
  Timer? fallback;
  Timer? dashboardPoll;
  Timer? usagePoll;
  Timer? eventWatchdog;
  Timer? eventRefresh;
  Timer? logUpdate;

  void clearActivity() {
    activity = null;
    recentFlows = const [];
    activityUnavailable = false;
  }

  void clearGroupProbes() {
    groupProbeRevision++;
    testingGroups.clear();
    testingProxies.clear();
    testingAllGroups = false;
  }

  void clearLogs() {
    logs = _LogBuffer();
    duringHistory = null;
    logsLoaded = false;
    logsError = null;
    logUpdate?.cancel();
    logUpdate = null;
  }
}
