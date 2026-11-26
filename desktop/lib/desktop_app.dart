import 'package:flutter/material.dart';

import 'ackwrap_api.dart';
import 'ui/configuration_page.dart';
import 'ui/connection_dialog.dart';
import 'ui/desktop_session.dart';
import 'ui/desktop_theme.dart';
import 'ui/logs_page.dart';
import 'ui/overview_page.dart';
import 'ui/proxy_groups_page.dart';
import 'ui/shared.dart';
import 'ui/sources_page.dart';
import 'ui/window_title_bar.dart';

class AckwrapDesktopApp extends StatefulWidget {
  const AckwrapDesktopApp({
    super.key,
    required this.initialEndpoint,
    this.initialToken,
    this.apiFactory,
    this.requestCustomCaption = false,
  });

  final String initialEndpoint;
  final String? initialToken;
  final DesktopApiFactory? apiFactory;
  final bool requestCustomCaption;

  @override
  State<AckwrapDesktopApp> createState() => _AckwrapDesktopAppState();
}

class _AckwrapDesktopAppState extends State<AckwrapDesktopApp> {
  late final DesktopSession _session;
  late final _lightTheme = desktopTheme(Brightness.light);
  late final _darkTheme = desktopTheme(Brightness.dark);
  ThemeMode _mode = ThemeMode.system;
  bool _customCaption = false;

  @override
  void initState() {
    super.initState();
    _session = DesktopSession(
      widget.apiFactory ??
          (baseUri, token) => AckwrapApi(baseUri: baseUri, token: token),
    )..connectInitial(widget.initialEndpoint, widget.initialToken);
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
    builder: _customCaption
        ? (context, child) => WindowsFramedContent(child: child!)
        : null,
    home: _DesktopWorkspace(
      session: _session,
      changeTheme: (brightness) => setState(() {
        _mode = brightness == Brightness.dark
            ? ThemeMode.light
            : ThemeMode.dark;
      }),
    ),
  );
}

extension _Destination on DesktopPage {
  String get label => switch (this) {
    DesktopPage.overview => '控制面板',
    DesktopPage.groups => '策略组',
    DesktopPage.sources => '订阅与节点',
    DesktopPage.configuration => '配置',
    DesktopPage.logs => '日志',
  };

  IconData get icon => switch (this) {
    DesktopPage.overview => Icons.dashboard_outlined,
    DesktopPage.groups => Icons.layers_outlined,
    DesktopPage.sources => Icons.hub_outlined,
    DesktopPage.configuration => Icons.description_outlined,
    DesktopPage.logs => Icons.monitor_heart_outlined,
  };
}

class _DesktopWorkspace extends StatefulWidget {
  const _DesktopWorkspace({required this.session, required this.changeTheme});

  final DesktopSession session;
  final ValueChanged<Brightness> changeTheme;

  @override
  State<_DesktopWorkspace> createState() => _DesktopWorkspaceState();
}

class _DesktopWorkspaceState extends State<_DesktopWorkspace> {
  DesktopSession get session => widget.session;
  int _refreshRevision = 0;
  bool? _railExpanded;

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
    DesktopPage.overview => OverviewPage(session: session),
    DesktopPage.groups => ProxyGroupsPage(
      key: ValueKey(session.connectionIdentity),
      session: session,
    ),
    DesktopPage.sources => switch (session.libraryApi) {
      final api? => SourcesPage(
        key: ValueKey(session.connectionIdentity),
        api: api,
        refreshRevision: _refreshRevision,
      ),
      null => const PagePlaceholder(
        message: '连接支持订阅管理的本机 Ackwrap 服务后可使用。',
        icon: Icons.article_outlined,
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
      null => const PagePlaceholder(
        message: '连接支持配置管理的本机 Ackwrap 服务后可使用。',
        icon: Icons.tune_rounded,
      ),
    },
    DesktopPage.logs => LogsPage(session: session),
  };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) => LayoutBuilder(
      builder: (context, constraints) {
        final hasRail = constraints.maxWidth >= 650;
        final expanded = _railExpanded ?? constraints.maxWidth >= 960;
        final page = session.page;
        final inConfiguration = page == DesktopPage.configuration;
        return Scaffold(
          body: SafeArea(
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
                      _WorkspaceHeader(
                        page: page,
                        refresh: session.endpoint == null ? null : _refresh,
                        changeTheme: widget.changeTheme,
                        configureConnection: inConfiguration
                            ? _editConnection
                            : null,
                      ),
                      if (session.connectionError case final error?)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
                          child: InlineNotice(
                            message: error,
                            isError: true,
                            actionLabel: inConfiguration ? null : '连接设置',
                            onAction: inConfiguration ? null : _editConnection,
                          ),
                        ),
                      Expanded(child: _page()),
                      if (session.lastOperation case final operation?)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
                          child: InlineNotice(
                            message: operation.message,
                            isError: !operation.succeeded,
                            onDismiss: session.clearOperation,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          bottomNavigationBar: hasRail
              ? null
              : NavigationBar(
                  height: 60,
                  selectedIndex: page.index,
                  onDestinationSelected: (index) =>
                      session.goTo(DesktopPage.values[index]),
                  destinations: [
                    for (final page in DesktopPage.values)
                      NavigationDestination(
                        icon: Icon(page.icon, size: 21),
                        label: page == DesktopPage.sources ? '订阅' : page.label,
                      ),
                  ],
                ),
        );
      },
    ),
  );
}

