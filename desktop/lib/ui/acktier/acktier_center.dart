part of 'acktier_page.dart';

class _AckTierCenterPanel extends StatefulWidget {
  const _AckTierCenterPanel({
    required this.api,
    required this.files,
    required this.status,
    required this.refreshRevision,
  });

  final AckTierApi api;
  final AckTierFiles files;
  final tier.Json? status;
  final int refreshRevision;

  @override
  State<_AckTierCenterPanel> createState() => _AckTierCenterPanelState();
}

class _AckTierCenterPanelState extends State<_AckTierCenterPanel> {
  late Future<List<AckTierDevice>?> _devices = widget.api.devices();

  void _refresh() => setState(() {
    _devices = widget.api.devices();
  });

  @override
  void didUpdateWidget(_AckTierCenterPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshRevision != widget.refreshRevision) {
      _devices = widget.api.devices();
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<AckTierDevice>?>(
    future: _devices,
    builder: (context, snapshot) {
      final loading = snapshot.connectionState != ConnectionState.done;
      final devices = snapshot.data;
      if (devices != null) {
        return _AckTierPolicyPanel(
          center: widget.api,
          files: widget.files,
          devices: devices,
          status: widget.status,
          onPublished: _refresh,
        );
      }
      return AdvancedToolScroll(
        children: [
          AdvancedToolSection(
            title: strings.ackTierPolicy,
            description: strings.ackTierCenterDescription,
            actions: [
              AckwrapActionButton(
                label: strings.ackTierRefreshCenter,
                icon: Icons.refresh_rounded,
                onPressed: loading ? null : _refresh,
              ),
            ],
            child: loading
                ? const LinearProgressIndicator()
                : snapshot.hasError
                ? _ackTierError(snapshot.error)
                : Text(strings.ackTierCenterUnconfigured),
          ),
        ],
      );
    },
  );
}

class _AckTierDeviceList extends StatelessWidget {
  const _AckTierDeviceList(this.devices);

  final List<AckTierDevice> devices;

  @override
  Widget build(BuildContext context) {
    if (devices.isEmpty) return Text(strings.ackTierNoDevices);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final device in devices)
          _AckTierItem(
            title: _ackTierName(
              device.name,
              _ackTierName(device.hostname, device.id),
            ),
            badge: AckwrapStatusPill(
              label: device.revoked
                  ? strings.ackTierRevoked
                  : device.online
                  ? strings.ackTierOnline
                  : strings.ackTierOffline,
              isError: device.revoked,
              highlight: device.online && !device.revoked,
            ),
            lines: [
              if (device.os.isNotEmpty) device.os,
              if (device.ipv4.isNotEmpty || device.ipv6.isNotEmpty)
                [
                  device.ipv4,
                  device.ipv6,
                ].where((ip) => ip.isNotEmpty).join(' · '),
              if (device.routes.isNotEmpty)
                '${strings.ackTierAuthorizedRoutes}: ${device.routes.join(', ')}',
              if (device.lastSeen != null)
                '${strings.ackTierLastSeen}: ${_ackTierTime(context, device.lastSeen)}',
            ],
          ),
      ],
    );
  }
}

class _AckTierRequestsPanel extends StatefulWidget {
  const _AckTierRequestsPanel(
    this.api, {
    required this.onAdd,
    required this.included,
  });

  final AckTierApi api;
  final ValueChanged<AckTierJoinRequest>? onAdd;
  final Set<String> included;

  @override
  State<_AckTierRequestsPanel> createState() => _AckTierRequestsPanelState();
}

class _AckTierRequestsPanelState extends State<_AckTierRequestsPanel> {
  late Future<List<AckTierJoinRequest>> _requests = widget.api.requests();

  void _refresh() => setState(() {
    _requests = widget.api.requests();
  });

  @override
  Widget build(BuildContext context) => FutureBuilder<List<AckTierJoinRequest>>(
    future: _requests,
    builder: (context, snapshot) {
      final loading = snapshot.connectionState != ConnectionState.done;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 6,
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(strings.ackTierRequestHint),
              AckwrapActionButton(
                label: strings.refresh,
                icon: Icons.refresh_rounded,
                onPressed: loading ? null : _refresh,
              ),
            ],
          ),
          if (loading) const LinearProgressIndicator(),
          if (snapshot.hasError) _ackTierError(snapshot.error),
          if (!loading && snapshot.data?.isEmpty == true)
            Text(strings.ackTierNoRequests),
          for (final request in snapshot.data ?? const <AckTierJoinRequest>[])
            _AckTierItem(
              title: _ackTierName(
                request.hostname,
                strings.ackTierRequestDevice,
              ),
              lines: [
                if (request.os.isNotEmpty) request.os,
                '${strings.ackTierPublicKey}: ${request.nodeKey}',
                if (request.routes.isNotEmpty)
                  '${strings.ackTierAdvertisedRoutes}: ${request.routes.join(', ')}',
                if (request.lastSeen != null)
                  '${strings.ackTierLastSeen}: ${_ackTierTime(context, request.lastSeen)}',
              ],
              actions: [
                if (widget.included.contains(request.nodeKey))
                  Text(strings.ackTierRequestIncluded)
                else
                  AckwrapActionButton(
                    label: strings.ackTierUseRequest,
                    onPressed: loading || widget.onAdd == null
                        ? null
                        : () => widget.onAdd!(request),
                  ),
              ],
            ),
        ],
      );
    },
  );
}
