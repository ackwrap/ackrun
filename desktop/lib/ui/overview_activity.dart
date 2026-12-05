part of 'overview_page.dart';

enum _ActivityKind { live, recent }

enum _FlowColumn { source, target, outbound, download, upload }

class _ActivityPanel extends StatefulWidget {
  const _ActivityPanel({super.key, required this.session});

  final DesktopSession session;

  @override
  State<_ActivityPanel> createState() => _ActivityPanelState();
}

class _ActivityPanelState extends State<_ActivityPanel> {
  _ActivityKind _kind = _ActivityKind.live;
  bool _searching = false;
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final activity = session.activity;
    final running = session.runtime?.isRunning == true;
    final source = _kind == _ActivityKind.live
        ? activity?.flows ?? const <DesktopFlow>[]
        : session.recentFlows;
    final term = _query.trim().toLowerCase();
    final rows = source
        .where(
          (row) =>
              term.isEmpty ||
              [
                row.source,
                row.target,
                row.outbound,
              ].any((value) => value.toLowerCase().contains(term)),
        )
        .toList(growable: false);
    final tabs = [
      (
        _ActivityKind.live,
        strings.connectInRealTime,
        activity?.activeCount.toString() ?? '—',
      ),
      (
        _ActivityKind.recent,
        strings.latestRequest,
        '${session.recentFlows.length}',
      ),
    ];
    final buttons = [
      for (final (kind, label, count) in tabs)
        _activityTab(context, kind, label, count),
    ];
    return Padding(
      padding: const EdgeInsets.all(13),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          Row(
            children: [
              Expanded(child: Wrap(spacing: 4, children: buttons)),
              IconButton(
                tooltip: _searching
                    ? strings.closeSearch
                    : strings.searchConnections,
                icon: Icon(
                  _searching ? Icons.close_rounded : Icons.search_rounded,
                  size: 17,
                ),
                style: _panelIconStyle,
                onPressed: () => setState(() {
                  _searching = !_searching;
                  if (!_searching) _query = '';
                }),
              ),
            ],
          ),
          if (_searching)
            TextField(
              autofocus: true,
              onChanged: (value) => setState(() => _query = value),
              decoration: InputDecoration(
                hintText: strings.searchBySourceTargetOrExport,
              ),
            ),
          DesktopMotionCue(
            trigger: (
              _kind,
              running,
              session.activityUnavailable,
              Object.hashAll(rows.map((row) => row.id)),
            ),
            builder: DesktopMotion.fade,
            child: rows.isEmpty
                ? _OverviewEmpty(
                    icon: Icons.swap_horiz_rounded,
                    sticker: CreamSticker.fish,
                    swimming: session.coreStopped,
                    message: !running
                        ? strings.showConnectionsAfterStartingCore
                        : session.activityUnavailable
                        ? strings.connectionNotAvailableRefresh
                        : source.isNotEmpty
                        ? strings.noConnectionMatching
                        : activity == null
                        ? strings.waitingToReadConnections
                        : _kind == _ActivityKind.live
                        ? strings.noActiveConnectionForMoment
                        : strings.noRecentConnection,
                  )
                : LayoutBuilder(
                    builder: (context, constraints) {
                      final compact =
                          constraints.maxWidth <
                          MediaQuery.textScalerOf(context).scale(445);
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _FlowRow(compact: compact),
                          const Divider(height: 1),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxHeight: 188),
                            child: ListView.separated(
                              primary: false,
                              shrinkWrap: true,
                              itemCount: rows.length,
                              padding: EdgeInsets.zero,
                              separatorBuilder: (_, _) =>
                                  const Divider(height: 1),
                              itemBuilder: (_, index) =>
                                  _FlowRow(compact: compact, flow: rows[index]),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
          ),
          if (_kind == _ActivityKind.recent)
            Text(
              strings.onlyMostRecentConnectionsObservedOn(
                DashboardConnections.flowLimit.toString(),
              ),
              style: theme.textTheme.bodySmall?.copyWith(color: colors.outline),
            ),
        ],
      ),
    );
  }

  Widget _activityTab(
    BuildContext context,
    _ActivityKind kind,
    String label,
    String count,
  ) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context);
    final selected = _kind == kind;
    final style = ackwrapButtonStyle(
      context,
      variant: AckwrapButtonVariant.ghost,
    );
    return Semantics(
      selected: selected,
      child: TextButton(
        style: style.copyWith(
          shape: WidgetStatePropertyAll(const StadiumBorder()),
          minimumSize: WidgetStatePropertyAll(Size(0, t.controlHeight(26))),
          padding: const WidgetStatePropertyAll(
            EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          ),
          foregroundColor: WidgetStatePropertyAll(
            selected ? t.text : t.secondary,
          ),
          backgroundColor: WidgetStatePropertyAll(
            selected ? t.amberSoft : t.inset,
          ),
          textStyle: WidgetStatePropertyAll(theme.textTheme.labelMedium),
        ),
        onPressed: () => setState(() => _kind = kind),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: 6,
          children: [
            Flexible(
              child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
            Container(
              constraints: const BoxConstraints(minWidth: 18),
              padding: const EdgeInsets.symmetric(horizontal: 4),
              decoration: BoxDecoration(
                color: selected && !t.dark
                    ? const Color(0xfff0bd59)
                    : t.amberSoft,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                count,
                textAlign: TextAlign.center,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: t.accentHover,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _OverviewEmpty extends StatelessWidget {
  const _OverviewEmpty({
    required this.message,
    required this.icon,
    this.sticker,
    this.swimming = false,
  });

  final String message;
  final IconData icon;
  final CreamSticker? sticker;
  final bool swimming;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 17, horizontal: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        spacing: 7,
        children: [
          if (sticker case final kind?)
            DesktopMotionLoop(
              active: swimming,
              duration: const Duration(milliseconds: 3700),
              builder: (_, phase, child) => Transform.translate(
                key: const ValueKey('dashboard-empty-fish'),
                offset: Offset(
                  .9 * math.sin(2 * math.pi * phase),
                  -.35 * (1 - math.cos(2 * math.pi * phase)),
                ),
                child: child,
              ),
              child: AckwrapCreamSticker(kind, width: 31),
            )
          else
            Icon(icon, size: 17, color: theme.colorScheme.outline),
          Flexible(
            child: Text(
              message,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.outline,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _FlowRow extends StatelessWidget {
  const _FlowRow({required this.compact, this.flow});

  final bool compact;
  final DesktopFlow? flow;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final t = AckwrapTokens.of(context);
    final data = flow;
    final columns = [
      if (!compact) (_FlowColumn.source, strings.source, data?.source, 3),
      (_FlowColumn.target, strings.objective, data?.target, 5),
      if (!compact) (_FlowColumn.outbound, strings.exports, data?.outbound, 3),
      (
        _FlowColumn.download,
        strings.download,
        data == null ? null : formatDashboardBytes(data.downloadBytes),
        2,
      ),
      (
        _FlowColumn.upload,
        strings.upload,
        data == null ? null : formatDashboardBytes(data.uploadBytes),
        2,
      ),
    ];
    Widget cell(_FlowColumn column, String heading, String? value) {
      final label = Text(
        data == null ? heading : (value == null || value.isEmpty ? '—' : value),
        textAlign:
            column == _FlowColumn.download || column == _FlowColumn.upload
            ? TextAlign.end
            : TextAlign.start,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodySmall?.copyWith(
          color: data == null ? colors.outline : colors.onSurface,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      );
      if (data != null &&
          column == (compact ? _FlowColumn.target : _FlowColumn.source)) {
        return Row(
          spacing: 3,
          children: [
            const AckwrapCreamSticker(CreamSticker.fish, width: 20),
            Expanded(child: label),
          ],
        );
      }
      if (column != _FlowColumn.outbound || value == null || value.isEmpty) {
        return label;
      }
      return Align(
        alignment: AlignmentDirectional.centerStart,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
          decoration: BoxDecoration(
            color: t.inset,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 5,
            children: [
              Icon(
                Icons.circle,
                size: 6,
                color: value.toLowerCase() == 'direct' ? t.success : t.download,
              ),
              Flexible(child: label),
            ],
          ),
        ),
      );
    }

    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: data != null ? 42 : 0),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 7),
        child: Row(
          children: [
            for (final (column, heading, value, width) in columns)
              Expanded(
                flex: width,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  child: Tooltip(
                    message:
                        data != null && compact && column == _FlowColumn.target
                        ? strings.sourceExports(
                            (value ?? '—').toString(),
                            (data.source.isEmpty ? '—' : data.source)
                                .toString(),
                            (data.outbound.isEmpty ? '—' : data.outbound)
                                .toString(),
                          )
                        : value ?? heading,
                    excludeFromSemantics: data == null || !compact,
                    child: cell(column, heading, value),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _PolicyPanel extends StatefulWidget {
  const _PolicyPanel({super.key, required this.session});

  final DesktopSession session;

  @override
  State<_PolicyPanel> createState() => _PolicyPanelState();
}

class _PolicyPanelState extends State<_PolicyPanel> {
  bool _searching = false;
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final groups = session.groups;
    final term = _query.trim().toLowerCase();
    final visible = groups
        ?.where((g) => g.name.toLowerCase().contains(term))
        .toList();
    final running = session.runtime?.isRunning == true;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(13),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 6,
          children: [
            Row(
              spacing: 7,
              children: [
                Tooltip(
                  message: strings.viewAllProxyGroups,
                  child: InkWell(
                    onTap: running
                        ? () => session.goTo(DesktopPage.groups)
                        : null,
                    child: _PanelLabel(
                      Icons.layers_outlined,
                      strings.proxyGroups,
                    ),
                  ),
                ),
                if (groups != null)
                  AckwrapStatusPill(label: '${groups.length}'),
                const AckwrapCreamSticker(CreamSticker.bag, width: 19),
                const Spacer(),
                IconButton(
                  tooltip: _searching
                      ? strings.disableGroupSearch
                      : strings.searchProxyGroup,
                  icon: Icon(
                    _searching ? Icons.close_rounded : Icons.search_rounded,
                    size: 16,
                  ),
                  style: _panelIconStyle,
                  onPressed: () => setState(() {
                    _searching = !_searching;
                    if (!_searching) _query = '';
                  }),
                ),
                IconButton(
                  tooltip: strings.openProxyGroupPanel,
                  icon: const Icon(Icons.open_in_full_rounded, size: 15),
                  style: _panelIconStyle,
                  onPressed: running
                      ? () => showDesktopProxyWorkbenchDialog(context, session)
                      : null,
                ),
              ],
            ),
            if (_searching)
              TextField(
                autofocus: true,
                onChanged: (value) => setState(() => _query = value),
                decoration: InputDecoration(hintText: strings.searchProxyGroup),
              ),
            DesktopMotionCue(
              trigger: (
                running,
                session.groupsError,
                visible == null
                    ? null
                    : Object.hashAll(visible.map((g) => (g.name, g.selected))),
              ),
              builder: DesktopMotion.fade,
              child: visible == null || visible.isEmpty
                  ? _OverviewEmpty(
                      icon: Icons.layers_outlined,
                      message: !running
                          ? strings.coreNotRunning
                          : session.groupsError != null
                          ? strings.proxyGroupNotAvailable
                          : visible == null && session.dashboardApi != null
                          ? strings.readingPolicyGroup
                          : term.isNotEmpty
                          ? strings.noProxyGroupMatching
                          : strings.noProxyGroupCurrentlyConfigured,
                    )
                  : ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 230),
                      child: ListView.separated(
                        primary: false,
                        shrinkWrap: true,
                        padding: EdgeInsets.zero,
                        itemCount: visible.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 6),
                        itemBuilder: (context, index) => DesktopProxyGroupRow(
                          group: visible[index],
                          mascot: index % 3 == 0
                              ? CreamSticker.panda
                              : CreamSticker.koala,
                          onTap: () => showDesktopProxyMembers(
                            context,
                            session,
                            visible[index],
                          ),
                        ),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
