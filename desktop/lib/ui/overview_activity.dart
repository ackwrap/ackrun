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
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Wrap(
                    spacing: 4,
                    children: [
                      for (final (kind, label) in const [
                        (_ActivityKind.live, '实时连接'),
                        (_ActivityKind.recent, '最近请求'),
                      ])
                        ChoiceChip(
                          label: Text(label),
                          labelStyle: theme.textTheme.labelMedium?.copyWith(
                            color: kind == _kind
                                ? colors.onPrimary
                                : colors.onSurfaceVariant,
                            fontWeight: FontWeight.w600,
                          ),
                          selected: kind == _kind,
                          showCheckmark: false,
                          backgroundColor: colors.surfaceContainer,
                          selectedColor: colors.primary,
                          shape: const StadiumBorder(),
                          side: BorderSide.none,
                          visualDensity: VisualDensity.compact,
                          onSelected: (_) => setState(() => _kind = kind),
                        ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: _searching ? '收起搜索' : '搜索连接',
                  icon: Icon(
                    _searching ? Icons.close_rounded : Icons.search_rounded,
                    size: 18,
                  ),
                  onPressed: () => setState(() {
                    _searching = !_searching;
                    if (!_searching) _query = '';
                  }),
                ),
              ],
            ),
            if (_searching)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: TextField(
                  autofocus: true,
                  onChanged: (value) => setState(() => _query = value),
                  decoration: const InputDecoration(hintText: '按来源、目标或出口搜索'),
                ),
              ),
            LayoutBuilder(
              builder: (context, constraints) {
                final compact = constraints.maxWidth < 420;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _FlowRow(compact: compact),
                    SizedBox(
                      height: 173,
                      child: rows.isEmpty
                          ? Center(
                              child: Padding(
                                padding: const EdgeInsets.all(8),
                                child: Text(
                                  !running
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
                                  textAlign: TextAlign.center,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: colors.outline,
                                  ),
                                ),
                              ),
                            )
                          : ListView.builder(
                              primary: false,
                              itemCount: rows.length,
                              padding: const EdgeInsets.only(top: 3),
                              itemBuilder: (context, index) => _FlowRow(
                                compact: compact,
                                flow: rows[index],
                                shaded: index.isOdd,
                              ),
                            ),
                    ),
                  ],
                );
              },
            ),
            if (_kind == _ActivityKind.recent)
              Text(
                '仅记录本页观测到的最近 ${DashboardConnections.flowLimit} 条连接。',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: colors.outline,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _FlowRow extends StatelessWidget {
  const _FlowRow({required this.compact, this.flow, this.shaded = false});

  final bool compact, shaded;
  final DesktopFlow? flow;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final data = flow;
    final columns = [
      ('来源', data?.source, 3, false),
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
    return DecoratedBox(
      decoration: BoxDecoration(
        color: shaded || data == null
            ? colors.surfaceContainer
            : Colors.transparent,
        borderRadius: BorderRadius.circular(7),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 7),
        child: Row(
          children: [
            for (final (heading, value, width, number) in columns)
              Expanded(
                flex: width,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  child: Tooltip(
                    message: data != null && compact && heading == '目标'
                        ? '${value ?? '—'} · 出口 ${data.outbound.isEmpty ? '—' : data.outbound}'
                        : value ?? heading,
                    child: Text(
                      data == null
                          ? heading
                          : value == null || value.isEmpty
                          ? '—'
                          : value,
                      textAlign: number ? TextAlign.end : TextAlign.start,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontWeight: data == null
                            ? FontWeight.w700
                            : FontWeight.w500,
                        fontFeatures: const [FontFeature.tabularFigures()],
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

class _PolicyPanel extends StatelessWidget {
  const _PolicyPanel({required this.session});

  final DesktopSession session;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final groups = session.groups;
    final running = session.runtime?.isRunning == true;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Expanded(
                  child: _PanelLabel(Icons.layers_outlined, '策略组'),
                ),
                if (groups != null)
                  Text('${groups.length} 组', style: theme.textTheme.labelSmall),
                IconButton(
                  tooltip: '查看全部策略组',
                  icon: const Icon(Icons.chevron_right_rounded),
                  onPressed: running
                      ? () => session.goTo(DesktopPage.groups)
                      : null,
                ),
              ],
            ),
            SizedBox(
              height: 199,
              child: groups == null || groups.isEmpty
                  ? Center(
                      child: Text(
                        !running
                            ? '启动核心后显示策略组'
                            : session.groupsError != null
                            ? '策略组暂不可用'
                            : groups == null && session.dashboardApi != null
                            ? '正在读取策略组…'
                            : '暂无策略组',
                        style: theme.textTheme.bodySmall,
                      ),
                    )
                  : ListView.separated(
                      primary: false,
                      itemCount: groups.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 7),
                      itemBuilder: (context, index) => DesktopProxyGroupRow(
                        group: groups[index],
                        onTap: () => showDesktopProxyMembers(
                          context,
                          session,
                          groups[index],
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
