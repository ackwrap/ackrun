import 'dart:async';

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';

import 'ackwrap_api.dart';
import 'ai_workbench/ai_tray.dart';
import 'acktier_api.dart';
import 'dashboard_probe_api.dart';
import 'desktop_preferences.dart';
import 'desktop_settings_api.dart';
import 'dns_api.dart';
import 'l10n/desktop_language.dart';
import 'l10n/desktop_ui_labels.dart';
import 'library_options_api.dart';
import 'node_entries_api.dart';
import 'routing_api.dart';
import 'ssh_hosts_api.dart';
import 'ssh_sessions_api.dart';
import 'workspace_request.dart';
import 'ui/acktier/acktier_page.dart';
import 'ui/ai_workbench/ai_workbench_page.dart';
import 'ui/configuration_page.dart';
import 'ui/connection_dialog.dart';
import 'ui/desktop_motion.dart';
import 'ui/desktop_session.dart';
import 'ui/dns_page.dart';
import 'ui/logs_page.dart';
import 'ui/node_entries_page.dart';
import 'ui/overview_page.dart';
import 'ui/proxy_groups_page.dart';
import 'ui/routing_page.dart';
import 'ui/settings_page.dart';
import 'ui/sources_page.dart';
import 'ui/ssh_hosts_page.dart';
import 'ui/ssh_session_view.dart';
import 'ui/window_title_bar.dart';
import 'ui/workspace_page_insets.dart';
import 'ui/desktop_viewport.dart';
import 'ui/workspace_runtime_bar.dart';
import 'ssh_workbench_window.dart';

const _sidebarWidth = 174.0;
const _railWidth = 64.0;
const _drawerWidth = 256.0;

class AckwrapDesktopApp extends StatefulWidget {
  const AckwrapDesktopApp({
    super.key,
    required this.initialEndpoint,
    this.initialToken,
    this.readManagedConnection,
    this.managedSocketPath,
    this.discoverManagedService = false,
    this.apiFactory,
    this.probe,
    this.requestCustomCaption = false,
    this.useLinuxWindowFrame = false,
    this.useNativeTray = false,
    this.languagePreference,
    this.motionPreference,
    this.themePreference,
    this.displayPreference,
  });

  final String initialEndpoint;
  final String? initialToken;
  final Future<ManagedServiceDetails?> Function()? readManagedConnection;
  final String? managedSocketPath;
  final bool discoverManagedService;
  final DesktopApiFactory? apiFactory;
  final DashboardProbe? probe;
  final bool requestCustomCaption;
  final bool useLinuxWindowFrame;
  final bool useNativeTray;
  final DesktopLanguagePreference? languagePreference;
  final DesktopMotionPreference? motionPreference;
  final DesktopThemePreference? themePreference;
  final DesktopDisplayPreference? displayPreference;

  @override
  State<AckwrapDesktopApp> createState() => _AckwrapDesktopAppState();
}

