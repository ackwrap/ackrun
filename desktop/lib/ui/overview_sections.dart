part of 'overview_page.dart';

const _dashboardPanelMinHeight = 220.0;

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
      final full = constraints.maxWidth;
      final three = viewport >= workspaceWideWidth && full >= scale.scale(690);
      final two = viewport >= 768 && full >= scale.scale(570);
      final listWidth = two ? (full - _gap) / 2 - .01 : full;
      final session = widget.session;
      final ip = _ProbeCard(
        key: _ipKey,
        addresses: true,
        probe: widget.probe,
        onCheckup: session.workspaceRequest != null
            ? () => _openNetworkCheckupDialog(context, session, widget.probe)
            : null,
      );
      final access = _ProbeCard(
        key: _accessKey,
        addresses: false,
        probe: widget.probe,
      );
      final traffic = Card(
        key: _trafficKey,
        margin: EdgeInsets.zero,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: _dashboardPanelMinHeight,
          ),
          child: TrafficPanel(
            source: session.dashboardApi,
            running: session.runtime?.isRunning == true,
            snapshot: session.activity,
            snapshotUnavailable: session.activityUnavailable,
            proxyPort: session.runtime?.proxyPort,
            groupCount: session.groups?.length,
            windowVisibility: session.windowVisibility,
          ),
        ),
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: _gap,
        children: [
          if (three)
            Table(
              columnWidths: const {
                0: FlexColumnWidth(.95),
                1: FixedColumnWidth(_gap),
                3: FixedColumnWidth(_gap),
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
              spacing: _gap,
              children: [ip, access, traffic],
            ),
          Wrap(
            spacing: _gap,
            runSpacing: _gap,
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
