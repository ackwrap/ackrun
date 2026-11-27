part of 'overview_page.dart';

enum _ActivityKind { live, recent }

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
    final t = AckwrapTokens.of(context);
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
      (_ActivityKind.live, '实时连接', activity?.activeCount.toString() ?? '—'),
      (_ActivityKind.recent, '最近请求', '${session.recentFlows.length}'),
    ];
    final buttons = [
      for (final (kind, label, count) in tabs)
        _activityTab(context, kind, label, count),
    ];
    return Padding(
      padding: const EdgeInsets.all(17),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          Row(
            children: [
              Expanded(
                child: t.dark
                    ? Wrap(spacing: 4, children: buttons)
                    : Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: SizedBox(
                          width: MediaQuery.textScalerOf(context).scale(232),
                          child: AckwrapSegmentedTrack(
                            selected: _kind.index,
                            children: buttons,
                          ),
                        ),
                      ),
              ),
              IconButton(
                tooltip: _searching ? '收起搜索' : '搜索连接',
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
              decoration: const InputDecoration(hintText: '按来源、目标或出口搜索'),
            ),
          if (rows.isEmpty)
            _OverviewEmpty(
              icon: Icons.swap_horiz_rounded,
              message: !running
                  ? '启动核心后显示连接'
                  : session.activityUnavailable
                  ? '连接暂不可用，请刷新重试'
                  : source.isNotEmpty
                  ? '没有匹配的连接'
                  : activity == null
                  ? '等待读取连接'
                  : _kind == _ActivityKind.live
                  ? '暂无活动连接'
                  : '暂无近期连接',
            )
          else
            LayoutBuilder(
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
                        separatorBuilder: (_, _) => const Divider(height: 1),
                        itemBuilder: (_, index) =>
                            _FlowRow(compact: compact, flow: rows[index]),
                      ),
                    ),
                  ],
                );
              },
            ),
          if (_kind == _ActivityKind.recent)
            Text(
              '仅记录本页观测到的最近 ${DashboardConnections.flowLimit} 条连接。',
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
      variant: !t.dark
          ? AckwrapButtonVariant.ghost
          : selected
          ? AckwrapButtonVariant.primary
          : AckwrapButtonVariant.secondary,
    );
    return Semantics(
      selected: selected,
      child: TextButton(
        style: style.copyWith(
          shape: WidgetStatePropertyAll(
            t.dark
                ? const StadiumBorder()
                : RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(t.radiusMode),
                  ),
          ),
          minimumSize: t.dark
              ? null
              : WidgetStatePropertyAll(Size(0, t.controlHeight(26))),
          padding: WidgetStatePropertyAll(
            EdgeInsets.symmetric(horizontal: t.dark ? 12 : 6, vertical: 2),
          ),
          foregroundColor: t.dark
              ? null
              : WidgetStatePropertyAll(selected ? t.text : t.secondary),
          textStyle: WidgetStatePropertyAll(theme.textTheme.labelMedium),
        ),
        onPressed: () => setState(() => _kind = kind),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: 6,
          children: [
            if (t.dark) Text(count),
            Flexible(
              child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
            if (!t.dark)
              Container(
                constraints: const BoxConstraints(minWidth: 18),
                padding: const EdgeInsets.symmetric(horizontal: 4),
                decoration: BoxDecoration(
                  color: t.amberSoft,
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
  const _OverviewEmpty({required this.message, required this.icon});

  final String message;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 17, horizontal: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        spacing: 7,
        children: [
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
      if (!compact) ('来源', data?.source, 3, false),
      ('目标', data?.target, 5, false),
      if (!compact) ('出口', data?.outbound, 3, false),
      (
        '下载',
        data == null ? null : formatDashboardBytes(data.downloadBytes),
        2,
        true,
      ),
      (
        '上传',
        data == null ? null : formatDashboardBytes(data.uploadBytes),
        2,
        true,
      ),
    ];
    Widget cell(String heading, String? value, bool number) {
      final label = Text(
        data == null ? heading : (value == null || value.isEmpty ? '—' : value),
        textAlign: number ? TextAlign.end : TextAlign.start,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodySmall?.copyWith(
          color: data == null ? colors.outline : colors.onSurface,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      );
      if (t.dark || heading != '出口' || value == null || value.isEmpty) {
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
      constraints: BoxConstraints(minHeight: !t.dark && data != null ? 42 : 0),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 7),
        child: Row(
          children: [
            for (final (heading, value, width, number) in columns)
              Expanded(
                flex: width,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  child: Tooltip(
                    message: data != null && compact && heading == '目标'
                        ? '${value ?? '—'}\n来源 ${data.source.isEmpty ? '—' : data.source} · 出口 ${data.outbound.isEmpty ? '—' : data.outbound}'
                        : value ?? heading,
                    excludeFromSemantics: data == null || !compact,
                    child: cell(heading, value, number),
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
    final t = AckwrapTokens.of(context);
    final groups = session.groups;
    final term = _query.trim().toLowerCase();
    final visible = groups
        ?.where((g) => g.name.toLowerCase().contains(term))
        .toList();
    final running = session.runtime?.isRunning == true;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(17),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 6,
          children: [
            Row(
              spacing: 7,
              children: [
                Tooltip(
                  message: '查看全部策略组',
                  child: InkWell(
                    onTap: running
                        ? () => session.goTo(DesktopPage.groups)
                        : null,
                    child: const _PanelLabel(Icons.layers_outlined, '策略组'),
                  ),
                ),
                if (groups != null)
                  AckwrapStatusPill(label: '${groups.length}'),
                if (!t.dark && !_searching && session.groupsError == null)
                  const Expanded(
                    child: Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: AckwrapCreamSticker(CreamSticker.panda, width: 38),
                    ),
                  )
                else
                  const Spacer(),
                IconButton(
                  tooltip: _searching ? '收起策略组搜索' : '搜索策略组',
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
              ],
            ),
            if (_searching)
              TextField(
                autofocus: true,
                onChanged: (value) => setState(() => _query = value),
                decoration: const InputDecoration(hintText: '搜索策略组'),
              ),
            if (visible == null || visible.isEmpty)
              _OverviewEmpty(
                icon: Icons.layers_outlined,
                message: !running
                    ? '核心未运行'
                    : session.groupsError != null
                    ? '策略组暂不可用'
                    : visible == null && session.dashboardApi != null
                    ? '正在读取策略组…'
                    : term.isNotEmpty
                    ? '没有匹配的策略组'
                    : '当前配置暂无策略组',
              )
            else
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 230),
                child: ListView.separated(
                  primary: false,
                  shrinkWrap: true,
                  padding: EdgeInsets.zero,
                  itemCount: visible.length,
                  separatorBuilder: (_, _) => t.dark
                      ? const SizedBox(height: 8)
                      : const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final row = DesktopProxyGroupRow(
                      group: visible[index],
                      onTap: () => showDesktopProxyMembers(
                        context,
                        session,
                        visible[index],
                      ),
                    );
                    return t.dark
                        ? DecoratedBox(
                            decoration: BoxDecoration(
                              color: t.inset,
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: row,
                          )
                        : row;
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}
