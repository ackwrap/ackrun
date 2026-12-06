part of 'acktier_api.dart';

typedef AckTierTransportListeners = ({
  String udp,
  String hy2,
  String anytls,
  String tcp,
});

typedef AckTierPreferences = ({
  String serverUrl,
  String hostname,
  String udpListen,
  String tlsCaFile,
  bool allowInsecureHttp,
  bool enableUpnp,
  bool enableLanDiscovery,
  String relayMode,
  double relayMaxMbps,
  bool ownerTrustConfigured,
  AckTierTransportListeners listeners,
});

typedef AckTierPathHop = ({String from, String to, String protocol});

typedef AckTierPeer = ({
  String name,
  String nodePublicKey,
  String ipv4,
  String ipv6,
  bool online,
  bool canRelay,
  List<String> approvedRoutes,
  String peerTransport,
  String peerRelay,
  String activePath,
  String meshHops,
  List<AckTierPathHop> pathHops,
  double rttMillis,
  double lossRate,
  int rxBytes,
  int txBytes,
});

typedef AckTierNatInfo = ({
  String type,
  String mapping,
  String filtering,
  String publicUdpAddr,
});

typedef AckTierOverview = ({
  bool daemonRunning,
  String state,
  bool networkAuthorized,
  String selfName,
  String ipv4,
  String ipv6,
  String tunName,
  int? revision,
  bool relayConnected,
  String exitNode,
  String exitNodeState,
  String controlMapPath,
  String controlViaRelay,
  int centerRelayRttMs,
  Map<String, String> activeProtocols,
  Map<String, String> transportListenErrors,
  AckTierNatInfo nat,
  List<AckTierPeer> peers,
});

typedef AckTierPingResult = ({
  String targetName,
  String targetIp,
  int rttMillis,
  String via,
});

typedef AckTierNetCheckCandidate = ({
  String protocol,
  String address,
  String source,
});

typedef AckTierNetCheckResult = ({
  bool relayConnected,
  List<AckTierNetCheckCandidate> candidates,
});

typedef AckTierDnsResult = ({String fqdn, String ipv4, String ipv6});

extension AckTierApiLocal on AckTierApi {
  Future<AckTierStatus> restart() async => AckTierApi._status(
    await _transport.callManagement(ManagementRoute.postAckTierRestart),
  );