class _AckwrapDesktopAppState extends State<AckwrapDesktopApp>
    with WidgetsBindingObserver {
  late final DesktopSession _session;
  AiTrayController? _aiTray;
  late final AppLifecycleListener _lifecycle;
  late final _display =
      widget.displayPreference ?? DesktopDisplayPreference(null);
  final _palettes = <AckwrapDensity, AckwrapThemes>{};
  AckwrapThemes get _themes => _palettes.putIfAbsent(
    _display.density,
    () => AckwrapThemes(density: _display.density),
  );
  final _toastHost = GlobalKey<AckwrapToastHostState>();
  Object? _toastOwner;
  late AckwrapAppearance _appearance =
      widget.themePreference?.value ?? AckwrapAppearance.system;
  bool _windowsCaption = false;
  bool get _customCaption => _windowsCaption || widget.useLinuxWindowFrame;
  bool _foreground = true;
  late bool _simplifiedMotion = widget.motionPreference?.simplified ?? false;
  bool _savingMotion = false;

  @override
  void initState() {
    super.initState();
    final readManagedConnection = widget.readManagedConnection;
    _session = DesktopSession(
      widget.apiFactory ??
          (baseUri, token) => AckwrapApi(baseUri: baseUri, token: token),
      createManagedApi: readManagedConnection == null
          ? null
          : (token) => AckwrapApi.managed(
              readConnection: readManagedConnection,
              token: token,
              socketPath: widget.managedSocketPath,
            ),
      onOperation: (result) => _toastHost.currentState?.show(
        result.message,
        kind: result.succeeded
            ? AckwrapToastKind.success
            : AckwrapToastKind.error,
      ),
    );
    _lifecycle = AppLifecycleListener(onStateChange: _updateWindowVisibility);
    _updateWindowVisibility(WidgetsBinding.instance.lifecycleState);
    if (widget.discoverManagedService) {
      _session.connectManaged(widget.initialToken);
    } else {
      _session.connectInitial(widget.initialEndpoint, widget.initialToken);
    }
    _toastOwner = _session.connectionIdentity;
    _session.addListener(_clearStaleToasts);
    WidgetsBinding.instance.addObserver(this);
    desktopLocaleChanges.addListener(_languageChanged);
    if (widget.useNativeTray) {
      _aiTray = AiTrayController(
        _session,
        (message) => _toastHost.currentState?.show(
          message,
          kind: AckwrapToastKind.error,
        ),
      );
      ackwrapWindowChannel.setMethodCallHandler((call) async {
        if (mounted && call.method == 'aiAction') {
          await _aiTray?.select(call.arguments as String);
          return;
        }
        if (call.method != 'stopCore' || !mounted) return;
        if (_session.canRunCoreAction(CoreAction.stop)) {
          _session.runCoreAction(CoreAction.stop);
        } else {
          _toastHost.currentState?.show(
            strings.trayStopUnavailable,
            kind: AckwrapToastKind.error,
          );
        }
      });
    }
    if (widget.useNativeTray || widget.requestCustomCaption) {
      // The runner's platform handler is registered by the first frame.
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        await _aiTray?.start();
        if (!mounted || !widget.requestCustomCaption) return;
        final enabled = await enableCustomWindowsCaption();
        if (mounted && enabled) {
          setState(() => _windowsCaption = true);
        }
      });
    }
  }

  @override
  void didChangeLocales(List<Locale>? locales) {
    initializeDesktopLanguage(
      locales ?? const [],
      preferred: widget.languagePreference?.preferred,
    );
  }

  void _languageChanged() {
    _toastHost.currentState?.clear();
    setState(() {});
    _aiTray?.languageChanged();
  }

  void _updateWindowVisibility(AppLifecycleState? state) {
    final foreground = DesktopMotion.isForeground(state);
    if (_foreground != foreground) setState(() => _foreground = foreground);
    final visible = switch (state) {
      null || AppLifecycleState.resumed || AppLifecycleState.inactive => true,
      _ => false,
    };
    _session.setWindowVisible(visible);
    if (!visible) {
      PaintingBinding.instance.imageCache.clear();
    }
  }

  Future<void> _setSimplifiedMotion(bool value) async {
    if (_savingMotion || _simplifiedMotion == value) return;
    _savingMotion = true;
    try {
      await widget.motionPreference?.save(value);
      if (mounted) setState(() => _simplifiedMotion = value);
    } finally {
      _savingMotion = false;
    }
  }

  void _clearStaleToasts() {
    final owner = _session.connectionIdentity;
    if (!identical(owner, _toastOwner)) {
      _toastOwner = owner;
      _toastHost.currentState?.clear();
    }
  }

  @override
  void dispose() {
    if (widget.useNativeTray) ackwrapWindowChannel.setMethodCallHandler(null);
    desktopLocaleChanges.removeListener(_languageChanged);
    WidgetsBinding.instance.removeObserver(this);
    _lifecycle.dispose();
    _aiTray?.dispose();
    _session.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _display,
    builder: (context, _) => _app(context),
  );

  Widget _app(BuildContext context) => MaterialApp(
    title: 'Ackwrap',
    locale: desktopLocale,
    supportedLocales: supportedDesktopLocales,
    localizationsDelegates: desktopLocalizationDelegates,
    debugShowCheckedModeBanner: false,
    themeMode: _appearance.mode,
    theme: _themes.resolve(_appearance, Brightness.light),
    darkTheme: _themes.resolve(_appearance, Brightness.dark),
    themeAnimationDuration:
        !_foreground ||
            _simplifiedMotion ||
            MediaQuery.maybeOf(context)?.disableAnimations == true
        ? Duration.zero
        : DesktopMotion.transition,
    builder: (context, child) {
      final media = MediaQuery.of(context);
      final view = DesktopViewport(
        display: _display,
        child: AckwrapToastHost(
          key: _toastHost,
          labelForKind: desktopToastLabel,
          topOffset: 80,
          child: child!,
        ),
      );
      return MediaQuery(
        data: media.copyWith(
          disableAnimations: media.disableAnimations || _simplifiedMotion,
        ),
        child: TickerMode(
          enabled: _foreground,
          child: _customCaption
              ? DesktopFramedContent(
                  linux: widget.useLinuxWindowFrame,
                  child: view,
                )
              : view,
        ),
      );
    },
    home: AckwrapWorkspace(
      session: _session,
      aiTray: _aiTray,
      windowPaintsBackdrop: _customCaption,
      probe: widget.probe,
      languagePreference: widget.languagePreference,
      simplifiedMotion: _simplifiedMotion,
      onSimplifiedMotionChanged: _setSimplifiedMotion,
      appearance: _appearance,
      changeTheme: (next) {
        setState(() => _appearance = next);
        unawaited(widget.themePreference?.save(next));
      },
    ),
  );
}

const _sidebarPages = [
  DesktopPage.overview,
  DesktopPage.subscriptions,
  DesktopPage.nodes,
  DesktopPage.routing,
  DesktopPage.dns,
  DesktopPage.configuration,
  DesktopPage.logs,
  DesktopPage.settings,
  DesktopPage.aiWorkbench,
];

const _advancedPages = [
  DesktopPage.nodeEntries,
  DesktopPage.sshHosts,
  DesktopPage.ackTier,
];

List<DesktopPage> _advancedPagesFor({required bool mobileHost}) =>
    mobileHost ? const [DesktopPage.ackTier] : _advancedPages;

const _mobileQuickPages = [
  DesktopPage.overview,
  DesktopPage.nodes,
  DesktopPage.routing,
  DesktopPage.settings,
];

extension _Destination on DesktopPage {
  String get label => switch (this) {
    DesktopPage.overview => strings.dashboard,
    DesktopPage.groups => strings.proxyGroups,
    DesktopPage.subscriptions => strings.subscriptions,
    DesktopPage.nodes => strings.nodes,
    DesktopPage.routing => strings.routingRules,
    DesktopPage.dns => strings.dnsManagement,
    DesktopPage.configuration => strings.configuration,
    DesktopPage.logs => strings.logs,
    DesktopPage.settings => strings.settings,
    DesktopPage.nodeEntries => strings.nodeEntries,
    DesktopPage.sshHosts => strings.sshHosts,
    DesktopPage.ackTier => strings.ackTierPage,
    DesktopPage.aiWorkbench => strings.aiWorkbenchPage,
  };

  IconData get icon => switch (this) {
    DesktopPage.overview => Icons.dashboard_outlined,
    DesktopPage.groups => Icons.layers_outlined,
    DesktopPage.subscriptions => Icons.rss_feed_rounded,
    DesktopPage.nodes => Icons.hub_outlined,
    DesktopPage.routing => Icons.rule_rounded,
    DesktopPage.dns => Icons.dns_outlined,
    DesktopPage.configuration => Icons.integration_instructions_outlined,
    DesktopPage.logs => Icons.monitor_heart_outlined,
    DesktopPage.settings => Icons.settings_outlined,
    DesktopPage.nodeEntries => Icons.settings_input_antenna_rounded,
    DesktopPage.sshHosts => Icons.terminal_rounded,
    DesktopPage.ackTier => Icons.device_hub_outlined,
    DesktopPage.aiWorkbench => Icons.auto_awesome_outlined,
  };
}

class AckwrapWorkspace extends StatefulWidget {
  const AckwrapWorkspace({
    super.key,
    required this.session,
    this.aiTray,
    required this.changeTheme,
    required this.appearance,
    this.windowPaintsBackdrop = false,
    this.simplifiedMotion = false,
    this.onSimplifiedMotionChanged,
    this.probe,
    this.languagePreference,
    this.allowConnectionEdit = true,
    this.notice,
  });

