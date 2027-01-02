part of 'overview_page.dart';

const _insightFieldPadding = EdgeInsets.symmetric(horizontal: 10, vertical: 8);

extension on _TrafficInsightsDialogState {
  Widget _mobileInsights(
    BuildContext context, {
    required Key panelKey,
    required List<Widget> actions,
    required Widget search,
    required Widget? warning,
    required List<TrafficInsightRow> rows,
  }) {
    final t = AckwrapTokens.of(context);
    final filters = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        _directionTotals(context),
        Row(
          spacing: 8,
          children: [
            SizedBox(
              width: MediaQuery.textScalerOf(context)
                  .scale(112)
                  .clamp(112, 160),
              child: AckwrapSelect<String>(
                value: _dimension,
                contentPadding: _insightFieldPadding,
                items: [
                  for (final (key, label) in _dimensions)
                    DropdownMenuItem(value: key, child: Text(label)),
                ],
                onChanged: (value) {
                  if (value != null && value != _dimension) {
                    _syncInsightsPolling(dimension: value);
                  }
                },
              ),
            ),
            Expanded(child: search),
          ],
        ),
        ?warning,
      ],
    );
    final body = CustomScrollView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
            child: filters,
          ),
        ),
        if (rows.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(child: _insightsBody(context, _running, rows)),
          )
        else
          SliverList.separated(
            itemCount: rows.length,
            separatorBuilder: (_, _) =>
                Divider(height: 1, indent: 16, endIndent: 16, color: t.line),
            itemBuilder: (context, i) => _mobileInsightRow(context, rows[i]),
          ),
      ],
    );
    return Dialog.fullscreen(
      key: panelKey,
      backgroundColor: t.base,
      child: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Semantics(
                          header: true,
                          namesRoute: true,
                          child: Text(
                            strings.trafficInsights,
                            style: Theme.of(context).textTheme.titleMedium,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                      ...actions,
                      const SizedBox.square(
                        dimension: 44,
                        child: CloseButton(),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: t.line),
                Expanded(child: body),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _directionTotals(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final type = Theme.of(context).textTheme;
    final directions = _directions;
    final summary = _insights?.summary;
    // The service returns session totals before filtering the individual rows.
    String total(String key) {
      if (summary == null) return '—';
      return switch (key) {
        'proxy' => formatDashboardBytes(summary.proxyBytes),
        'direct' => formatDashboardBytes(summary.directBytes),
        'block' => '${summary.blockedConnections}',
        _ => formatDashboardBytes(
          summary.totalUploadBytes + summary.totalDownloadBytes,
        ),
      };
    }

    return AckwrapSegmentedTrack(
      selected: directions.indexWhere((option) => option.$1 == _direction),
      children: [
        for (final (key, label) in directions)
          Semantics(
            selected: key == _direction,
            child: TextButton(
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 48),
                padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 5),
                textStyle: type.labelMedium,
                foregroundColor: key == _direction
                    ? t.accentHover
                    : t.secondary,
              ),
              onPressed: () {
                if (key != _direction) _syncInsightsPolling(direction: key);
              },
              child: Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(label),
                  Text(
                    total(key),
                    textAlign: TextAlign.center,
                    style: type.bodySmall?.copyWith(
                      fontFeatures: const [FontFeature.tabularFigures()],
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _mobileInsightRow(BuildContext context, TrafficInsightRow row) {
    final t = AckwrapTokens.of(context);
    final type = Theme.of(context).textTheme;
    final directions = {
      if (row.latestMatch case final match?) match.direction,
      for (final exit in row.exits) exit.direction,
    };
    final routes = [
      for (final (key, label) in _directions)
        if (directions.contains(key)) label,
    ];
    final color = switch (directions.singleOrNull) {
      'proxy' => t.download,
      'direct' => t.success,
      'block' => t.error,
      _ => t.secondary,
    };
    return InkWell(
      key: ValueKey('insight-row-${row.key}'),
      onTap: () => _showInsightDetails(row),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
        child: Row(
          spacing: 8,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    row.label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: type.titleMedium,
                  ),
                  Row(
                    spacing: 5,
                    children: [
                      if (routes.isNotEmpty)
                        Icon(Icons.circle, size: 6, color: color),
                      Expanded(
                        child: Text(
                          [
                            if (routes.isNotEmpty) routes.join(' / '),
                            strings.trafficInsightConnections(row.connections),
                          ].join('  ·  '),
                          style: type.bodySmall?.copyWith(color: t.secondary),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            Text(
              formatDashboardBytes(row.downloadBytes + row.uploadBytes),
              style: type.bodyMedium?.copyWith(
                fontWeight: FontWeight.w600,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            Icon(Icons.chevron_right_rounded, size: 18, color: t.tertiary),
          ],
        ),
      ),
    );
  }

  Future<void> _showInsightDetails(TrafficInsightRow row) async {
    FocusScope.of(context).unfocus();
    final candidate = _insightCandidate(row);
    final otherExits = {
      for (final exit in row.exits)
        if (exit.outbound.isNotEmpty &&
            exit.outbound != candidate.currentOutbound)
          exit.outbound,
    };
    final route = mobileActionSheetRoute<bool>(
      context,
      sheetKey: const ValueKey('traffic-insight-details'),
      title: strings.trafficInsightDetails,
      builder: (context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
            child: SelectableText(
              row.label,
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          for (final (label, value) in [
            (strings.download, formatDashboardBytes(row.downloadBytes)),
            (strings.upload, formatDashboardBytes(row.uploadBytes)),
            (strings.trafficInsightsConns, '${row.connections}'),
            (strings.activeConnection, '${row.activeConnections}'),
            (strings.trafficInsightLastExit, candidate.currentOutbound),
            (strings.trafficInsightLastRule, candidate.currentRule),
            (strings.trafficInsightOtherExits, otherExits.join('\n')),
          ])
            if (value.isNotEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 4,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 12,
                  children: [
                    Expanded(
                      child: Text(
                        label,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: AckwrapTokens.of(context).secondary,
                        ),
                      ),
                    ),
                    Expanded(
                      flex: 2,
                      child: SelectableText(
                        value,
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                    ),
                  ],
                ),
              ),
          if (candidate.hasCandidate)
            ListTile(
              key: ValueKey('insight-quick-rule-${row.key}'),
              leading: const Icon(Icons.add_rounded),
              title: Text(strings.quickRuleTitle),
              onTap: () => Navigator.pop(context, true),
            ),
        ],
      ),
    );
    final addRule = await Navigator.of(
      context,
      rootNavigator: true,
    ).push(route);
    if (mounted && addRule == true) await _openQuickRule(candidate);
  }
}