  Future<AckTierOverview> overview() async {
    final data = _object(
      await _transport.callManagement(ManagementRoute.getAckTierOverview),
    );
    final rawStatus = data['status'];
    if (rawStatus is! Map<String, Object?>) {
      return (
        daemonRunning: data['daemonRunning'] == true,
        state: 'Stopped',
        networkAuthorized: false,
        selfName: '',
        ipv4: '',
        ipv6: '',
        tunName: '',
        revision: null,
        relayConnected: false,
        exitNode: '',
        exitNodeState: '',
        controlMapPath: '',
        controlViaRelay: '',
        centerRelayRttMs: 0,
        activeProtocols: const <String, String>{},
        transportListenErrors: const <String, String>{},
        nat: (type: '', mapping: '', filtering: '', publicUdpAddr: ''),
        peers: const <AckTierPeer>[],
      );
    }
    final natMap = switch (rawStatus['nat']) {
      final Map<String, Object?> map => map,
      _ => const <String, Object?>{},
    };
    final peers = switch (rawStatus['peers']) {
      final List<Object?> items => List<AckTierPeer>.unmodifiable(
        items.map((item) {
          final p = _object(item);
          return (
            name: _text(p['name']),
            nodePublicKey: _text(p['nodePublicKey']),
            ipv4: _text(p['ipv4']),
            ipv6: _text(p['ipv6']),
            online: p['online'] == true,
            canRelay: p['canRelay'] == true,
            approvedRoutes: switch (p['approvedRoutes']) {
              final List<Object?> routes => List<String>.unmodifiable(
                routes.whereType<String>(),
              ),
              _ => const <String>[],
            },
            peerTransport: _text(p['peerTransport']),
            peerRelay: _text(p['peerRelay']),
            activePath: _text(p['activePath']),
            meshHops: _text(p['meshHops']),
            pathHops: switch (p['pathHops']) {
              final List<Object?> hops => [
                for (final hop in hops.whereType<Map<String, Object?>>())
                  (
                    from: _text(hop['from']),
                    to: _text(hop['to']),
                    protocol: _text(hop['protocol']),
                  ),
              ],
              _ => const <AckTierPathHop>[],
            },
            rttMillis: _double(p['rttMillis']),
            lossRate: _double(p['lossRate']),
            rxBytes: _count(p['rxBytes']),
            txBytes: _count(p['txBytes']),
          );
        }),
      ),
      _ => const <AckTierPeer>[],
    };
    return (
      daemonRunning: data['daemonRunning'] == true,
      state: _text(rawStatus['state']),
      networkAuthorized: rawStatus['networkAuthorized'] == true,
      selfName: _text(rawStatus['selfName']),
      ipv4: _text(rawStatus['ipv4']),
      ipv6: _text(rawStatus['ipv6']),
      tunName: _text(rawStatus['tunName']),
      revision: switch (rawStatus['revision']) {
        final int rev => rev,
        _ => null,
      },
      relayConnected: rawStatus['relayConnected'] == true,
      exitNode: _text(rawStatus['exitNode']),
      exitNodeState: _text(rawStatus['exitNodeState']),
      controlMapPath: _text(rawStatus['controlMapPath']),
      controlViaRelay: _text(rawStatus['controlViaRelay']),
      centerRelayRttMs: _count(rawStatus['centerRelayRttMs']),
      activeProtocols: _stringMap(rawStatus['activeProtocols']),
      transportListenErrors: _stringMap(rawStatus['transportListenErrors']),
      nat: (
        type: _text(natMap['type']),
        mapping: _text(natMap['mapping']),
        filtering: _text(natMap['filtering']),
        publicUdpAddr: _text(natMap['publicUdpAddr']),
      ),
      peers: peers,
    );
  }

  Future<AckTierPreferences> preferences() async => _parsePreferences(
    _object(
      await _transport.callManagement(ManagementRoute.getAckTierPreferences),
    ),
  );

  Future<AckTierPreferences> savePreferences({
    required String serverUrl,
    required String hostname,
    required String tlsCaFile,
    required bool allowInsecureHttp,
    required bool enableUpnp,
    required bool enableLanDiscovery,
    required String relayMode,
    required double relayMaxMbps,
  }) async => _parsePreferences(
    _object(
      await _transport.callManagement(
        ManagementRoute.putAckTierPreferences,
        body: {
          'server_url': serverUrl,
          'hostname': hostname,
          'tls_ca_file': tlsCaFile,
          'allow_insecure_http': allowInsecureHttp,
          'enable_upnp': enableUpnp,
          'enable_lan_discovery': enableLanDiscovery,
          'relay_mode': relayMode,
          'relay_max_mbps': relayMaxMbps,
        },
      ),
    ),
  );

  Future<void> saveTransportListeners(
    AckTierTransportListeners listeners,
  ) async {
    await _transport.callManagement(
      ManagementRoute.putAckTierTransportListeners,
      body: {
        'udp': listeners.udp,
        'hy2': listeners.hy2,
        'anytls': listeners.anytls,
        'tcp': listeners.tcp,
      },
    );
  }

  Future<void> deleteEnrollment() async {
    await _transport.callManagement(
      ManagementRoute.deleteAckTierEnrollment,
      body: {'confirm': true},
    );
  }

  Future<void> setPeerTransport({
    required String peer,
    required String protocol,
  }) async {
    await _transport.callManagement(
      ManagementRoute.putAckTierPeerTransport,
      body: {'peer': peer, 'protocol': protocol},
    );
  }

  Future<void> setPeerRelay(String peer, String relay) async {
    await _transport.callManagement(
      ManagementRoute.putAckTierPeerRelay,
      body: {'peer': peer, 'peerRelay': relay},
    );
  }