  final DesktopSession session;
  final AiTrayController? aiTray;
  final DashboardProbe? probe;
  final DesktopLanguagePreference? languagePreference;
  final AckwrapAppearance appearance;
  final bool windowPaintsBackdrop;
  final ValueChanged<AckwrapAppearance> changeTheme;
  final bool simplifiedMotion;
  final Future<void> Function(bool)? onSimplifiedMotionChanged;
  final bool allowConnectionEdit;
  final Widget? notice;

  @override
  State<AckwrapWorkspace> createState() => _AckwrapWorkspaceState();
}

class _AckwrapWorkspaceState extends State<AckwrapWorkspace> {
  DesktopSession get session => widget.session;
  final _scaffold = GlobalKey<ScaffoldState>();
  int _refreshRevision = 0;
  SettingsCategory _initialSettings = SettingsCategory.general;
  bool? _railExpanded;
  bool _advancedExpanded = false;
  bool _drawerOpen = false;
  DesktopPage? _lastPage;
  WorkspaceRequest? _workspaceRequest;
  RoutingApi? _routing;
  DnsApi? _dns;
  LibraryOptionsApi? _libraryOptions;
  DesktopSettingsApi? _settings;
  NodeEntriesApi? _nodeEntries;
  SshHostsApi? _sshHosts;
  SshSessionsApi? _sshSessions;
  AckTierApi? _ackTier;

  void _bindWorkspace() {
    final request = session.workspaceRequest;
    if (identical(request, _workspaceRequest)) return;
    _workspaceRequest = request;
    _routing = request == null
        ? null
        : RoutingApi(
            request,
            supportsAutoApply: () => session.supportsAutoApply,
          );
    _dns = request == null
        ? null
        : DnsApi(request, management: session.managementCall);
    _libraryOptions = request == null ? null : LibraryOptionsApi(request);
    _settings = request == null ? null : DesktopSettingsApi(request);
    _nodeEntries = request == null ? null : NodeEntriesApi(request);
    _sshHosts = request == null ? null : SshHostsApi(request);
    final transport = session.managementTransport;
    _sshSessions = transport == null ? null : SshSessionsApi(transport);
    _ackTier = transport == null ? null : AckTierApi(transport);
  }

  Future<void> _editConnection() async {
    final result = await showDialog<ConnectionSettings>(
      context: context,
      builder: (context) => ConnectionDialog(
        endpoint: session.endpoint,
        allowManagedService: session.supportsManagedService,
        useManagedService: session.usesManagedService,
      ),
    );
    if (mounted && result != null) {
      if (result.endpoint case final address?) {
        session.connect(address, result.token);
      } else {
        session.connectManaged(result.token);
      }
    }
  }

  void _refresh() {
    setState(() => _refreshRevision++);
    session.refreshFromToolbar();
  }

