part of 'acktier_api.dart';

/// One Ackwrap connection. Peer operations require a current authorization;
/// the P2P enrollment card must also work before any network exists.
class AckwrapNodeBackend extends tier.LocalNodeBackend {
  AckwrapNodeBackend(this._api, {this.runP2PStart});

  final Future<tier.Json> Function(Future<tier.Json> Function(bool replace))?
  runP2PStart;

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
    // The embedded pages hide exit information without rewriting peer data.
    _status = {...raw, if (hostname.isNotEmpty) 'selfName': hostname}
      ..remove('serverUrl');
  }

  @override
  Future<tier.Json> status() async => _status ?? const {};

  @override
  Future<tier.Json> mesh() async => _mesh ?? const {};

  Future<tier.Json> _p2p(ManagementRoute route, [tier.Json? body]) async {
    try {
      final result = _object(
        await _api._transport.callManagement(route, body: body),
      );
      if (route == ManagementRoute.getAckTier) {
        return AckTierApi._status(result).p2p ?? const {'enabled': false};
      }
      return result;
    } on ApiException catch (error) {
      throw tier.AppFailure('ackwrap', error.message);
    }
  }

  Future<tier.Json> _startP2P(ManagementRoute route, tier.Json body) {
    Future<tier.Json> start(bool replace) =>
        _p2p(route, {...body, 'replaceExisting': replace});
    return runP2PStart?.call(start) ?? start(false);
  }

  @override
  Future<tier.Json> p2pStatus() => _p2p(ManagementRoute.getAckTier);

  @override
  Future<tier.Json> p2pInit(tier.Json body) =>
      _startP2P(ManagementRoute.postAckTierP2PInit, body);

  @override
  Future<tier.Json> p2pJoin(tier.Json body) =>
      _startP2P(ManagementRoute.postAckTierP2PJoin, body);

  @override
  Future<tier.Json> p2pInvite(tier.Json body) =>
      _p2p(ManagementRoute.postAckTierP2PInvite, body);

  @override
  Future<tier.Json> p2pApprove(String nodeKey) =>
      _p2p(ManagementRoute.postAckTierP2PApprove, {'nodeKey': nodeKey});

  @override
  Future<tier.Json> p2pRevoke(String nodeKey) =>
      _p2p(ManagementRoute.postAckTierP2PRevoke, {'nodeKey': nodeKey});

  @override
  Future<tier.Json> p2pRecoveryExport(String passphrase) => _p2p(
    ManagementRoute.postAckTierP2PRecoveryExport,
    {'passphrase': passphrase},
  );

  @override
  Future<tier.Json> p2pRecoveryImport(tier.Json body) =>
      _startP2P(ManagementRoute.postAckTierP2PRecoveryImport, body);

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
