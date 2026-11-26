part of 'overview_page.dart';

class _DashboardSections extends StatelessWidget {
  const _DashboardSections({required this.session});

  final DesktopSession session;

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
                child: const _ProbeReferenceCard(
                  title: 'IP 地址',
                  icon: Icons.public_rounded,
                  rows: ['IPv4 · IPIFY', 'IPv6 · IPIFY', 'IP.SB', 'IDENT.ME'],
                ),
              ),
              SizedBox(
                width: statsWidth,
                child: const _ProbeReferenceCard(
                  title: '访问检查',
                  icon: Icons.wifi_rounded,
                  rows: ['百度搜索', 'ChatGPT', 'GitHub', 'YouTube'],
                  assetNames: ['baidu', 'chatgpt', 'github', 'youtube'],
                ),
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

/// Same layout as the WebUI diagnostics. The desktop never issues external
/// probes or substitutes fabricated IPs and latencies for missing readings.
class _ProbeReferenceCard extends StatelessWidget {
  const _ProbeReferenceCard({
    required this.title,
    required this.icon,
    required this.rows,
    this.assetNames,
  });

  final String title;
  final IconData icon;
  final List<String> rows;
  final List<String>? assetNames;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final t = AckwrapTokens.of(context);
    final small = theme.textTheme.bodySmall;
    return Card(
      margin: EdgeInsets.zero,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 259),
        child: Padding(
          padding: const EdgeInsets.all(21),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(child: _PanelLabel(icon, title)),
                  const Tooltip(
                    message: '外部探测仅在 WebUI 提供',
                    child: SizedBox.square(
                      dimension: 24,
                      child: Icon(Icons.refresh_rounded, size: 15),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Column(
                spacing: 6,
                children: [
                  for (final (index, label) in rows.indexed)
                    Tooltip(
                      message: label,
                      excludeFromSemantics: true,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: t.inset,
                          borderRadius: BorderRadius.circular(
                            t.dark ? t.radiusSmall : 999,
                          ),
                        ),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 32),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 3,
                            ),
                            child: Row(
                              spacing: 6,
                              children: [
                                if (assetNames case final assets?)
                                  DecoratedBox(
                                    decoration: BoxDecoration(
                                      color: Colors.white,
                                      borderRadius: BorderRadius.circular(5),
                                    ),
                                    child: Padding(
                                      padding: const EdgeInsets.all(2),
                                      child: Image.asset(
                                        'assets/access/${assets[index]}.png',
                                        width: 14,
                                        height: 14,
                                        excludeFromSemantics: true,
                                      ),
                                    ),
                                  ),
                                Expanded(
                                  child: Text(
                                    label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: small?.copyWith(color: t.secondary),
                                  ),
                                ),
                                Text(
                                  '未启用',
                                  style: small?.copyWith(color: t.tertiary),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                '仅 WebUI 执行外部探测。',
                maxLines: MediaQuery.textScalerOf(context).scale(12) > 12
                    ? null
                    : 1,
                overflow: TextOverflow.ellipsis,
                style: small?.copyWith(color: t.tertiary),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