class _WorkspaceHeader extends StatelessWidget {
  const _WorkspaceHeader({
    required this.page,
    required this.refresh,
    required this.changeTheme,
    required this.configureConnection,
  });

  final DesktopPage page;
  final VoidCallback? refresh;
  final ValueChanged<Brightness> changeTheme;
  final VoidCallback? configureConnection;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 9, 18, 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              page.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w700,
                letterSpacing: -.35,
              ),
            ),
          ),
          IconButton(
            tooltip: dark ? '切换浅色界面' : '切换深色界面',
            icon: Icon(
              dark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
            ),
            onPressed: () => changeTheme(theme.brightness),
          ),
          if (page == DesktopPage.overview)
            Tooltip(
              message: '刷新当前页',
              child: OutlinedButton.icon(
                icon: const Icon(Icons.refresh_rounded, size: 16),
                label: const Text('刷新'),
                onPressed: refresh,
              ),
            )
          else
            IconButton(
              tooltip: '刷新当前页',
              icon: const Icon(Icons.refresh_rounded),
              onPressed: refresh,
            ),
          if (configureConnection case final openSettings?) ...[
            const SizedBox(width: 4),
            TextButton.icon(
              icon: const Icon(Icons.settings_ethernet_rounded, size: 18),
              label: const Text('连接设置'),
              onPressed: openSettings,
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
    required this.onToggle,
  });

  final DesktopPage selected;
  final bool expanded;
  final ValueChanged<DesktopPage> onSelect;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Material(
      color: colors.surfaceContainerLow,
      child: SizedBox(
        width: expanded ? 194 : 62,
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border(right: BorderSide(color: colors.outlineVariant)),
          ),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(13, 9, 13, 12),
                child: Row(
                  mainAxisAlignment: expanded
                      ? MainAxisAlignment.start
                      : MainAxisAlignment.center,
                  children: [
                    Image.asset(
                      'assets/ackwrap.png',
                      width: 30,
                      height: 30,
                      excludeFromSemantics: true,
                    ),
                    if (expanded) ...[
                      const SizedBox(width: 9),
                      Flexible(
                        child: Text(
                          'AckWrap',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(9, 10, 9, 0),
                  children: [
                    for (final page in DesktopPage.values)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: _RailItem(
                          page: page,
                          expanded: expanded,
                          selected: page == selected,
                          onTap: () => onSelect(page),
                        ),
                      ),
                  ],
                ),
              ),
              IconButton(
                tooltip: expanded ? '收起侧栏' : '展开侧栏',
                icon: Icon(
                  expanded
                      ? Icons.chevron_left_rounded
                      : Icons.chevron_right_rounded,
                  size: 20,
                ),
                onPressed: onToggle,
              ),
              const SizedBox(height: 5),
            ],
          ),
        ),
      ),
    );
  }
}

class _RailItem extends StatelessWidget {
  const _RailItem({
    required this.page,
    required this.expanded,
    required this.selected,
    required this.onTap,
  });

  final DesktopPage page;
  final bool expanded;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    const corners = BorderRadius.all(Radius.circular(10));
    return Semantics(
      label: expanded ? null : page.label,
      selected: selected,
      button: true,
      child: Tooltip(
        message: page.label,
        excludeFromSemantics: true,
        child: Material(
          color: selected ? colors.primaryContainer : Colors.transparent,
          borderRadius: corners,
          child: InkWell(
            key: ValueKey('desktop-nav-${page.name}'),
            borderRadius: corners,
            onTap: onTap,
            child: Stack(
              alignment: Alignment.centerLeft,
              children: [
                ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 42),
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: expanded ? 14 : 0,
                      vertical: 8,
                    ),
                    child: Row(
                      mainAxisAlignment: expanded
                          ? MainAxisAlignment.start
                          : MainAxisAlignment.center,
                      children: [
                        Icon(
                          page.icon,
                          color: selected
                              ? colors.onSurface
                              : colors.onSurfaceVariant,
                          size: 21,
                        ),
                        if (expanded) ...[
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              page.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: selected
                                    ? FontWeight.w600
                                    : FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                if (selected)
                  Container(
                    width: 3,
                    height: 16,
                    decoration: BoxDecoration(
                      color: colors.primary,
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
