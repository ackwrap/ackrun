part of 'acktier_api.dart';

/// A view of one authorized Ackwrap mesh session, never a standalone daemon.
class AckwrapNodeBackend extends tier.LocalNodeBackend {
  AckwrapNodeBackend(this._api);

  static const capabilities = {
    tier.NodeCapability.nodes,
    tier.NodeCapability.ping,
    tier.NodeCapability.netCheck,
    tier.NodeCapability.dns,
    tier.NodeCapability.roam,
    tier.NodeCapability.peerTransport,
    tier.NodeCapability.peerRelay,
  };

  final AckTierApi _api;
  int _generation = 0;
  tier.Json? _status;
  tier.Json? _mesh;

  tier.Json? get nodeStatus => _status;
  tier.Json? get meshStatus => _mesh;

  void clear() {
    _generation++;
    _status = null;
    _mesh = null;
  }

  // The SDK infers badges and actions from default routes even when the exit
  // capability is absent. Filter only the view, never a signed policy document.
  static tier.Json _nodeView(tier.Json node) => {
    for (final entry in node.entries)
      if (!entry.key.toLowerCase().contains('exit') &&
          !const {
            'serverUrl',
            'allowLanAccess',
            'blockDirectBypass',
          }.contains(entry.key))
        entry.key: switch (entry.key) {
          'approvedRoutes' ||
          'allowedIPs' ||
          'routes' ||
          'selfRoutes' ||
          'advertisedRoutes' => _subnets(entry.value),
          'peers' => _objects(entry.value).map(_nodeView).toList(),
          _ => entry.value,
        },
  };

  // The SDK pages must see the same revision of the peer list and mesh.
  Future<void> refresh({required bool Function() current}) async {
    final data = _object(
      await _api._transport.callManagement(ManagementRoute.getAckTierOverview),
    );
    if (!current()) return;
    final raw = data['status'];
    if (data['daemonRunning'] != true ||
        raw is! tier.Json ||
        !tier.hasCenterAuthorization(raw)) {
      clear();
      return;
    }
    final hostname = _text(data['selfHostname']);
    final mesh = data['mesh'];
    // mesh.routes contains computed paths, not advertised CIDRs.
    _mesh = mesh == null ? null : _object(mesh);
    _status = {
      ..._nodeView(raw),
      if (hostname.isNotEmpty) 'selfName': hostname,
    };
  }

  @override
  Future<tier.Json> status() async => _status ?? const {};

  @override
  Future<tier.Json> mesh() async => _mesh ?? const {};

  Future<tier.Json> _request(
    ManagementRoute route, {
    Map<String, String> query = const {},
    tier.Json? body,
  }) async {
    // A dialog may outlive its page or the authorization it was opened with.
    if (_status == null) {
      throw tier.AppFailure('ackwrap', strings.ackTierNotAuthorized);
    }
    final generation = _generation;
    try {
      final response = await _api._transport.callManagement(
        route,
        query: query,
        body: body,
      );
      if (generation != _generation) {
        throw tier.AppFailure('ackwrap', strings.ackTierNotAuthorized);
      }
      if (route == ManagementRoute.putAckTierPeerTransport ||
          route == ManagementRoute.putAckTierPeerRelay ||
          route == ManagementRoute.postAckTierNetworkChange) {
        _requireOk(response);
      }
      return _object(response);
    } on ApiException catch (error) {
      throw tier.AppFailure('ackwrap', error.message);
    }
  }

  @override
  Future<void> setPeerTransport(String peer, String protocol) async {
    await _request(
      ManagementRoute.putAckTierPeerTransport,
      body: {'peer': peer, 'protocol': protocol},
    );
  }

  @override
  Future<void> setPeerRelay(
    String peer,
    String relay, {
    List<tier.Json>? hops,
  }) async {
    await _request(
      ManagementRoute.putAckTierPeerRelay,
      body: {
        'peer': peer,
        'peerRelay': relay,
        if (hops != null && hops.isNotEmpty) 'hops': hops,
      },
    );
  }

  @override
  Future<tier.Json> ping(String target, {int timeoutMs = 3000}) =>
      _request(ManagementRoute.postAckTierPing, body: {'target': target});

  @override
  Future<tier.Json> netCheck() => _request(ManagementRoute.postAckTierNetCheck);

  @override
  Future<tier.Json> lookupDns(String name) =>
      _request(ManagementRoute.getAckTierDns, query: {'name': name});

  @override
  Future<void> notifyNetworkChange() async {
    await _request(ManagementRoute.postAckTierNetworkChange);
  }
}
