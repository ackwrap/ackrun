part of 'acktier_api.dart';

typedef AckTierPreferences = ({
  String serverUrl,
  String hostname,
  String tlsCaFile,
  bool allowInsecureHttp,
  bool enableUpnp,
  bool enableLanDiscovery,
  String relayMode,
  double relayMaxMbps,
  bool ownerTrustConfigured,
  tier.TransportListeners listeners,
});

bool _isDefaultRoute(String route) => RegExp(r'/0+$').hasMatch(route.trim());

List<String> _subnets(Object? routes) =>
    _strings(routes).where((route) => !_isDefaultRoute(route)).toList();

void _requireOk(Object? response) {
  if (response case {'ok': true}) return;
  throw _invalid;
}

extension AckTierApiLocal on AckTierApi {
  Future<AckTierStatus> resumeP2P() async {
    final data = _object(
      await _transport.callManagement(ManagementRoute.postAckTierP2PResume),
    );
    if (data['enabled'] != true) throw _invalid;
    return status();
  }

  Future<void> deleteP2P() async => _requireOk(
    await _transport.callManagement(
      ManagementRoute.deleteAckTierP2PEnrollment,
      body: {'confirm': true},
    ),
  );

  Future<AckTierStatus> restart() async => AckTierApi._status(
    await _transport.callManagement(ManagementRoute.postAckTierRestart),
  );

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

  Future<void> saveTransportListeners(tier.TransportListeners listeners) async {
    _requireOk(
      await _transport.callManagement(
        ManagementRoute.putAckTierTransportListeners,
        body: listeners.toJson(),
      ),
    );
  }

  Future<void> deleteEnrollment() async {
    final result = await _transport.callManagement(
      ManagementRoute.deleteAckTierEnrollment,
      body: {'confirm': true},
    );
    _requireOk(result);
  }

  Future<void> saveOwnerTrust(String content) async {
    _requireOk(
      await _transport.callManagement(
        ManagementRoute.putAckTierTrust,
        body: {'content': validateOwnerTrust(content)},
      ),
    );
  }

  static String validateOwnerTrust(String content) {
    final normalized = content.trim();
    final invalid = ApiException(strings.ackTierInvalidTrust);
    if (normalized.isEmpty || utf8.encode(normalized).length > 64 * 1024) {
      throw invalid;
    }
    try {
      final decoded = jsonDecode(normalized);
      const fields = {'publicKey', 'minimumVersion', 'overlay'};
      const pools = {'ipv4Pool', 'ipv6Pool', 'ipv4LastSubnet'};
      if (decoded is! Map<String, Object?> ||
          !decoded.keys.every(fields.contains)) {
        throw invalid;
      }
      final overlay = decoded['overlay'];
      if (overlay != null &&
          (overlay is! Map<String, Object?> ||
              !overlay.keys.every(pools.contains) ||
              !overlay.values.every((value) => value is String))) {
        throw invalid;
      }
      final key = decoded['publicKey'];
      final ver = decoded['minimumVersion'];
      if (key is! String ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(key) ||
          key == '0' * 64 ||
          ver is! int ||
          ver <= 0) {
        throw invalid;
      }
      return normalized;
    } on FormatException {
      throw invalid;
    }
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
    final udp = _text(data['udp_listen']);
    final listeners = switch (data['transport_listeners']) {
      final tier.Json map => tier.TransportListeners.fromJson(map),
      _ => tier.TransportListeners(
        udp: udp.isEmpty ? tier.TransportListeners.automaticAddress : udp,
      ),
    };
    return (
      serverUrl: _text(data['server_url']),
      hostname: _text(data['hostname']),
      tlsCaFile: _text(data['tls_ca_file']),
      allowInsecureHttp: data['allow_insecure_http'] == true,
      enableUpnp: data['enable_upnp'] != false,
      enableLanDiscovery: data['enable_lan_discovery'] != false,
      relayMode: switch (data['relay_mode']) {
        'auto' => 'auto',
        'on' => 'on',
        _ => 'off',
      },
      relayMaxMbps: (data['relay_max_mbps'] as num?)?.toDouble() ?? 0,
      ownerTrustConfigured: data['owner_trust_configured'] == true,
      listeners: listeners,
    );
  }
}
