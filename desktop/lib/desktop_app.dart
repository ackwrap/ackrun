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

class AckwrapDesktopApp extends StatefulWidget {
  const AckwrapDesktopApp({
    super.key,
    required this.initialEndpoint,
    this.initialToken,
    this.apiFactory,
  });

  final String initialEndpoint;
  final String? initialToken;
  final DesktopApi Function(Uri baseUri, String? token)? apiFactory;

  @override
  State<AckwrapDesktopApp> createState() => _AckwrapDesktopAppState();
}

class _AckwrapDesktopAppState extends State<AckwrapDesktopApp> {
  late final DesktopSession _session;
  ThemeMode _mode = ThemeMode.system;

  @override
  void initState() {
    super.initState();
    _session = DesktopSession(
      widget.apiFactory ??
          (baseUri, token) => AckwrapApi(baseUri: baseUri, token: token),
    )..connectInitial(widget.initialEndpoint, widget.initialToken);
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
    theme: desktopTheme(Brightness.light),
    darkTheme: desktopTheme(Brightness.dark),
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

const _destinations = [
  (
    label: '概览',
    subtitle: '核心状态、实时流量和当前策略',
    icon: Icons.space_dashboard_outlined,
    selectedIcon: Icons.space_dashboard_rounded,
  ),
  (
    label: '策略组',
    subtitle: '查看运行中的代理组，切换手动选择的成员',
    icon: Icons.alt_route_rounded,
    selectedIcon: Icons.alt_route_rounded,
  ),
  (
    label: '订阅与节点',
    subtitle: '管理订阅、导入节点和检查连接延迟',
    icon: Icons.inventory_2_outlined,
    selectedIcon: Icons.inventory_2_rounded,
  ),
  (
    label: '配置',
    subtitle: '选择候选配置、生成、备份和重载',
    icon: Icons.description_outlined,
    selectedIcon: Icons.description_rounded,
  ),
  (
    label: '日志',
    subtitle: '查看核心和应用诊断',
    icon: Icons.receipt_long_outlined,
    selectedIcon: Icons.receipt_long_rounded,
  ),
];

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
    DesktopPage.groups => ProxyGroupsPage(session: session),
    DesktopPage.sources => switch (session.libraryApi) {
      final api? => SourcesPage(
        key: ValueKey(session.connectionIdentity),
        api: api,
        refreshRevision: _refreshRevision,
      ),
      null => const PagePlaceholder(
        message: '连接支持订阅管理的本机 Ackwrap 服务后可使用。',
        icon: Icons.inventory_2_outlined,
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
        icon: Icons.description_outlined,
      ),
    },
    DesktopPage.logs => LogsPage(session: session),
  };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) => LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 665;
        final roomy = constraints.maxWidth >= 950;
        final theme = Theme.of(context);
        final colors = theme.colorScheme;
        final destination = _destinations[session.page.index];
        void navigate(int index) => session.goTo(DesktopPage.values[index]);
        final main = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(roomy ? 26 : 18, 14, 16, 12),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          destination.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        if (wide)
                          Text(
                            destination.subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                  ),
                  _HeaderAction(
                    label: theme.brightness == Brightness.dark
                        ? '切换浅色界面'
                        : '切换深色界面',
                    icon: theme.brightness == Brightness.dark
                        ? Icons.light_mode_outlined
                        : Icons.dark_mode_outlined,
                    onPressed: () => widget.changeTheme(theme.brightness),
                  ),
                  const SizedBox(width: 5),
                  _HeaderAction(
                    label: '刷新当前页',
                    icon: Icons.refresh_rounded,
                    onPressed: session.endpoint == null ? null : _refresh,
                  ),
                  const SizedBox(width: 5),
                  _HeaderAction(
                    label: '连接设置',
                    icon: Icons.settings_ethernet_rounded,
                    onPressed: _editConnection,
                  ),
                ],
              ),
            ),
            Expanded(child: _page()),
            if (session.lastOperation case final operation?)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 7),
                child: InlineNotice(
                  message: operation.message,
                  isError: !operation.succeeded,
                  onDismiss: session.clearOperation,
                ),
              ),
            _ConnectionBar(session: session, onSettings: _editConnection),
          ],
        );
        return Scaffold(
          body: SafeArea(
            child: wide
                ? Row(
                    children: [
                      _WorkspaceSidebar(
                        selected: session.page.index,
                        onSelect: navigate,
                        expanded: roomy,
                      ),
                      Expanded(child: main),
                    ],
                  )
                : main,
          ),
          bottomNavigationBar: wide
              ? null
              : NavigationBar(
                  height: 56,
                  selectedIndex: session.page.index,
                  onDestinationSelected: navigate,
                  destinations: [
                    for (final item in _destinations)
                      NavigationDestination(
                        icon: Icon(item.icon, size: 21),
                        selectedIcon: Icon(item.selectedIcon, size: 21),
                        label: item.label == '订阅与节点' ? '订阅' : item.label,
                      ),
                  ],
                ),
        );
      },
    ),
  );
}

