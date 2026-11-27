import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';

import 'ackwrap_api.dart';
import 'dashboard_probe_api.dart';
import 'desktop_settings_api.dart';
import 'dns_api.dart';
import 'library_options_api.dart';
import 'routing_api.dart';
import 'workspace_request.dart';
import 'ui/configuration_page.dart';
import 'ui/connection_dialog.dart';
import 'ui/desktop_session.dart';
import 'ui/dns_page.dart';
import 'ui/logs_page.dart';
import 'ui/overview_page.dart';
import 'ui/proxy_groups_page.dart';
import 'ui/routing_page.dart';
import 'ui/settings_page.dart';
import 'ui/sources_page.dart';
import 'ui/window_title_bar.dart';
import 'ui/workspace_runtime_bar.dart';

const _sidebarWidth = 224.0;
const _railWidth = 64.0;
const _drawerWidth = 256.0;

class AckwrapDesktopApp extends StatefulWidget {
  const AckwrapDesktopApp({
    super.key,
    required this.initialEndpoint,
    this.initialToken,
    this.apiFactory,
    this.probe,
    this.requestCustomCaption = false,
  });

  final String initialEndpoint;
  final String? initialToken;
  final DesktopApiFactory? apiFactory;
  final DashboardProbe? probe;
  final bool requestCustomCaption;

  @override
  State<AckwrapDesktopApp> createState() => _AckwrapDesktopAppState();
}

class _AckwrapDesktopAppState extends State<AckwrapDesktopApp> {
  late final DesktopSession _session;
  late final _lightTheme = ackwrapTheme(Brightness.light);
  late final _darkTheme = ackwrapTheme(Brightness.dark);
  final _toastHost = GlobalKey<AckwrapToastHostState>();
  Object? _toastOwner;
  ThemeMode _mode = ThemeMode.system;
  bool _customCaption = false;

  @override
  void initState() {
    super.initState();
    _session = DesktopSession(
      widget.apiFactory ??
          (baseUri, token) => AckwrapApi(baseUri: baseUri, token: token),
      onOperation: (result) => _toastHost.currentState?.show(
        result.message,
        kind: result.succeeded
            ? AckwrapToastKind.success
            : AckwrapToastKind.error,
      ),
    )..connectInitial(widget.initialEndpoint, widget.initialToken);
    _toastOwner = _session.connectionIdentity;
    _session.addListener(_clearStaleToasts);
    if (widget.requestCustomCaption) {
      // The runner's platform handler is registered by the first frame.
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        final enabled = await enableCustomWindowsCaption();
        if (mounted && enabled) {
          setState(() => _customCaption = true);
        }
      });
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
    _session.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Ackwrap',
    debugShowCheckedModeBanner: false,
    themeMode: _mode,
    theme: _lightTheme,
    darkTheme: _darkTheme,
    builder: (context, child) => AckwrapToastHost(
      key: _toastHost,
      topOffset: 80 + (_customCaption ? windowsCaptionHeight : 0),
      child: _customCaption ? WindowsFramedContent(child: child!) : child!,
    ),
    home: _DesktopWorkspace(
      session: _session,
      probe: widget.probe,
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
];

extension _Destination on DesktopPage {
  String get label => switch (this) {
    DesktopPage.overview => '控制面板',
    DesktopPage.groups => '策略组',
    DesktopPage.subscriptions => '订阅管理',
    DesktopPage.nodes => '节点管理',
    DesktopPage.routing => '规则管理',
    DesktopPage.dns => 'DNS 管理',
    DesktopPage.configuration => '配置生成',
    DesktopPage.logs => '日志',
    DesktopPage.settings => '设置',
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
  };
}

class _DesktopWorkspace extends StatefulWidget {
  const _DesktopWorkspace({
    required this.session,
    required this.changeTheme,
    this.probe,
  });

  final DesktopSession session;
  final DashboardProbe? probe;
  final ValueChanged<Brightness> changeTheme;

  @override
  State<_DesktopWorkspace> createState() => _DesktopWorkspaceState();
}

class _DesktopWorkspaceState extends State<_DesktopWorkspace> {
  DesktopSession get session => widget.session;
  int _refreshRevision = 0;
  bool? _railExpanded;
  WorkspaceRequest? _workspaceRequest;
  RoutingApi? _routing;
  DnsApi? _dns;
  LibraryOptionsApi? _libraryOptions;
  DesktopSettingsApi? _settings;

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
  }

