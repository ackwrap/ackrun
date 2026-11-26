part of 'overview_page.dart';

class _DashboardSections extends StatelessWidget {
  const _DashboardSections({required this.session, required this.probe});

  final DesktopSession session;
  final DashboardProbe probe;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final viewport = MediaQuery.sizeOf(context).width;
      final scale = MediaQuery.textScalerOf(context);
      final full = constraints.maxWidth;
      final three = viewport >= 1024 && full >= scale.scale(690);
      final two = viewport >= 768 && full >= scale.scale(570);
      final statsWidth = three ? (full - 2 * _gap) / 3 - .01 : full;
      final listWidth = two ? (full - _gap) / 2 - .01 : full;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: _gap,
        children: [
          // Keep the same child order during reflow, so no stream restarts.
          Wrap(
            spacing: _gap,
            runSpacing: _gap,
            children: [
              SizedBox(
                width: statsWidth,
                child: _ProbeCard(addresses: true, probe: probe),
              ),
              SizedBox(
                width: statsWidth,
                child: _ProbeCard(addresses: false, probe: probe),
              ),
              SizedBox(
                width: statsWidth,
                child: Card(
                  margin: EdgeInsets.zero,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: three ? 259 : 226),
                    child: TrafficPanel(
                      source: session.dashboardApi,
                      running: session.runtime?.isRunning == true,
                      snapshot: session.activity,
                      snapshotUnavailable: session.activityUnavailable,
                      proxyPort: session.runtime?.proxyPort,
                      groupCount: session.groups?.length,
                    ),
                  ),
                ),
              ),
            ],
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
          // The desktop-specific connection details stay available below the
          // main WebUI cards; they do not replace any of the measured panels.
          _LocalConfigPanel(session: session),
        ],
      );
    },
  );
}