  Widget _page({required bool mobileHost}) => switch (session.page) {
    DesktopPage.overview => OverviewPage(
      session: session,
      settings: _settings,
      probe: widget.probe,
    ),
    DesktopPage.groups => ProxyGroupsPage(
      key: ValueKey(session.connectionIdentity),
      session: session,
    ),
    DesktopPage.subscriptions ||
    DesktopPage.nodes => switch (session.libraryApi) {
      final api? => SourcesPage(
        key: ValueKey(session.connectionIdentity),
        session: session,
        api: api,
        optionsApi: _libraryOptions,
        onOpenNodes: () => session.goTo(DesktopPage.nodes),
        showNodes: session.page == DesktopPage.nodes,
        refreshRevision: _refreshRevision,
        groupRevision: session.nodeGroupRevision,
        realtimeEvents: session.workspaceUpdates,
        realtimeReady: () => session.realtimeLive,
      ),
      null => AckwrapEmptyState(
        message: strings.subscriptionsAndNodesCanBeManaged,
        icon: Icons.hub_outlined,
      ),
    },
    DesktopPage.routing => switch (_routing) {
      final api? => RoutingPage(
        key: ValueKey(session.connectionIdentity),
        api: api,
        refreshRevision: _refreshRevision,
        realtimeEvents: session.workspaceUpdates,
      ),
      null => AckwrapEmptyState(
        message: strings.routeRulesCanBeManagedBy,
        icon: Icons.rule_rounded,
      ),
    },
    DesktopPage.dns => switch (_dns) {
      final api? => DnsPage(
        key: ValueKey(session.connectionIdentity),
        api: api,
        refreshRevision: _refreshRevision,
      ),
      null => AckwrapEmptyState(
        message: strings.dnsCanBeManagedByConnecting,
        icon: Icons.dns_outlined,
      ),
    },
    DesktopPage.configuration => switch (session.configApi) {
      final api? => ConfigurationPage(
        key: ValueKey(session.connectionIdentity),
        api: api,
        coreStopped: session.coreStopped,
        modeChangeBlockReason: session.modeChangeBlockReason,
        onModeConflict: _noteModeConflictFor(session.connectionIdentity),
        canReload: session.canRunCoreAction(CoreAction.reload),
        onReload: () => session.runCoreAction(CoreAction.reload),
        onChanged: session.refresh,
        refreshRevision: _refreshRevision,
      ),
      null => AckwrapEmptyState(
        message: strings.connectToAckwrapServiceThatSupports,
        icon: Icons.tune_rounded,
      ),
    },
    DesktopPage.logs => LogsPage(
      key: ValueKey(session.connectionIdentity),
      session: session,
    ),
    DesktopPage.settings => SettingsPage(
      initialCategory: _initialSettings,
      key: ValueKey(session.connectionIdentity),
      api: _settings,
      endpoint: session.endpoint,
      refreshRevision: _refreshRevision,
      onConnection: widget.allowConnectionEdit ? _editConnection : null,
      languagePreference: widget.languagePreference,
      simplifiedMotion: widget.simplifiedMotion,
      onSimplifiedMotionChanged: widget.onSimplifiedMotionChanged,
      networkEvents: session.workspaceUpdates,
      networkCoreOperationPending: session.pendingAction != null,
      bypassCoreStopped: session.coreStopped,
      onOpenOverview: () => session.goTo(DesktopPage.overview),
      onOpenCoreLogs: () {
        session.showLogs(LogSource.core);
        session.goTo(DesktopPage.logs);
      },
    ),
    DesktopPage.nodeEntries =>
      mobileHost
          ? OverviewPage(
              session: session,
              settings: _settings,
              probe: widget.probe,
            )
          : switch ((_nodeEntries, _libraryOptions)) {
              (final api?, final library?) => NodeEntriesPage(
                key: ValueKey(session.connectionIdentity),
                api: api,
                library: library,
                refreshRevision: _refreshRevision,
              ),
              _ => AckwrapEmptyState(
                message: strings.nodeEntranceCanBeManagedBy,
                icon: Icons.settings_input_antenna_rounded,
              ),
            },
    DesktopPage.sshHosts =>
      mobileHost
          ? OverviewPage(
              session: session,
              settings: _settings,
              probe: widget.probe,
            )
          : switch ((_sshHosts, _nodeEntries, _settings)) {
              (final api?, final entries?, final settings?) => SshHostsPage(
                key: ValueKey(session.connectionIdentity),
                api: api,
                entries: entries,
                settings: settings,
                sessions: _sshSessions,
                openWorkbench: mobileHost
                    ? switch (_sshSessions) {
                        final sessions? =>
                          (host) => Navigator.of(context).push<void>(
                            MaterialPageRoute<void>(
                              builder: (routeContext) => Scaffold(
                                appBar: AppBar(
                                  backgroundColor: AckwrapTokens.of(
                                    routeContext,
                                  ).sidebar,
                                  surfaceTintColor: Colors.transparent,
                                  title: Text(host.name),
                                ),
                                body: SafeArea(
                                  child: SshSessionView(
                                    hostId: host.id,
                                    hostName: host.name,
                                    hosts: api,
                                    sessions: sessions,
                                    workbench: true,
                                    windowVisible: session.windowVisibility,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        null => null,
                      }
                    : switch (session.managementTransport) {
                        final transport? => (host) => openSshWorkbenchWindow(
                          transport,
                          host,
                          AckwrapTokens.of(context),
                        ),
                        null => null,
                      },
                endpoint: session.endpoint,
                refreshRevision: _refreshRevision,
              ),
              _ => AckwrapEmptyState(
                message: strings.sshHostCanBeManagedBy,
                icon: Icons.terminal_rounded,
              ),
            },
    DesktopPage.aiWorkbench => AiWorkbenchPage(
      windowVisibility: session.windowVisibility,
      tray: widget.aiTray,
      onOpenMcpSettings: () {
        _initialSettings = SettingsCategory.mcp;
        session.goTo(DesktopPage.settings);
      },
      key: ValueKey(session.connectionIdentity),
      call:
          const {
            'localhost',
            '127.0.0.1',
            '::1',
          }.contains(session.endpoint?.host)
          ? session.managementTransport?.callManagement
          : null,
      refreshRevision: _refreshRevision,
      realtimeEvents: session.workspaceUpdates,
    ),
    DesktopPage.ackTier => switch (_ackTier) {
      final api? => AckTierPage(
        key: ValueKey(session.connectionIdentity),
        api: api,
        visible: session.windowVisible && session.isOnline,
        refreshRevision: _refreshRevision,
      ),
      null => AckwrapEmptyState(
        message: strings.ackTierConnectBackend,
        icon: Icons.device_hub_outlined,
      ),
    },
  };

  VoidCallback _noteModeConflictFor(Object? owner) =>
      () => session.noteModeChangeConflict(owner);

  bool _reviewingConfig = false;
  Future<void> _reviewConfiguration(Map<String, dynamic> review) async {
    if (_reviewingConfig) return;
    final session = widget.session;
    final identity = session.connectionIdentity;
    _reviewingConfig = true;
    try {
      if (review['status'] == 'confirmation_required') {
        final diff = review['changes'];
        if (diff is! Map || review['revision'] is! String) return;
        final hasDeviceCounts = const [
          'added',
          'removed',
          'exits',
          'allow_lists',
        ].any((key) => (diff[key] ?? 0) != 0);
        final message = [
          if (review['proxy_mode'] case final String mode)
            '${strings.proxyMode} · ${switch (mode) {
              'rule' => strings.rule,
              'global' => strings.global,
              'direct' => strings.direct,
              _ => '',
            }}',
          if (diff['restart'] == true)
            strings.configRestartReview
          else if (review['proxy_mode'] == null &&
              review['stopped'] != true &&
              (diff['order'] == true ||
                  (diff['exits'] ?? 0) != 0 ||
                  (diff['allow_lists'] ?? 0) != 0))
            strings.configFlowReview,
          if (diff['recovery'] == true) strings.configRecoveryReview,
          if (diff['order'] == true) strings.configOrderReview,
          if (diff['replacement'] == true) strings.configReplacementReview,
          if (diff['unmanaged'] == true) strings.configReplaceUnmanaged,
          if (diff['protection'] == true) strings.configProtectionPool,
          if (hasDeviceCounts)
            strings.configReviewCounts(
              '${diff['added'] ?? 0}',
              '${diff['removed'] ?? 0}',
              '${diff['exits'] ?? 0}',
              '${diff['allow_lists'] ?? 0}',
            ),
          if (hasDeviceCounts || diff['restart'] != true)
            strings.configReviewHint,
        ].join('\n');
        final ok = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(strings.configReviewTitle),
            scrollable: true,
            content: Text(message),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(strings.cancel),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(
                  diff['restart'] == true
                      ? strings.configRestartAction
                      : strings.apply,
                ),
              ),
            ],
          ),
        );
        if (ok != true || !mounted || !identical(widget.session, session)) {
          return;
        }
      }
      await session.resolveConfig(review);
    } catch (_) {
      if (mounted && identical(identity, widget.session.connectionIdentity)) {
        AckwrapToastHost.show(
          context,
          strings.operationNotCompleteRefreshAndTry,
          kind: AckwrapToastKind.error,
        );
      }
    } finally {
      _reviewingConfig = false;
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) => LayoutBuilder(
      builder: (context, constraints) {
        _bindWorkspace();
        final text = AppLocalizations.of(context) ?? strings;
        final page = session.page;
        if (page != DesktopPage.settings) {
          _initialSettings = SettingsCategory.general;
        }
        final mobileHost = SystemVpnScope.maybeOf(context) != null;
        final advancedPages = _advancedPagesFor(mobileHost: mobileHost);
        if (mobileHost &&
            (page == DesktopPage.nodeEntries || page == DesktopPage.sshHosts)) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted &&
                (session.page == DesktopPage.nodeEntries ||
                    session.page == DesktopPage.sshHosts)) {
              session.goTo(DesktopPage.overview);
            }
          });
        }
        if (mobileHost && _lastPage != page) {
          _lastPage = page;
          if (advancedPages.contains(page)) _advancedExpanded = true;
        }
        final isLibrary =
            page == DesktopPage.subscriptions || page == DesktopPage.nodes;
        final hasRail = constraints.maxWidth >= 650;
        if (hasRail && _drawerOpen) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            _scaffold.currentState?.closeDrawer();
            if (_drawerOpen) setState(() => _drawerOpen = false);
          });
        }
        final drawerOpen = !hasRail && _drawerOpen;
        final expanded =
            _railExpanded ?? constraints.maxWidth >= workspaceWideWidth;
        final insets = !mobileHost
            ? WorkspacePageInsets.desktop(
                constraints.maxWidth,
                hasRail ? (expanded ? _sidebarWidth : _railWidth) : 0,
                form:
                    page == DesktopPage.settings ||
                    page == DesktopPage.configuration,
              )
            : constraints.maxWidth < 640
            ? const EdgeInsets.fromLTRB(10, 8, 10, 12)
            : WorkspacePageInsets.forWidth(constraints.maxWidth);
        final inSettings = page == DesktopPage.settings;
        final inOverview = page == DesktopPage.overview;
        final usesPageActions =
            (isLibrary && session.libraryApi != null) ||
            (page == DesktopPage.routing && _routing != null) ||
            (page == DesktopPage.dns && _dns != null) ||
            (page == DesktopPage.configuration && session.configApi != null) ||
            (page == DesktopPage.nodeEntries && _nodeEntries != null) ||
            (page == DesktopPage.sshHosts && _sshHosts != null) ||
            (page == DesktopPage.ackTier && _ackTier != null) ||
            page == DesktopPage.aiWorkbench ||
            page == DesktopPage.logs ||
            inSettings;
        final refreshLabel = inOverview
            ? text.refreshDashboard
            : usesPageActions
            ? null
            : text.refreshCurrentPage;
        final t = AckwrapTokens.of(context);
        final glass = t.glass && !MediaQuery.highContrastOf(context);
        final scaffoldWidget = Scaffold(
          backgroundColor: glass ? Colors.transparent : null,
          key: _scaffold,
          onDrawerChanged: mobileHost
              ? (open) => setState(() {
                  _drawerOpen = open;
                  if (open && advancedPages.contains(session.page)) {
                    _advancedExpanded = true;
                  }
                })
              : null,
          drawer: hasRail && !_drawerOpen
              ? null
              : Drawer(
                  width: _drawerWidth,
                  child: SafeArea(
                    child: Builder(
                      builder: (context) => _WorkspaceRail(
                        selected: page,
                        mobileHost: mobileHost,
                        expanded: true,
                        advancedExpanded: _advancedExpanded,
                        onToggleAdvanced: () => setState(
                          () => _advancedExpanded = !_advancedExpanded,
                        ),
                        onSelect: (destination) {
                          Scaffold.of(context).closeDrawer();
                          session.goTo(destination);
                        },
                      ),
                    ),
                  ),
                ),
          bottomNavigationBar: mobileHost && !hasRail
              ? _MobileBottomBar(
                  page: page,
                  drawerOpen: drawerOpen,
                  onSelect: (destination) {
                    if (_drawerOpen) _scaffold.currentState?.closeDrawer();
                    session.goTo(destination);
                  },
                  onOpenMore: () => _scaffold.currentState?.openDrawer(),
                )
              : null,
          body: Builder(
            builder: (context) => SafeArea(
              child: Row(
                children: [
                  if (hasRail)
                    _WorkspaceRail(
                      selected: page,
                      mobileHost: mobileHost,
                      expanded: expanded,
                      advancedExpanded: _advancedExpanded,
                      onToggleAdvanced: () => setState(() {
                        if (expanded) {
                          _advancedExpanded = !_advancedExpanded;
                        } else {
                          _railExpanded = true;
                          _advancedExpanded = true;
                        }
                      }),
                      onSelect: session.goTo,
                      onToggle: () => setState(() => _railExpanded = !expanded),
                    ),
                  Expanded(
                    key: const ValueKey('workspace-body'),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        WorkspaceRuntimeBar(
                          horizontalInset:
                              !mobileHost &&
                                  constraints.maxWidth >= workspaceWideWidth
                              ? insets.left
                              : null,
                          session: session,
                          title: page.label,
                          changeTheme: widget.changeTheme,
                          appearance: widget.appearance,
                          refreshLabel: refreshLabel,
                          onRefresh:
                              refreshLabel == null || session.endpoint == null
                              ? null
                              : inOverview
                              ? (session.pendingAction == null
                                    ? session.refreshFromToolbar
                                    : null)
                              : _refresh,
                          openNavigation: hasRail
                              ? null
                              : () => Scaffold.of(context).openDrawer(),
                          goBack: page == DesktopPage.groups
                              ? () => session.goTo(DesktopPage.overview)
                              : null,
                        ),
                        if (session.reconcile case final review?
                            when session.isOnline &&
                                (review['status'] == 'confirmation_required' ||
                                    review['status'] == 'failed'))
                          Padding(
                            padding: insets.copyWith(top: 0, bottom: 6),
                            child: AckwrapNotice(
                              message: review['error'] == 'dns_flush'
                                  ? strings.configDNSFlushFailed
                                  : review['error'] == 'post_sync'
                                  ? strings.configPostSyncFailed
                                  : review['error'] == 'exposure_sync'
                                  ? strings.configExposureSyncFailed
                                  : review['error'] == 'missing_nodes'
                                  ? strings.enableNodeFirst
                                  : review['status'] == 'failed'
                                  ? strings.configAutoFailed
                                  : review['changes']?['restart'] == true
                                  ? strings.configRestartPending
                                  : strings.configPending,
                              isError: review['status'] == 'failed',
                              actionLabel: review['status'] == 'failed'
                                  ? strings.quickRuleRetryApply
                                  : strings.configReview,
                              onAction: () => _reviewConfiguration(review),
                            ),
                          ),
                        if (widget.notice case final notice?)
                          Padding(
                            padding: insets.copyWith(
                              top: 0,
                              bottom: mobileHost ? 6 : 8,
                            ),
                            child: notice,
                          )
                        else if (session.connectionError case final error?)
                          Padding(
                            padding: insets.copyWith(top: 0, bottom: 8),
                            child: AckwrapNotice(
                              message: error,
                              isError: true,
                              actionLabel:
                                  !inSettings && widget.allowConnectionEdit
                                  ? strings.connectionSettings
                                  : null,
                              onAction:
                                  !inSettings && widget.allowConnectionEdit
                                  ? _editConnection
                                  : null,
                            ),
                          ),
                        Expanded(
                          child: WorkspacePageInsets(
                            value: insets,
                            child: _page(mobileHost: mobileHost),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        final workspace = CustomPaint(
          painter: glass && !widget.windowPaintsBackdrop
              ? AckwrapTide(t.dark)
              : null,
          child: scaffoldWidget,
        );
        if (!mobileHost) return workspace;
        return PopScope(
          canPop: drawerOpen || page == DesktopPage.overview,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && !drawerOpen) session.goTo(DesktopPage.overview);
          },
          child: workspace,
        );
      },
    ),
  );
}

class _MobileBottomBar extends StatefulWidget {
  const _MobileBottomBar({
    required this.page,
    required this.drawerOpen,
    required this.onSelect,
    required this.onOpenMore,
  });

  final DesktopPage page;
  final bool drawerOpen;
  final ValueChanged<DesktopPage> onSelect;
  final VoidCallback onOpenMore;

  @override
  State<_MobileBottomBar> createState() => _MobileBottomBarState();
}

class _MobileBottomBarState extends State<_MobileBottomBar> {
  double? _dragIndex;
  bool _pressed = false;

  void _reset() => setState(() {
    _dragIndex = null;
    _pressed = false;
  });

  @override
  Widget build(BuildContext context) {
    final page = widget.page;
    final drawerOpen = widget.drawerOpen;
    final onSelect = widget.onSelect;
    final onOpenMore = widget.onOpenMore;
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context);
    final zh = desktopLocale.languageCode == 'zh';
    final tabs =
        <
          ({
            Key key,
            IconData icon,
            String label,
            bool selected,
            VoidCallback onTap,
          })
        >[
          (
            key: const ValueKey('mobile-tab-0'),
            icon: Icons.dashboard_outlined,
            label: strings.dashboard,
            selected: !drawerOpen && page == DesktopPage.overview,
            onTap: () => onSelect(DesktopPage.overview),
          ),
          (
            key: const ValueKey('mobile-tab-1'),
            icon: Icons.hub_outlined,
            label: zh ? '节点' : strings.nodes,
            selected: !drawerOpen && page == DesktopPage.nodes,
            onTap: () => onSelect(DesktopPage.nodes),
          ),
          (
            key: const ValueKey('mobile-tab-2'),
            icon: Icons.rule_rounded,
            label: zh ? '规则' : strings.routingRules,
            selected: !drawerOpen && page == DesktopPage.routing,
            onTap: () => onSelect(DesktopPage.routing),
          ),
          (
            key: const ValueKey('mobile-tab-3'),
            icon: Icons.settings_outlined,
            label: strings.settings,
            selected: !drawerOpen && page == DesktopPage.settings,
            onTap: () => onSelect(DesktopPage.settings),
          ),
          (
            key: const ValueKey('mobile-tab-4'),
            icon: Icons.more_horiz_rounded,
            label: strings.more,
            selected: drawerOpen || !_mobileQuickPages.contains(page),
            onTap: onOpenMore,
          ),
        ];
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final index = tabs.indexWhere((tab) => tab.selected);
    final preview = _dragIndex?.round();
    final highlighted = preview == null
        ? index
        : (rtl ? tabs.length - 1 - preview : preview);
    final motion =
        t.glass &&
        !MediaQuery.disableAnimationsOf(context) &&
        !MediaQuery.reduceMotionOf(context);
    final row = Row(
      children: [
        for (final (i, tab) in tabs.indexed)
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 2),
              child: Semantics(
                key: tab.key,
                button: true,
                selected: tab.selected,
                child: InkWell(
                  borderRadius: BorderRadius.circular(t.glass ? 99 : 10),
                  onTap: tab.onTap,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: tab.selected && !t.glass
                          ? t.accent.withValues(alpha: .13)
                          : null,
                      borderRadius: BorderRadius.circular(t.glass ? 99 : 10),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 2,
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          if (motion)
                            TweenAnimationBuilder<double>(
                              key: ValueKey(i == highlighted),
                              duration: const Duration(milliseconds: 350),
                              tween: Tween(begin: 0, end: 1),
                              builder: (context, value, icon) =>
                                  Transform.scale(
                                    scale: i != highlighted
                                        ? 1
                                        : _pressed
                                        ? 1.14
                                        : 1 + .18 * 4 * value * (1 - value),
                                    child: icon,
                                  ),
                              child: Icon(tab.icon, size: 17),
                            )
                          else
                            Icon(
                              tab.icon,
                              size: 17,
                              color: tab.selected ? t.accent : t.sidebarText,
                            ),
                          const SizedBox(height: 2),
                          Flexible(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                tab.label,
                                maxLines: 1,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: tab.selected
                                      ? t.accent
                                      : t.sidebarText,
                                  fontWeight: tab.selected
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
    return AckwrapGlass(
      fallback: t.sidebar,
      margin: EdgeInsets.fromLTRB(
        13,
        4,
        13,
        8 + MediaQuery.paddingOf(context).bottom,
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: t.glass
              ? null
              : Border(top: BorderSide(color: t.sidebarDivider)),
        ),
        child: SafeArea(
          top: false,
          bottom: !t.glass,
          child: SizedBox(
            height: t.glass ? 54 : 44,
            child: !t.glass
                ? row
                : LayoutBuilder(
                    builder: (context, size) {
                      void follow(Offset point) {
                        final outside =
                            point.dy < -24 || point.dy > size.maxHeight + 24;
                        setState(() {
                          _dragIndex = outside
                              ? null
                              : (point.dx * tabs.length / size.maxWidth - .5)
                                    .clamp(0.0, tabs.length - 1.0);
                        });
                      }

                      return Listener(
                        onPointerCancel: (_) => _reset(),
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          excludeFromSemantics: true,
                          onHorizontalDragDown: (_) =>
                              setState(() => _pressed = true),
                          onHorizontalDragStart: (event) =>
                              follow(event.localPosition),
                          onHorizontalDragUpdate: (event) =>
                              follow(event.localPosition),
                          onHorizontalDragCancel: _reset,
                          onHorizontalDragEnd: (_) {
                            final index = _dragIndex?.round();
                            _reset();
                            if (index == null) return;
                            final tab =
                                tabs[rtl ? tabs.length - 1 - index : index];
                            if (!tab.selected) tab.onTap();
                          },
                          child: AckwrapLiquidIndicator(
                            selected: index,
                            count: tabs.length,
                            inset: const EdgeInsets.all(4),
                            pressed: _pressed,
                            dragIndex: _dragIndex,
                            destinations: row,
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ),
      ),
    );
  }
}

class _WorkspaceRail extends StatefulWidget {
  const _WorkspaceRail({
    required this.selected,
    required this.expanded,
    required this.advancedExpanded,
    required this.onToggleAdvanced,
    required this.onSelect,
    this.mobileHost = false,
    this.onToggle,
  });

  final DesktopPage selected;
  final bool expanded, advancedExpanded, mobileHost;
  final ValueChanged<DesktopPage> onSelect;
  final VoidCallback onToggleAdvanced;
  final VoidCallback? onToggle;

  @override
  State<_WorkspaceRail> createState() => _WorkspaceRailState();
}

class _WorkspaceRailState extends State<_WorkspaceRail> {
  static const _rabbitWidth = 39.0;
  static const _rabbitPeekHeight = 30.0;

  final _track = GlobalKey();
  final _advanced = GlobalKey();
  final _rows = {for (final page in DesktopPage.values) page: GlobalKey()};
  final _selectionLink = LayerLink();
  Rect? _highlight;
  bool? _highlightExpanded;
  bool _measuring = false;

  List<DesktopPage> get _visibleAdvancedPages =>
      _advancedPagesFor(mobileHost: widget.mobileHost);
  bool get _showAdvanced => widget.expanded && widget.advancedExpanded;
  bool get _selectAdvanced =>
      !_showAdvanced && _visibleAdvancedPages.contains(widget.selected);
  DesktopPage get _destination => widget.selected == DesktopPage.groups
      ? DesktopPage.overview
      : widget.selected;

  void _measureAfterLayout() {
    if (_measuring) return;
    _measuring = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _measuring = false;
      if (!mounted) return;
      final key = _selectAdvanced ? _advanced : _rows[_destination];
      final track = _track.currentContext?.findRenderObject();
      final row = key?.currentContext?.findRenderObject();
      if (track is! RenderBox) return;
      if (row is! RenderBox || !row.hasSize) {
        if (_highlight != null) setState(() => _highlight = null);
        return;
      }
      final bounds = row.localToGlobal(Offset.zero, ancestor: track) & row.size;
      if (_highlight != bounds || _highlightExpanded != widget.expanded) {
        setState(() {
          _highlight = bounds;
          _highlightExpanded = widget.expanded;
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final t = AckwrapTokens.of(context);
    final mobileHost = SystemVpnScope.maybeOf(context) != null;
    final sidebarPages = mobileHost
        ? _sidebarPages.where((page) => page != DesktopPage.aiWorkbench)
        : _sidebarPages;
    final mobileDrawer = mobileHost && widget.onToggle == null;
    final itemHeight = mobileHost
        ? (mobileDrawer ? 42.0 : 36.0)
        : (t.compact ? t.controlHeight(35) : 40.0);
    final advancedItemHeight = mobileHost
        ? (mobileDrawer ? 40.0 : 32.0)
        : (t.compact ? t.controlHeight(32) : 36.0);
    final itemBottomPadding = mobileHost ? 3.0 : 5.0;
    final expanded = widget.expanded;
    final onToggle = widget.onToggle;
    final highlight = _highlightExpanded == expanded ? _highlight : null;
    _measureAfterLayout();
    Widget destination(DesktopPage page, {bool advanced = false}) => Padding(
      padding: EdgeInsetsDirectional.only(
        start: advanced ? 10 : 0,
        bottom: itemBottomPadding,
      ),
      child: SizeChangedLayoutNotifier(
        key: _rows[page],
        child: AckwrapNavigationItem(
          key: ValueKey('desktop-nav-${page.name}'),
          label: switch (page) {
            DesktopPage.ackTier when onToggle != null => strings.ackTierNav,
            DesktopPage.aiWorkbench when onToggle != null =>
              strings.aiWorkbenchNav,
            _ => page.label,
          },
          badge: switch (page) {
            DesktopPage.ackTier || DesktopPage.aiWorkbench => 'Beta',
            _ => null,
          },
          icon: page.icon,
          height: advanced ? advancedItemHeight : itemHeight,
          fontSize: mobileDrawer ? (advanced ? 14 : 15) : null,
          iconSize: mobileDrawer ? (advanced ? 17 : 19) : 18,
          showLabel: expanded,
          selected: page == _destination,
          paintSelection: highlight == null,
          onPressed: () => widget.onSelect(page),
        ),
      ),
    );
    final logo = Image.asset(
      'assets/ackwrap.png',
      package: mobileHost ? 'ackwrap_desktop' : null,
      width: 36,
      height: 36,
      cacheWidth: (36 * MediaQuery.devicePixelRatioOf(context)).round(),
      cacheHeight: (36 * MediaQuery.devicePixelRatioOf(context)).round(),
      excludeFromSemantics: true,
    );
    final brandTitle = Text(
      'AckWrap',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.titleLarge?.copyWith(
        fontSize: 18,
        fontWeight: FontWeight.w700,
      ),
    );
    return AckwrapGlass(
      fallback: t.sidebar,
      radius: onToggle == null ? 0 : 26,
      margin: onToggle == null
          ? EdgeInsets.zero
          : const EdgeInsets.fromLTRB(10, 10, 0, 10),
      child: SizedBox(
        width: expanded
            ? (onToggle == null ? _drawerWidth : _sidebarWidth)
            : _railWidth,
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: t.glass
                ? null
                : Border(right: BorderSide(color: t.sidebarDivider)),
          ),
          child: Column(
            children: [
              if (mobileDrawer)
                Container(
                  height: 48,
                  padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 8, 0),
                  decoration: BoxDecoration(
                    border: Border(bottom: BorderSide(color: t.sidebarDivider)),
                  ),
                  child: Row(
                    children: [
                      logo,
                      const SizedBox(width: 10),
                      Expanded(child: brandTitle),
                      IconButton(
                        key: const ValueKey('drawer-close'),
                        tooltip: strings.close,
                        icon: const Icon(Icons.close_rounded, size: 18),
                        onPressed: () => Navigator.of(context).maybePop(),
                      ),
                    ],
                  ),
                )
              else
                Padding(
                  padding: EdgeInsets.only(
                    top: t.glass ? 14 : 0,
                    bottom: expanded ? 0 : 16,
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      logo,
                      if (expanded) ...[
                        const SizedBox(width: 12),
                        Flexible(child: brandTitle),
                      ],
                    ],
                  ),
                ),
              Expanded(
                child: TooltipVisibility(
                  visible: !expanded,
                  child: SingleChildScrollView(
                    child: NotificationListener<SizeChangedLayoutNotification>(
                      onNotification: (_) {
                        _measureAfterLayout();
                        return false;
                      },
                      child: Stack(
                        key: _track,
                        clipBehavior: Clip.none,
                        fit: StackFit.passthrough,
                        children: [
                          if (highlight != null) _selection(context, highlight),
                          Padding(
                            padding: EdgeInsets.fromLTRB(
                              9,
                              expanded ? _rabbitPeekHeight : 4,
                              9,
                              0,
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                for (final page in sidebarPages)
                                  destination(page),
                                Padding(
                                  padding: EdgeInsets.only(
                                    bottom: itemBottomPadding,
                                  ),
                                  child: SizeChangedLayoutNotifier(
                                    key: _advanced,
                                    child: AckwrapNavigationItem(
                                      key: const ValueKey(
                                        'desktop-nav-advanced',
                                      ),
                                      label: strings.advancedTools,
                                      icon: Icons.build_outlined,
                                      height: itemHeight,
                                      fontSize: mobileDrawer ? 15 : null,
                                      iconSize: mobileDrawer ? 19 : 18,
                                      showLabel: expanded,
                                      disclosureExpanded: _showAdvanced,
                                      selected: _selectAdvanced,
                                      paintSelection: highlight == null,
                                      onPressed: widget.onToggleAdvanced,
                                    ),
                                  ),
                                ),
                                if (_showAdvanced)
                                  for (final page in _visibleAdvancedPages)
                                    destination(page, advanced: true),
                              ],
                            ),
                          ),
                          if (!t.glass && highlight != null && expanded)
                            _rabbitPeek(context),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              if (!t.glass &&
                  expanded &&
                  MediaQuery.sizeOf(context).height >= 630)
                DesktopMotionCue(
                  trigger: theme.brightness,
                  builder: DesktopMotion.fade,
                  child: const AckwrapCreamSticker(
                    CreamSticker.sidebarSky,
                    width: 140,
                  ),
                ),
              if (onToggle != null)
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: IconButton(
                    tooltip: expanded
                        ? strings.collapseSidebar
                        : strings.expandSidebar,
                    icon: Icon(
                      expanded
                          ? Icons.chevron_left_rounded
                          : Icons.chevron_right_rounded,
                      size: 16,
                    ),
                    onPressed: onToggle,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _selection(BuildContext context, Rect bounds) {
    if (AckwrapTokens.of(context).glass) {
      return Positioned.fill(child: AckwrapLiquidThumb(target: bounds));
    }
    final motion = DesktopMotion.enabledOf(context);
    return Positioned(
      top: 0,
      left: 0,
      width: bounds.width,
      height: bounds.height,
      child: IgnorePointer(
        child: TweenAnimationBuilder<Offset>(
          duration: motion ? DesktopMotion.transition : Duration.zero,
          curve: DesktopMotion.rebound,
          tween: Tween(end: bounds.topLeft),
          builder: (_, offset, child) => Transform.translate(
            offset: motion ? offset : bounds.topLeft,
            child: child,
          ),
          child: CompositedTransformTarget(
            link: _selectionLink,
            child: const AckwrapNavigationHighlight(),
          ),
        ),
      ),
    );
  }

  Widget _rabbitPeek(BuildContext context) {
    final direction = Directionality.of(context);
    // Follow the same highlight above the rows' hover paint, exposing only
    // the part of the rabbit above the selected row.
    return Positioned(
      top: 0,
      left: 0,
      child: IgnorePointer(
        child: CompositedTransformFollower(
          link: _selectionLink,
          showWhenUnlinked: false,
          targetAnchor: AlignmentDirectional.topEnd.resolve(direction),
          followerAnchor: AlignmentDirectional.bottomEnd.resolve(direction),
          offset: Offset(direction == TextDirection.ltr ? -1 : 1, 0),
          child: SizedBox(
            width: _rabbitWidth,
            height: _rabbitPeekHeight,
            child: ClipRect(
              child: OverflowBox(
                alignment: Alignment.topCenter,
                minHeight: 0,
                maxHeight: double.infinity,
                child: DesktopMotionCue(
                  trigger: widget.selected == DesktopPage.overview
                      ? DesktopPage.overview
                      : null,
                  builder: (_, phase, child) => Transform.translate(
                    offset: Offset(
                      0,
                      5 * (1 - DesktopMotion.rebound.transform(phase)),
                    ),
                    child: child,
                  ),
                  child: const AckwrapCreamSticker(
                    CreamSticker.rabbit,
                    width: _rabbitWidth,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