  Future<void> _editConnection() async {
    final result = await showDialog<ConnectionSettings>(
      context: context,
      builder: (context) => ConnectionDialog(endpoint: session.endpoint),
    );
    if (mounted && result != null) {
      session.connect(result.endpoint, result.token);
    }
  }

  void _refresh() {
    setState(() => _refreshRevision++);
    session.refresh();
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
      null => const AckwrapEmptyState(
        message: '连接本机服务后可管理订阅与节点。',
        icon: Icons.hub_outlined,
      ),
    },
    DesktopPage.routing => switch (_routing) {
      final api? => RoutingPage(
        key: ValueKey(session.connectionIdentity),
        api: api,
        refreshRevision: _refreshRevision,
        realtimeEvents: session.workspaceUpdates,
        onOpenConfiguration: () => session.goTo(DesktopPage.configuration),
      ),
      null => const AckwrapEmptyState(
        message: '连接本机服务后可管理路由规则。',
        icon: Icons.rule_rounded,
      ),
    },
    DesktopPage.dns => switch (_dns) {
      final api? => DnsPage(
        key: ValueKey(session.connectionIdentity),
        api: api,
        refreshRevision: _refreshRevision,
      ),
      null => const AckwrapEmptyState(
        message: '连接本机服务后可管理 DNS。',
        icon: Icons.dns_outlined,
      ),
    },
    DesktopPage.configuration => switch (session.configApi) {
      final api? => ConfigurationPage(
        key: ValueKey(session.connectionIdentity),
        api: api,
        coreStopped: session.coreStopped,
        canReload: session.canRunCoreAction(CoreAction.reload),
        onReload: () => session.runCoreAction(CoreAction.reload),
        onChanged: session.refresh,
        refreshRevision: _refreshRevision,
      ),
      null => const AckwrapEmptyState(
        message: '连接支持配置管理的本机 Ackwrap 服务后可使用。',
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
      networkEvents: session.workspaceUpdates,
      networkCoreOperationPending: session.pendingAction != null,
      bypassCoreStopped: session.coreStopped,
      onOpenOverview: () => session.goTo(DesktopPage.overview),
      onOpenRules: () => session.goTo(DesktopPage.routing),
    ),
  };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) => LayoutBuilder(
      builder: (context, constraints) {
        _bindWorkspace();
        final page = session.page;
        final isLibrary =
            page == DesktopPage.subscriptions || page == DesktopPage.nodes;
        final isWebLayout =
            isLibrary ||
            page == DesktopPage.routing ||
            page == DesktopPage.dns ||
            page == DesktopPage.configuration ||
            page == DesktopPage.logs ||
            page == DesktopPage.settings;
        final hasRail = constraints.maxWidth >= (isWebLayout ? 1024 : 650);
        final expanded = _railExpanded ?? constraints.maxWidth >= 1024;
        final inSettings = page == DesktopPage.settings;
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
                      onSelect: session.goTo,
                      onToggle: () => setState(() => _railExpanded = !expanded),
                    ),
                  Expanded(
                    key: const ValueKey('workspace-body'),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (page == DesktopPage.overview ||
                            (isLibrary && session.libraryApi != null) ||
                            (page == DesktopPage.routing && _routing != null) ||
                            (page == DesktopPage.dns && _dns != null) ||
                            (page == DesktopPage.configuration &&
                                session.configApi != null) ||
                            page == DesktopPage.logs ||
                            inSettings)
                          WorkspaceRuntimeBar(
                            session: session,
                            changeTheme: widget.changeTheme,
                            refreshOverview:
                                page == DesktopPage.overview &&
                                    session.endpoint != null &&
                                    session.pendingAction == null
                                ? session.refresh
                                : null,
                            openNavigation: hasRail
                                ? null
                                : () => Scaffold.of(context).openDrawer(),
                          )
                        else
                          _WorkspaceHeader(
                            refresh: session.endpoint == null ? null : _refresh,
                            changeTheme: widget.changeTheme,
                            openNavigation: hasRail
                                ? null
                                : () => Scaffold.of(context).openDrawer(),
                            goBack: page == DesktopPage.groups
                                ? () => session.goTo(DesktopPage.overview)
                                : null,
                          ),
                        if (session.connectionError case final error?)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
                            child: AckwrapNotice(
                              message: error,
                              isError: true,
                              actionLabel: inSettings ? null : '连接设置',
                              onAction: inSettings ? null : _editConnection,
                            ),
                          ),
                        Expanded(child: _page()),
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

class _WorkspaceHeader extends StatelessWidget {
  const _WorkspaceHeader({
    required this.refresh,
    required this.changeTheme,
    this.openNavigation,
    this.goBack,
  });

  final VoidCallback? refresh;
  final ValueChanged<Brightness> changeTheme;
  final VoidCallback? openNavigation;
  final VoidCallback? goBack;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final wide = MediaQuery.sizeOf(context).width >= 650;
    final inset = wide ? 28.0 : 16.0;
    final themeLabel = dark ? '切换浅色界面' : '切换深色界面';
    final themeIcon = dark
        ? Icons.light_mode_outlined
        : Icons.dark_mode_outlined;
    final style = ackwrapButtonStyle(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(inset, 10, inset, 8),
      child: Row(
        spacing: wide ? 8 : 4,
        children: [
          if (openNavigation case final open?)
            IconButton(
              tooltip: '展开导航',
              icon: const Icon(Icons.menu_rounded, size: 20),
              onPressed: open,
            ),
          if (goBack case final back?)
            IconButton(
              tooltip: '返回控制面板',
              icon: const Icon(Icons.arrow_back_rounded, size: 20),
              onPressed: back,
            ),
          const Spacer(),
          if (wide) ...[
            Tooltip(
              message: themeLabel,
              child: OutlinedButton.icon(
                style: style,
                icon: Icon(themeIcon, size: 14),
                label: Text(dark ? '白天' : '夜晚'),
                onPressed: () => changeTheme(theme.brightness),
              ),
            ),
            Tooltip(
              message: '刷新当前页',
              child: OutlinedButton.icon(
                style: style,
                icon: const Icon(Icons.refresh_rounded, size: 14),
                label: const Text('刷新'),
                onPressed: refresh,
              ),
            ),
          ] else ...[
            IconButton(
              tooltip: themeLabel,
              icon: Icon(themeIcon, size: 18),
              onPressed: () => changeTheme(theme.brightness),
            ),
            IconButton(
              tooltip: '刷新当前页',
              icon: const Icon(Icons.refresh_rounded, size: 18),
              onPressed: refresh,
            ),
          ],
        ],
      ),
    );
  }
}

