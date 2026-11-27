part of 'overview_page.dart';

class _DashboardSections extends StatefulWidget {
  const _DashboardSections({required this.session, required this.probe});

  final DesktopSession session;
  final DashboardProbe probe;

  @override
  State<_DashboardSections> createState() => _DashboardSectionsState();
}

class _DashboardSectionsState extends State<_DashboardSections> {
  // Keep the probe results and traffic stream when the cards reflow.
  final _ipKey = GlobalKey();
  final _accessKey = GlobalKey();
  final _trafficKey = GlobalKey();

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final viewport = MediaQuery.sizeOf(context).width;
      final scale = MediaQuery.textScalerOf(context);
      final dark = AckwrapTokens.of(context).dark;
      final gap = dark ? _gap : 13.0;
      final full = constraints.maxWidth;
      final three = viewport >= 1024 && full >= scale.scale(690);
      final two = viewport >= 768 && full >= scale.scale(570);
      final listWidth = two ? (full - gap) / 2 - .01 : full;
      final session = widget.session;
      final ip = _ProbeCard(key: _ipKey, addresses: true, probe: widget.probe);
      final access = _ProbeCard(
        key: _accessKey,
        addresses: false,
        probe: widget.probe,
      );
      final traffic = Card(
        key: _trafficKey,
        margin: EdgeInsets.zero,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: dark ? (three ? 259 : 226) : 250,
          ),
          child: TrafficPanel(
            source: session.dashboardApi,
            running: session.runtime?.isRunning == true,
            snapshot: session.activity,
            snapshotUnavailable: session.activityUnavailable,
            proxyPort: session.runtime?.proxyPort,
            groupCount: session.groups?.length,
          ),
        ),
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: gap,
        children: [
          if (three)
            Table(
              columnWidths: {
                if (!dark) 0: const FlexColumnWidth(.95),
                1: FixedColumnWidth(gap),
                3: FixedColumnWidth(gap),
              },
              defaultVerticalAlignment:
                  TableCellVerticalAlignment.intrinsicHeight,
              children: [
                TableRow(
                  children: [
                    ip,
                    const SizedBox.shrink(),
                    access,
                    const SizedBox.shrink(),
                    traffic,
                  ],
                ),
              ],
            )
          else
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: gap,
              children: [ip, access, traffic],
            ),
          Wrap(
            spacing: gap,
            runSpacing: gap,
            children: [
              SizedBox(
                width: listWidth,
                child: Card(
                  margin: EdgeInsets.zero,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 320),
                    child: _ActivityPanel(
                      key: ObjectKey(session.connectionIdentity),
                      session: session,
                    ),
                  ),
                ),
              ),
              SizedBox(
                width: listWidth,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 320),
                  child: _PolicyPanel(
                    key: ObjectKey(session.connectionIdentity),
                    session: session,
                  ),
                ),
              ),
            ],
          ),
        ],
      );
    },
  );
}
