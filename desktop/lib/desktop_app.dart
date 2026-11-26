import 'package:flutter/material.dart';

import 'ackwrap_api.dart';
import 'ui/connection_dialog.dart';
import 'ui/desktop_session.dart';
import 'ui/logs_page.dart';
import 'ui/overview_page.dart';
import 'ui/proxy_groups_page.dart';
import 'ui/shared.dart';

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
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Ackwrap',
      debugShowCheckedModeBanner: false,
      theme: _theme(Brightness.light),
      darkTheme: _theme(Brightness.dark),
      home: _DesktopWorkspace(session: _session),
    );
  }
}

ThemeData _theme(Brightness brightness) {
  final colors = ColorScheme.fromSeed(
    seedColor: const Color(0xff3368b2),
    brightness: brightness,
  );
  return ThemeData(
    useMaterial3: true,
    colorScheme: colors,
    scaffoldBackgroundColor: colors.surfaceContainerLowest,
    appBarTheme: AppBarTheme(
      backgroundColor: colors.surfaceContainerLowest,
      scrolledUnderElevation: 0,
    ),
  );
}

class _DesktopWorkspace extends StatelessWidget {
  const _DesktopWorkspace({required this.session});

  final DesktopSession session;

  static const _destinations = [
    (
      label: '概览',
      icon: Icons.dashboard_outlined,
      selectedIcon: Icons.dashboard,
    ),
    (
      label: '策略组',
      icon: Icons.alt_route_outlined,
      selectedIcon: Icons.alt_route,
    ),
    (
      label: '日志',
      icon: Icons.receipt_long_outlined,
      selectedIcon: Icons.receipt_long,
    ),
  ];

  Future<void> _editConnection(BuildContext context) async {
    final result = await showDialog<ConnectionSettings>(
      context: context,
      builder: (context) => ConnectionDialog(endpoint: session.endpoint),
    );
    if (context.mounted && result != null) {
      session.connect(result.endpoint, result.token);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) => LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= 640;
          final extended = constraints.maxWidth >= 900;
          final colors = Theme.of(context).colorScheme;
          final destination = _destinations[session.page.index];
          void navigate(int index) => session.goTo(DesktopPage.values[index]);
          final main = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AppBar(
                primary: false,
                automaticallyImplyLeading: false,
                title: Text(
                  wide ? destination.label : 'Ackwrap · ${destination.label}',
                  overflow: TextOverflow.ellipsis,
                ),
                actions: [
                  IconButton(
                    tooltip: '刷新当前页',
                    onPressed: session.endpoint == null
                        ? null
                        : session.refresh,
                    icon: const Icon(Icons.refresh),
                  ),
                  IconButton(
                    tooltip: '连接设置',
                    onPressed: () => _editConnection(context),
                    icon: const Icon(Icons.settings_ethernet),
                  ),
                  const SizedBox(width: 8),
                ],
              ),
              Expanded(
                child: switch (session.page) {
                  DesktopPage.overview => OverviewPage(session: session),
                  DesktopPage.groups => ProxyGroupsPage(session: session),
                  DesktopPage.logs => LogsPage(session: session),
                },
              ),
              if (session.lastOperation case final operation?)
                InlineNotice(
                  message: operation.message,
                  isError: !operation.succeeded,
                  onDismiss: session.clearOperation,
                ),
              _ConnectionBar(
                session: session,
                onSettings: () => _editConnection(context),
              ),
            ],
          );
          return Scaffold(
            body: SafeArea(
              child: wide
                  ? Row(
                      children: [
                        NavigationRail(
                          extended: extended,
                          labelType: extended
                              ? NavigationRailLabelType.none
                              : NavigationRailLabelType.all,
                          minExtendedWidth: 184,
                          scrollable: true,
                          backgroundColor: colors.surfaceContainer,
                          leading: _Brand(extended: extended),
                          selectedIndex: session.page.index,
                          onDestinationSelected: navigate,
                          destinations: [
                            for (final item in _destinations)
                              NavigationRailDestination(
                                icon: Icon(item.icon),
                                selectedIcon: Icon(item.selectedIcon),
                                label: Text(item.label),
                              ),
                          ],
                        ),
                        const VerticalDivider(width: 1),
                        Expanded(child: main),
                      ],
                    )
                  : main,
            ),
            bottomNavigationBar: wide
                ? null
                : NavigationBar(
                    height: 64,
                    selectedIndex: session.page.index,
                    onDestinationSelected: navigate,
                    destinations: [
                      for (final item in _destinations)
                        NavigationDestination(
                          icon: Icon(item.icon),
                          selectedIcon: Icon(item.selectedIcon),
                          label: item.label,
                        ),
                    ],
                  ),
          );
        },
      ),
    );
  }
}

class _Brand extends StatelessWidget {
  const _Brand({required this.extended});

  final bool extended;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 24),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              color: colors.primaryContainer,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Icon(Icons.hub_outlined, color: colors.onPrimaryContainer),
            ),
          ),
          if (extended) ...[
            const SizedBox(width: 10),
            Text(
              'Ackwrap',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ],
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
    final (label, icon) = switch (session.status) {
      ConnectionStatus.checking => ('正在连接', Icons.sync),
      ConnectionStatus.online => ('本机服务已连接', Icons.link),
      ConnectionStatus.offline => ('本机服务离线', Icons.link_off),
    };
    final failed = session.status == ConnectionStatus.offline;
    final endpoint = session.endpoint;
    return Material(
      color: colors.surfaceContainerLow,
      child: Column(
        children: [
          if (session.connectionError case final error?)
            InlineNotice(
              message: error,
              isError: true,
              actionLabel: '连接设置',
              onAction: onSettings,
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(
              children: [
                Icon(
                  icon,
                  size: 16,
                  color: failed ? colors.error : colors.primary,
                ),
                const SizedBox(width: 7),
                Text(label, style: theme.textTheme.labelMedium),
                if (endpoint != null) ...[
                  const SizedBox(width: 12),
                  Flexible(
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
        ],
      ),
    );
  }
}
