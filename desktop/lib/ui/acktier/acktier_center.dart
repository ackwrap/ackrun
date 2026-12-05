part of 'acktier_page.dart';

enum _AckTierCenterView {
  devices,
  requests,
  policy,
  keys,
  publication;

  String get label => switch (this) {
    devices => strings.ackTierDevices,
    requests => strings.ackTierRequests,
    policy => strings.ackTierPolicy,
    keys => strings.ackTierKeys,
    publication => strings.ackTierPublication,
  };
}

class _AckTierCenterPanel extends StatefulWidget {
  const _AckTierCenterPanel(this.api, this.files);

  final AckTierApi api;
  final AckTierFiles files;

  @override
  State<_AckTierCenterPanel> createState() => _AckTierCenterPanelState();
}

class _AckTierCenterPanelState extends State<_AckTierCenterPanel> {
  late Future<List<AckTierDevice>?> _devices = widget.api.devices();
  _AckTierCenterView _view = _AckTierCenterView.devices;
  AckTierJoinRequest? _pendingRequest;

  void _refresh() => setState(() => _devices = widget.api.devices());

  void _choose(_AckTierCenterView view) => setState(() => _view = view);

  void _useRequest(AckTierJoinRequest request) => setState(() {
    _pendingRequest = request;
    _view = _AckTierCenterView.policy;
  });

  @override
  Widget build(BuildContext context) => FutureBuilder<List<AckTierDevice>?>(
    future: _devices,
    builder: (context, snapshot) {
      final loading = snapshot.connectionState != ConnectionState.done;
      final devices = snapshot.data;
      return AdvancedToolSection(
        title: strings.ackTierCenter,
        description: strings.ackTierCenterDescription,
        actions: [
          AckwrapActionButton(
            label: strings.ackTierRefreshCenter,
            icon: Icons.refresh_rounded,
            onPressed: loading ? null : _refresh,
          ),
        ],
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            if (loading) const LinearProgressIndicator(),
            if (snapshot.hasError)
              _ackTierError(snapshot.error)
            else if (devices == null && !loading)
              Text(strings.ackTierCenterUnconfigured)
            else if (devices != null) ...[
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  for (final view in _AckTierCenterView.values)
                    ChoiceChip(
                      label: Text(view.label),
                      selected: _view == view,
                      onSelected: (_) => _choose(view),
                    ),
                ],
              ),
              switch (_view) {
                _AckTierCenterView.devices => _AckTierDeviceList(devices),
                _AckTierCenterView.requests => _AckTierRequestsPanel(
                  widget.api,
                  onAdd: _useRequest,
                ),
                _AckTierCenterView.policy => _AckTierPolicyPanel(
                  api: widget.api.policy,
                  files: widget.files,
                  request: _pendingRequest,
                  onClearRequest: () => setState(() => _pendingRequest = null),
                  onPublication: () => _choose(_AckTierCenterView.publication),
                ),
                _AckTierCenterView.keys => _AckTierKeysPanel(widget.api),
                _AckTierCenterView.publication => _AckTierPublicationPanel(
                  api: widget.api.policy,
                  files: widget.files,
                  onPublished: _refresh,
                ),
              },
            ],
          ],
        ),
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
  const _AckTierRequestsPanel(this.api, {required this.onAdd});

  final AckTierApi api;
  final ValueChanged<AckTierJoinRequest> onAdd;

  @override
  State<_AckTierRequestsPanel> createState() => _AckTierRequestsPanelState();
}

class _AckTierRequestsPanelState extends State<_AckTierRequestsPanel> {
  late Future<List<AckTierJoinRequest>> _requests = widget.api.requests();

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
                onPressed: loading
                    ? null
                    : () => setState(() => _requests = widget.api.requests()),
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
                AckwrapActionButton(
                  label: strings.ackTierUseRequest,
                  onPressed: loading ? null : () => widget.onAdd(request),
                ),
              ],
            ),
        ],
      );
    },
  );
}