class _HeaderAction extends StatelessWidget {
  const _HeaderAction({
    required this.label,
    required this.icon,
    required this.onPressed,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return IconButton(
      tooltip: label,
      style: IconButton.styleFrom(
        minimumSize: const Size(38, 38),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        backgroundColor: colors.surface,
        side: BorderSide(color: colors.outlineVariant),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
      ),
      onPressed: onPressed,
      icon: Icon(icon, size: 19),
    );
  }
}

class _WorkspaceSidebar extends StatelessWidget {
  const _WorkspaceSidebar({
    required this.selected,
    required this.onSelect,
    required this.expanded,
  });

  final int selected;
  final ValueChanged<int> onSelect;
  final bool expanded;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: expanded ? 202 : 80,
    child: Material(
      color: desktopNav,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(expanded ? 18 : 0, 24, 0, 19),
            child: Row(
              mainAxisAlignment: expanded
                  ? MainAxisAlignment.start
                  : MainAxisAlignment.center,
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      colors: [Color(0xff719bff), Color(0xff436beb)],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(
                    Icons.hub_outlined,
                    color: Colors.white,
                    size: 24,
                  ),
                ),
                if (expanded) ...[
                  const SizedBox(width: 11),
                  const Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Ackwrap',
                        style: TextStyle(
                          color: desktopNavText,
                          fontSize: 19,
                          fontWeight: FontWeight.w700,
                          height: 1.1,
                        ),
                      ),
                      Text(
                        'DESKTOP',
                        style: TextStyle(
                          color: desktopNavMuted,
                          fontSize: 9,
                          letterSpacing: 2.1,
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          Expanded(
            child: ListView(
              padding: EdgeInsets.symmetric(horizontal: expanded ? 12 : 8),
              children: [
                for (var i = 0; i < _destinations.length; i++) ...[
                  if (expanded && (i == 0 || i == 3))
                    Padding(
                      padding: EdgeInsets.fromLTRB(10, i == 0 ? 8 : 22, 0, 7),
                      child: Text(
                        i == 0 ? '连接' : '管理',
                        style: const TextStyle(
                          color: desktopNavMuted,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          letterSpacing: .5,
                        ),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 5),
                    child: _SidebarItem(
                      index: i,
                      selected: selected == i,
                      expanded: expanded,
                      onSelect: onSelect,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (expanded)
            Padding(
              padding: const EdgeInsets.all(15),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: const Color(0xff1b3040),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xff2b4456)),
                ),
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 11, vertical: 10),
                  child: Row(
                    children: [
                      Icon(
                        Icons.computer_rounded,
                        size: 17,
                        color: desktopMint,
                      ),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '本机工作区',
                          style: TextStyle(
                            color: desktopNavText,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      Text(
                        'WIN',
                        style: TextStyle(color: desktopNavMuted, fontSize: 10),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    ),
  );
}

class _SidebarItem extends StatelessWidget {
  const _SidebarItem({
    required this.index,
    required this.selected,
    required this.expanded,
    required this.onSelect,
  });

  final int index;
  final bool selected;
  final bool expanded;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final item = _destinations[index];
    const radius = BorderRadius.all(Radius.circular(10));
    final foreground = selected ? desktopNavText : desktopNavMuted;
    return Semantics(
      selected: selected,
      button: true,
      child: Tooltip(
        message: expanded ? '' : item.label,
        child: Material(
          color: selected ? const Color(0xff254053) : Colors.transparent,
          borderRadius: radius,
          child: InkWell(
            onTap: () => onSelect(index),
            borderRadius: radius,
            hoverColor: const Color(0x22c2d5ef),
            focusColor: const Color(0x33c2d5ef),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: expanded ? 10 : 2,
                vertical: expanded ? 11 : 7,
              ),
              child: Flex(
                direction: expanded ? Axis.horizontal : Axis.vertical,
                children: [
                  Icon(
                    selected ? item.selectedIcon : item.icon,
                    size: 19,
                    color: selected ? desktopMint : foreground,
                  ),
                  SizedBox(width: expanded ? 11 : 0, height: expanded ? 0 : 3),
                  Text(
                    expanded || item.label != '订阅与节点' ? item.label : '订阅',
                    style: TextStyle(
                      color: foreground,
                      fontSize: expanded ? 13 : 10,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ConnectionBar extends StatelessWidget {
  const _ConnectionBar({required this.session, required this.onSettings});

  final DesktopSession session;
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final (label, color) = switch (session.status) {
      ConnectionStatus.checking => ('正在连接', colors.primary),
      ConnectionStatus.online => ('本机服务已连接', const Color(0xff2aa382)),
      ConnectionStatus.offline => ('本机服务离线', colors.error),
    };
    final endpoint = session.endpoint;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (session.connectionError case final error?)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 7),
            child: InlineNotice(
              message: error,
              isError: true,
              actionLabel: '连接设置',
              onAction: onSettings,
            ),
          ),
        DecoratedBox(
          decoration: BoxDecoration(
            color: colors.surface,
            border: Border(top: BorderSide(color: colors.outlineVariant)),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 19, vertical: 7),
            child: Row(
              children: [
                Icon(Icons.circle, size: 8, color: color),
                const SizedBox(width: 7),
                Text(label, style: theme.textTheme.labelSmall),
                if (endpoint != null) ...[
                  const SizedBox(width: 11),
                  Expanded(
                    child: Text(
                      describeEndpoint(endpoint),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                      overflow: TextOverflow.ellipsis,
                      maxLines: 1,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}