class _WorkspaceRail extends StatelessWidget {
  const _WorkspaceRail({
    required this.selected,
    required this.expanded,
    required this.onSelect,
    this.onToggle,
  });

  final DesktopPage selected;
  final bool expanded;
  final ValueChanged<DesktopPage> onSelect;
  final VoidCallback? onToggle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final t = AckwrapTokens.of(context);
    final illustrated = !t.dark && selected == DesktopPage.overview;
    return Material(
      color: t.sidebar,
      child: SizedBox(
        width: expanded
            ? (onToggle == null
                  ? _drawerWidth
                  : illustrated
                  ? 174
                  : _sidebarWidth)
            : _railWidth,
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border(right: BorderSide(color: t.sidebarDivider)),
          ),
          child: Column(
            children: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: illustrated ? 52 : 61,
                    ),
                    child: Padding(
                      padding: EdgeInsets.only(bottom: illustrated ? 16 : 0),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Image.asset(
                            'assets/ackwrap.png',
                            width: 36,
                            height: 36,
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
                  ),
                  if (illustrated && expanded)
                    const PositionedDirectional(
                      end: 10,
                      bottom: -15,
                      child: AckwrapCreamSticker(
                        CreamSticker.rabbit,
                        width: 39,
                      ),
                    ),
                ],
              ),
              if (!illustrated) const Divider(height: 1),
              Expanded(
                child: ListView(
                  padding: illustrated
                      ? const EdgeInsets.fromLTRB(9, 4, 9, 0)
                      : const EdgeInsets.fromLTRB(12, 24, 12, 0),
                  children: [
                    for (final page in _sidebarPages)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 5),
                        child: AckwrapNavigationItem(
                          key: ValueKey('desktop-nav-${page.name}'),
                          label: page.label,
                          icon: page.icon,
                          height: illustrated ? 35 : 44,
                          showLabel: expanded,
                          selected:
                              page == selected ||
                              (page == DesktopPage.overview &&
                                  selected == DesktopPage.groups),
                          onPressed: () => onSelect(page),
                        ),
                      ),
                  ],
                ),
              ),
              if (illustrated &&
                  expanded &&
                  MediaQuery.sizeOf(context).height >= 630)
                const AckwrapCreamSticker(CreamSticker.sidebarSky, width: 140),
              if (onToggle != null)
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: IconButton(
                    tooltip: expanded ? '收起侧栏' : '展开侧栏',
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
}
