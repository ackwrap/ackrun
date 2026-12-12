import 'dart:async';

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';

import 'ackwrap_api.dart';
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
import 'ui/window_title_bar.dart';
import 'ui/workspace_page_insets.dart';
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
    this.useNativeTray = false,
    this.languagePreference,
    this.motionPreference,
  });

  final String initialEndpoint;
  final String? initialToken;
  final Future<ManagedServiceDetails?> Function()? readManagedConnection;
  final String? managedSocketPath;
  final bool discoverManagedService;
  final DesktopApiFactory? apiFactory;
  final DashboardProbe? probe;
  final bool requestCustomCaption;
  final bool useNativeTray;
  final DesktopLanguagePreference? languagePreference;
  final DesktopMotionPreference? motionPreference;

  @override
  State<AckwrapDesktopApp> createState() => _AckwrapDesktopAppState();
}

class _AckwrapDesktopAppState extends State<AckwrapDesktopApp>
    with WidgetsBindingObserver {
  late final DesktopSession _session;
  late final AppLifecycleListener _lifecycle;
  late final _lightTheme = ackwrapTheme(Brightness.light);
  late final _darkTheme = ackwrapTheme(Brightness.dark);
  final _toastHost = GlobalKey<AckwrapToastHostState>();
  Object? _toastOwner;
  ThemeMode _mode = ThemeMode.system;
  bool _customCaption = false;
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
      ackwrapWindowChannel.setMethodCallHandler((call) async {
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
        if (widget.useNativeTray) await syncDesktopTrayLanguage();
        if (!mounted || !widget.requestCustomCaption) return;
        final enabled = await enableCustomWindowsCaption();
        if (mounted && enabled) {
          setState(() => _customCaption = true);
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
    if (widget.useNativeTray) unawaited(syncDesktopTrayLanguage());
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
    _session.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Ackwrap',
    locale: desktopLocale,
    supportedLocales: supportedDesktopLocales,
    localizationsDelegates: desktopLocalizationDelegates,
    debugShowCheckedModeBanner: false,
    themeMode: _mode,
    theme: _lightTheme,
    darkTheme: _darkTheme,
    themeAnimationDuration:
        !_foreground ||
            _simplifiedMotion ||
            MediaQuery.maybeOf(context)?.disableAnimations == true
        ? Duration.zero
        : DesktopMotion.transition,
    builder: (context, child) {
      final media = MediaQuery.of(context);
      return MediaQuery(
        data: media.copyWith(
          disableAnimations: media.disableAnimations || _simplifiedMotion,
        ),
        child: TickerMode(
          enabled: _foreground,
          child: AckwrapToastHost(
            key: _toastHost,
            labelForKind: desktopToastLabel,
            topOffset: 80 + (_customCaption ? windowsCaptionHeight : 0),
            child: _customCaption
                ? WindowsFramedContent(child: child!)
                : child!,
          ),
        ),
      );
    },
    home: _DesktopWorkspace(
      session: _session,
      probe: widget.probe,
      languagePreference: widget.languagePreference,
      simplifiedMotion: _simplifiedMotion,
      onSimplifiedMotionChanged: _setSimplifiedMotion,
      changeTheme: (brightness) => setState(() {
        _mode = brightness == Brightness.dark
            ? ThemeMode.light
            : ThemeMode.dark;
      }),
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

class _DesktopWorkspace extends StatefulWidget {
  const _DesktopWorkspace({
    required this.session,
    required this.changeTheme,
    required this.simplifiedMotion,
    required this.onSimplifiedMotionChanged,
    this.probe,
    this.languagePreference,
  });

  final DesktopSession session;
  final DashboardProbe? probe;
  final DesktopLanguagePreference? languagePreference;
  final ValueChanged<Brightness> changeTheme;
  final bool simplifiedMotion;
  final Future<void> Function(bool) onSimplifiedMotionChanged;

  @override
  State<_DesktopWorkspace> createState() => _DesktopWorkspaceState();
}

class _DesktopWorkspaceState extends State<_DesktopWorkspace> {
  DesktopSession get session => widget.session;
  int _refreshRevision = 0;
  bool? _railExpanded;
  bool _advancedExpanded = false;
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
    _routing = request == null ? null : RoutingApi(request);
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

  Widget _page() => switch (session.page) {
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
      key: ValueKey(session.connectionIdentity),
      api: _settings,
      endpoint: session.endpoint,
      refreshRevision: _refreshRevision,
      onConnection: _editConnection,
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
    DesktopPage.nodeEntries => switch ((_nodeEntries, _libraryOptions)) {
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
    DesktopPage.sshHosts => switch ((_sshHosts, _nodeEntries, _settings)) {
      (final api?, final entries?, final settings?) => SshHostsPage(
        key: ValueKey(session.connectionIdentity),
        api: api,
        entries: entries,
        settings: settings,
        sessions: _sshSessions,
        openWorkbench: switch (session.managementTransport) {
          final api? => (host) => openSshWorkbenchWindow(
            api,
            host,
            Theme.of(context).brightness,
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
      refreshRevision: _refreshRevision,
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

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) => LayoutBuilder(
      builder: (context, constraints) {
        _bindWorkspace();
        final text = AppLocalizations.of(context) ?? strings;
        final page = session.page;
        final isLibrary =
            page == DesktopPage.subscriptions || page == DesktopPage.nodes;
        final hasRail = constraints.maxWidth >= 650;
        final expanded =
            _railExpanded ?? constraints.maxWidth >= workspaceWideWidth;
        final insets = WorkspacePageInsets.forWidth(constraints.maxWidth);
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
        return Scaffold(
          drawer: hasRail
              ? null
              : Drawer(
                  width: _drawerWidth,
                  child: SafeArea(
                    child: Builder(
                      builder: (context) => _WorkspaceRail(
                        selected: page,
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
          body: Builder(
            builder: (context) => SafeArea(
              child: Row(
                children: [
                  if (hasRail)
                    _WorkspaceRail(
                      selected: page,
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
                          session: session,
                          title: page.label,
                          changeTheme: widget.changeTheme,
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
                        if (session.connectionError case final error?)
                          Padding(
                            padding: insets.copyWith(top: 0, bottom: 8),
                            child: AckwrapNotice(
                              message: error,
                              isError: true,
                              actionLabel: inSettings
                                  ? null
                                  : strings.connectionSettings,
                              onAction: inSettings ? null : _editConnection,
                            ),
                          ),
                        Expanded(
                          child: WorkspacePageInsets(
                            value: insets,
                            child: _page(),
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
      },
    ),
  );
}

class _WorkspaceRail extends StatefulWidget {
  const _WorkspaceRail({
    required this.selected,
    required this.expanded,
    required this.advancedExpanded,
    required this.onToggleAdvanced,
    required this.onSelect,
    this.onToggle,
  });

  final DesktopPage selected;
  final bool expanded, advancedExpanded;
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

  bool get _showAdvanced => widget.expanded && widget.advancedExpanded;
  bool get _selectAdvanced =>
      !_showAdvanced && _advancedPages.contains(widget.selected);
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
      if (track is! RenderBox || row is! RenderBox || !row.hasSize) return;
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
    final expanded = widget.expanded;
    final onToggle = widget.onToggle;
    final highlight = _highlightExpanded == expanded ? _highlight : null;
    _measureAfterLayout();
    Widget destination(
      DesktopPage page, {
      double indent = 0,
      double height = 35,
    }) => Padding(
      padding: EdgeInsetsDirectional.only(start: indent, bottom: 5),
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
          height: height,
          showLabel: expanded,
          selected: page == _destination,
          paintSelection: highlight == null,
          onPressed: () => widget.onSelect(page),
        ),
      ),
    );
    return Material(
      color: t.sidebar,
      child: SizedBox(
        width: expanded
            ? (onToggle == null ? _drawerWidth : _sidebarWidth)
            : _railWidth,
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border(right: BorderSide(color: t.sidebarDivider)),
          ),
          child: Column(
            children: [
              Padding(
                padding: EdgeInsets.only(bottom: expanded ? 0 : 16),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Image.asset(
                      'assets/ackwrap.png',
                      width: 36,
                      height: 36,
                      cacheWidth: (36 * MediaQuery.devicePixelRatioOf(context))
                          .round(),
                      cacheHeight: (36 * MediaQuery.devicePixelRatioOf(context))
                          .round(),
                      excludeFromSemantics: true,
                    ),
                    if (expanded) ...[
                      const SizedBox(width: 12),
                      Flexible(
                        child: Text(
                          'AckWrap',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleLarge?.copyWith(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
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
                                for (final page in _sidebarPages)
                                  destination(page),
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 5),
                                  child: SizeChangedLayoutNotifier(
                                    key: _advanced,
                                    child: AckwrapNavigationItem(
                                      key: const ValueKey(
                                        'desktop-nav-advanced',
                                      ),
                                      label: strings.advancedTools,
                                      icon: Icons.build_outlined,
                                      height: 35,
                                      showLabel: expanded,
                                      disclosureExpanded: _showAdvanced,
                                      selected: _selectAdvanced,
                                      paintSelection: highlight == null,
                                      onPressed: widget.onToggleAdvanced,
                                    ),
                                  ),
                                ),
                                if (_showAdvanced)
                                  for (final page in _advancedPages)
                                    destination(page, indent: 10, height: 32),
                              ],
                            ),
                          ),
                          if (highlight != null && expanded)
                            _rabbitPeek(context),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              if (expanded && MediaQuery.sizeOf(context).height >= 630)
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
