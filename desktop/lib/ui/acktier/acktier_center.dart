part of 'acktier_page.dart';

class _AckTierCenterPanel extends StatefulWidget {
  const _AckTierCenterPanel({
    required this.api,
    required this.files,
    required this.status,
    required this.refreshRevision,
    this.initialDevices,
  });

  final AckTierApi api;
  final AckTierFiles files;
  final tier.Json? status;
  final int refreshRevision;
  final List<AckTierDevice>? initialDevices;

  @override
  State<_AckTierCenterPanel> createState() => _AckTierCenterPanelState();
}

class _AckTierCenterPanelState extends State<_AckTierCenterPanel> {
  late Future<List<AckTierDevice>?> _devices = widget.initialDevices != null
      ? Future.value(widget.initialDevices)
      : widget.api.devices();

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
    if (_ackTierCompact(context)) {
      final t = AckwrapTokens.of(context);
      return AckwrapMobileTable(
        key: const ValueKey('acktier-devices-mobile-table'),
        rowCount: devices.length,
        rowIdentity: (row) => devices[row].id,
        columns: [
          AckwrapMobileColumn(strings.ackTierDevices),
          AckwrapMobileColumn(
            strings.status,
            width: 64,
            align: TextAlign.center,
            cellAlignment: Alignment.center,
          ),
          const AckwrapMobileColumn(
            '',
            width: 28,
            cellAlignment: Alignment.center,
            scaleWidth: false,
            horizontalPadding: 0,
          ),
        ],
        cells: (context, row, scope) {
          final device = devices[row];
          final title = _ackTierName(
            device.name,
            _ackTierName(device.hostname, device.id),
          );
          final subtitle = [
            if (device.ipv4.isNotEmpty)
              device.ipv4
            else if (device.ipv6.isNotEmpty)
              device.ipv6,
            if (device.os.isNotEmpty) device.os,
          ].join(' · ');
          final statusLabel = device.revoked
              ? strings.ackTierRevoked
              : device.online
              ? strings.ackTierOnline
              : strings.ackTierOffline;
          return [
            AckwrapMobileTitleCell(title: title, subtitle: subtitle),
            AckwrapMobilePill(
              statusLabel,
              highlight: device.online && !device.revoked,
              color: device.revoked ? t.error : null,
            ),
            AckwrapMobileChevron(
              expanded: scope.expanded,
              onTap: scope.toggleExpanded,
              label: strings.details,
            ),
          ];
        },
        expandedBuilder: (context, row) {
          final device = devices[row];
          return AckwrapMobileDetailDrawer(
            items: [
              if (device.os.isNotEmpty)
                AckwrapMobileDetailItem('OS', Text(device.os)),
              if (device.ipv4.isNotEmpty || device.ipv6.isNotEmpty)
                AckwrapMobileDetailItem(
                  strings.address,
                  SelectableText(
                    [
                      device.ipv4,
                      device.ipv6,
                    ].where((ip) => ip.isNotEmpty).join(' · '),
                  ),
                  fullWidth: true,
                ),
              if (device.routes.isNotEmpty)
                AckwrapMobileDetailItem(
                  strings.ackTierAuthorizedRoutes,
                  Text(device.routes.join(', ')),
                  fullWidth: true,
                ),
              if (device.lastSeen != null)
                AckwrapMobileDetailItem(
                  strings.ackTierLastSeen,
                  Text(_ackTierTime(context, device.lastSeen)),
                ),
            ],
          );
        },
      );
    }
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
      final items = snapshot.data ?? const <AckTierJoinRequest>[];
      final compact = _ackTierCompact(context);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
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
                size: compact
                    ? AckwrapButtonSize.toolbar
                    : AckwrapButtonSize.action,
                onPressed: loading ? null : _refresh,
              ),
            ],
          ),
          if (loading) const LinearProgressIndicator(),
          if (snapshot.hasError) _ackTierError(snapshot.error),
          if (!loading && items.isEmpty) Text(strings.ackTierNoRequests),
          if (items.isNotEmpty && compact)
            AckwrapMobileTable(
              key: const ValueKey('acktier-requests-mobile-table'),
              rowCount: items.length,
              rowIdentity: (row) => items[row].nodeKey,
              columns: [
                AckwrapMobileColumn(strings.ackTierRequests),
                AckwrapMobileColumn(
                  strings.actions,
                  width: 86,
                  align: TextAlign.center,
                  cellAlignment: Alignment.center,
                ),
                const AckwrapMobileColumn(
                  '',
                  width: 28,
                  cellAlignment: Alignment.center,
                  scaleWidth: false,
                  horizontalPadding: 0,
                ),
              ],
              cells: (context, row, scope) {
                final request = items[row];
                final included = widget.included.contains(request.nodeKey);
                final subtitle = [
                  _ackTierShortKey(request.nodeKey),
                  if (request.os.isNotEmpty) request.os,
                ].join(' · ');
                return [
                  AckwrapMobileTitleCell(
                    title: _ackTierName(
                      request.hostname,
                      strings.ackTierRequestDevice,
                    ),
                    subtitle: subtitle,
                  ),
                  if (included)
                    Text(
                      strings.ackTierRequestIncluded,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 10.5),
                    )
                  else
                    AckwrapActionButton(
                      label: strings.ackTierUseRequest,
                      size: AckwrapButtonSize.row,
                      onPressed: loading || widget.onAdd == null
                          ? null
                          : () => widget.onAdd!(request),
                    ),
                  AckwrapMobileChevron(
                    expanded: scope.expanded,
                    onTap: scope.toggleExpanded,
                    label: strings.details,
                  ),
                ];
              },
              expandedBuilder: (context, row) {
                final request = items[row];
                final included = widget.included.contains(request.nodeKey);
                return AckwrapMobileDetailDrawer(
                  items: [
                    AckwrapMobileDetailItem(
                      strings.ackTierPublicKey,
                      SelectableText(
                        request.nodeKey,
                        style: const TextStyle(fontFamily: 'Consolas'),
                      ),
                      fullWidth: true,
                    ),
                    if (request.os.isNotEmpty)
                      AckwrapMobileDetailItem('OS', Text(request.os)),
                    if (request.routes.isNotEmpty)
                      AckwrapMobileDetailItem(
                        strings.ackTierAdvertisedRoutes,
                        Text(request.routes.join(', ')),
                        fullWidth: true,
                      ),
                    if (request.lastSeen != null)
                      AckwrapMobileDetailItem(
                        strings.ackTierLastSeen,
                        Text(_ackTierTime(context, request.lastSeen)),
                      ),
                  ],
                  actions: [
                    if (!included)
                      AckwrapActionButton(
                        label: strings.ackTierUseRequest,
                        size: AckwrapButtonSize.row,
                        variant: AckwrapButtonVariant.primary,
                        onPressed: loading || widget.onAdd == null
                            ? null
                            : () => widget.onAdd!(request),
                      ),
                  ],
                );
              },
            )
          else
            for (final request in items)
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