  Future<void> saveOwnerTrust(String content) async {
    final normalized = content.trim();
    final invalid = ApiException(strings.ackTierInvalidTrust);
    if (normalized.isEmpty ||
        utf8.encode(normalized).length > 64 * 1024) {
      throw invalid;
    }
    try {
      final decoded = jsonDecode(normalized);
      if (decoded is! Map<String, Object?>) throw invalid;
      final key = decoded['publicKey'];
      final ver = decoded['minimumVersion'];
      if (key is! String ||
          key.isEmpty ||
          ver is! int ||
          ver <= 0) {
        throw invalid;
      }
    } on FormatException {
      throw invalid;
    }
    await _transport.callManagement(
      ManagementRoute.putAckTierTrust,
      body: {'content': normalized},
    );
  }

  Future<AckTierPingResult> ping(String target) async {
    final data = _object(
      await _transport.callManagement(
        ManagementRoute.postAckTierPing,
        body: {'target': target},
      ),
    );
    return (
      targetName: _text(data['targetName']),
      targetIp: _text(data['targetIP']),
      rttMillis: _count(data['rttMillis']),
      via: _text(data['via']),
    );
  }

  Future<AckTierNetCheckResult> netcheck() async {
    final data = _object(
      await _transport.callManagement(ManagementRoute.postAckTierNetCheck),
    );
    final items = switch (data['candidates']) {
      final List<Object?> list => List<AckTierNetCheckCandidate>.unmodifiable(
        list.map((entry) {
          final m = _object(entry);
          return (
            protocol: _text(m['protocol'] ?? m['proto']),
            address: _text(m['address'] ?? m['addr']),
            source: _text(m['source']),
          );
        }),
      ),
      _ => const <AckTierNetCheckCandidate>[],
    };
    return (relayConnected: data['relayConnected'] == true, candidates: items);
  }

  Future<AckTierDnsResult> lookupDns(String name) async {
    final data = _object(
      await _transport.callManagement(
        ManagementRoute.getAckTierDns,
        query: {'name': name},
      ),
    );
    return (
      fqdn: _text(data['fqdn']),
      ipv4: _text(data['ipv4']),
      ipv6: _text(data['ipv6']),
    );
  }

  Future<void> notifyNetworkChange() async {
    await _transport.callManagement(ManagementRoute.postAckTierNetworkChange);
  }

  Future<String> logs({int limit = 140}) async {
    final data = _object(
      await _transport.callManagement(
        ManagementRoute.getAckTierLogs,
        query: {'limit': '$limit'},
      ),
    );
    return _text(data['logs']);
  }

  static AckTierPreferences _parsePreferences(Map<String, Object?> data) {
    final udpFallback = _text(data['udp_listen']);
    final rawListeners = switch (data['transport_listeners']) {
      final Map<String, Object?> map => (
        udp: _text(map['udp']),
        hy2: _text(map['hy2']),
        anytls: _text(map['anytls']),
        tcp: _text(map['tcp']),
      ),
      _ => (
        udp: udpFallback.isEmpty ? '0.0.0.0:0' : udpFallback,
        hy2: '',
        anytls: '',
        tcp: '',
      ),
    };
    return (
      serverUrl: _text(data['server_url']),
      hostname: _text(data['hostname']),
      udpListen: udpFallback,
      tlsCaFile: _text(data['tls_ca_file']),
      allowInsecureHttp: data['allow_insecure_http'] == true,
      enableUpnp: data['enable_upnp'] != false,
      enableLanDiscovery: data['enable_lan_discovery'] != false,
      relayMode: switch (_text(data['relay_mode'])) {
        'auto' => 'auto',
        'on' => 'on',
        _ => 'off',
      },
      relayMaxMbps: _double(data['relay_max_mbps']),
      ownerTrustConfigured: data['owner_trust_configured'] == true,
      listeners: rawListeners,
    );
  }
}

Map<String, String> _stringMap(Object? value) => switch (value) {
  final Map<String, Object?> map => {
    for (final entry in map.entries)
      if (entry.value is String && (entry.value as String).isNotEmpty)
        entry.key: entry.value! as String,
  },
  _ => const <String, String>{},
};

double _double(Object? value) => switch (value) {
  final num n => n.toDouble(),
  _ => 0.0,
};
