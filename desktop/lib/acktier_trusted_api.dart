part of 'acktier_api.dart';

typedef AckTierTrustedNodeStatus = ({
  bool supported,
  bool paired,
  String versionText,
  int version,
  DateTime? expiresAt,
  String serverUrl,
  tier.Json? policy,
  tier.Json? trust,
  String? trustJson,
});

typedef AckTierP2PPolicySnapshot = ({
  String networkId,
  int version,
  String versionText,
  DateTime? expiresAt,
  tier.Json policy,
});

const AckTierTrustedNodeStatus _unsupportedTrustedNodeStatus = (
  supported: false,
  paired: false,
  versionText: '',
  version: 0,
  expiresAt: null,
  serverUrl: '',
  policy: null,
  trust: null,
  trustJson: null,
);

tier.Json _emptyMeshPolicy() => <String, dynamic>{
  'members': <dynamic>[],
  'acl': <String, dynamic>{
    'groups': <String, dynamic>{},
    'hosts': <String, dynamic>{},
    'acls': <dynamic>[],
  },
  'dns': <String, dynamic>{
    'enableMagicDNS': false,
    'magicDNSSuffix': '',
    'nameservers': <dynamic>[],
  },
};

extension AckTierApiTrusted on AckTierApi {
  Future<AckTierTrustedNodeStatus> trustedNodeStatus() async {
    try {
      final raw = await _transport.callManagement(
        ManagementRoute.getAckTierTrustedNode,
      );
      if (raw is! Map<String, Object?>) return _unsupportedTrustedNodeStatus;
      final supported = raw['supported'] == true;
      if (!supported) return _unsupportedTrustedNodeStatus;
      final paired = raw['paired'] == true;
      var versionText = _text(raw['versionText']).trim();
      final rawVer = raw['version'];
      if (versionText.isEmpty && rawVer is int && rawVer > 0) {
        versionText = '$rawVer';
      }
      final parsedVersion =
          int.tryParse(versionText) ?? (rawVer is num ? rawVer.toInt() : 0);
      final policy = switch (raw['policy']) {
        final Map<String, Object?> map => map,
        _ => null,
      };
      final trust = switch (raw['trust']) {
        final Map<String, Object?> map => map,
        _ => null,
      };
      return (
        supported: true,
        paired: paired,
        versionText: versionText,
        version: parsedVersion,
        expiresAt: _date(raw['expiresAt']),
        serverUrl: _text(raw['serverUrl']),
        policy: policy,
        trust: trust,
        trustJson: trust == null ? null : jsonEncode(trust),
      );
    } on ApiException catch (error) {
      if (error.statusCode == HttpStatus.notFound ||
          error.statusCode == HttpStatus.forbidden ||
          error.statusCode == HttpStatus.notImplemented ||
          error.code == 'ACKTIER_TRUSTED_NODE_FORBIDDEN' ||
          error.code == 'ACKTIER_UNSUPPORTED') {
        return _unsupportedTrustedNodeStatus;
      }
      rethrow;
    }
  }

  Future<void> pairTrustedNode({
    required String serverUrl,
    required String code,
  }) async {
    _requireOk(
      await _transport.callManagement(
        ManagementRoute.postAckTierTrustedNodePair,
        body: {'serverUrl': serverUrl.trim(), 'code': code.trim()},
      ),
    );
  }

  Future<void> publishTrustedNodePolicy({
    required String source,
    required int validForHours,
    required String expectedVersion,
  }) async {
    final text = _sourceText(source);
    final invalid = ApiException(strings.ackTierInvalidPolicy);
    if (utf8.encode(text).length > ackTierPolicyFileLimit) throw invalid;
    final parsed = _parseSource(text, invalid);
    if (parsed['acl'] is! Map<String, Object?>) throw invalid;
    final body = ManagementJsonSource(
      '{"policy":$text,"validFor":"${validForHours}h","expectedVersion":${jsonEncode(expectedVersion)}}',
    );
    _requireOk(
      await _transport.callManagement(
        ManagementRoute.putAckTierTrustedNodePolicy,
        body: body,
      ),
    );
  }

  Future<tier.Json> prepareTrustedNodeMember({
    required String nodeKey,
    required String name,
    required tier.Json policy,
  }) async {
    final data = _object(
      await _transport.callManagement(
        ManagementRoute.postAckTierTrustedNodeMembersPrepare,
        body: {'nodeKey': nodeKey, 'name': name, 'policy': policy},
      ),
    );
    _requireOk(data);
    return _object(data['member']);
  }

  Future<void> renewTrustedNode({required int validForHours}) async {
    _requireOk(
      await _transport.callManagement(
        ManagementRoute.postAckTierTrustedNodeRenew,
        body: {'validFor': '${validForHours}h'},
      ),
    );
  }

  Future<List<tier.Json>> trustedNodeRequests() async {
    final data = _object(
      await _transport.callManagement(
        ManagementRoute.getAckTierTrustedNodeRequests,
      ),
    );
    _requireOk(data);
    return _objects(data['items']);
  }

  Future<void> rejectTrustedNodeRequest(String nodeKey) async {
    _requireOk(
      await _transport.callManagement(
        ManagementRoute.deleteAckTierTrustedNodeRequest,
        path: {'key': nodeKey.trim()},
      ),
    );
  }

  Future<List<tier.Json>> trustedNodeNodes() async {
    try {
      final data = _object(
        await _transport.callManagement(
          ManagementRoute.getAckTierTrustedNodeNodes,
        ),
      );
      _requireOk(data);
      return _objects(data['items']);
    } on ApiException catch (error) {
      if (error.statusCode == HttpStatus.notFound) return const [];
      rethrow;
    }
  }

  Future<List<tier.Json>> trustedNodeKeys() async {
    final data = _object(
      await _transport.callManagement(
        ManagementRoute.getAckTierTrustedNodeKeys,
      ),
    );
    _requireOk(data);
    return _objects(data['items']);
  }

  Future<tier.Json> createTrustedNodeKey({
    required String label,
    required int ttlHours,
    required bool reusable,
  }) async {
    final data = _object(
      await _transport.callManagement(
        ManagementRoute.postAckTierTrustedNodeKeys,
        body: {'label': label, 'reusable': reusable, 'ttlHours': ttlHours},
      ),
    );
    _requireOk(data);
    return _object(data['key']);
  }

  Future<void> revokeTrustedNodeKey(String id) async {
    _requireOk(
      await _transport.callManagement(
        ManagementRoute.postAckTierTrustedNodeKeysRevoke,
        body: {'id': id.trim()},
      ),
    );
  }

  Future<AckTierP2PPolicySnapshot> p2pPolicy() async {
    final data = _object(
      await _transport.callManagement(ManagementRoute.getAckTierP2PPolicy),
    );
    final rawVersion = data['version'];
    var versionText = _text(data['versionText']).trim();
    final version =
        (rawVersion is num ? rawVersion.toInt() : null) ??
        int.tryParse(versionText) ??
        0;
    if (versionText.isEmpty && version > 0) versionText = '$version';
    final policy = switch (data['policy']) {
      final Map<String, Object?> map => map,
      _ => _emptyMeshPolicy(),
    };
    return (
      networkId: _text(data['networkId']),
      version: version,
      versionText: versionText,
      expiresAt: _date(data['expiresAt']),
      policy: policy,
    );
  }

  Future<tier.Json> publishP2PPolicy({
    required Map<String, dynamic> policy,
    required String networkId,
    required String expectedVersion,
  }) async {
    final source = AckTierPolicySource.fromJson(policy);
    if (source.members.any(
      (member) => _strings(member['routes']).any(_isDefaultRoute),
    )) {
      throw ApiException(strings.ackTierSubnetOnly);
    }
    return _object(
      await _transport.callManagement(
        ManagementRoute.putAckTierP2PPolicy,
        body: {
          'policy': policy,
          'networkId': networkId.trim(),
          'expectedVersion': expectedVersion.trim(),
        },
      ),
    );
  }
}

class AckwrapTrustedNodeDriver implements tier.TrustedNodeValidityDriver {
  AckwrapTrustedNodeDriver(
    this._api, {
    required String initialServerUrl,
    String initialVersionText = '',
  }) : _serverUrl = initialServerUrl,
       _lastVersionText = initialVersionText;

  final AckTierApi _api;
  String _serverUrl;
  String _lastVersionText;

  @override
  Uri get center => Uri.tryParse(_serverUrl) ?? Uri();

  @override
  String get directory => 'ackwrap-trusted-node';

  Future<T> _guard<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on ApiException catch (error) {
      throw tier.AppFailure('ackwrap', error.message);
    }
  }

  @override
  Future<void> pair(String code) =>
      _guard(() => _api.pairTrustedNode(serverUrl: _serverUrl, code: code));

  @override
  Future<List<tier.Json>> list(String name) => _guard(
    () => switch (name) {
      'requests' => _api.trustedNodeRequests(),
      'nodes' => _api.trustedNodeNodes(),
      'key-list' => _api.trustedNodeKeys(),
      _ => throw ArgumentError.value(name, 'name'),
    },
  );

  @override
  Future<tier.Json> createKey(String label, int hours, bool reusable) => _guard(
    () => _api.createTrustedNodeKey(
      label: label,
      ttlHours: hours,
      reusable: reusable,
    ),
  );

  @override
  Future<void> revokeKey(String id) =>
      _guard(() => _api.revokeTrustedNodeKey(id));

  @override
  Future<void> rejectRequest(String nodeKey) =>
      _guard(() => _api.rejectTrustedNodeRequest(nodeKey));

  @override
  Future<tier.Json> prepareMember(
    tier.Json draft,
    String nodeKey,
    String name,
  ) => _guard(
    () => _api.prepareTrustedNodeMember(
      nodeKey: nodeKey,
      name: name,
      policy: draft,
    ),
  );

  @override
  Future<String> apply(
    String source, {
    int? expectedVersion,
    int? validForHours,
  }) => _guard(() async {
    final hours = validForHours != null && validForHours > 0
        ? validForHours
        : 168;
    final verText =
        _lastVersionText.isNotEmpty &&
            _lastVersionText != '0' &&
            (expectedVersion == null ||
                expectedVersion <= 0 ||
                '$expectedVersion' == _lastVersionText ||
                int.tryParse(_lastVersionText) == null)
        ? _lastVersionText
        : (expectedVersion != null && expectedVersion > 0
              ? '$expectedVersion'
              : '1');
    await _api.publishTrustedNodePolicy(
      source: source,
      validForHours: hours,
      expectedVersion: verText,
    );
    return '';
  });

  @override
  Future<String> renew({int? validForHours}) => _guard(() async {
    final hours = validForHours != null && validForHours > 0
        ? validForHours
        : 168;
    await _api.renewTrustedNode(validForHours: hours);
    return '';
  });

  @override
  Future<tier.TrustedSignerSnapshot?> inspect() => _guard(() async {
    final snap = await _api.trustedNodeStatus();
    if (!snap.supported || !snap.paired) return null;
    _lastVersionText = snap.versionText;
    if (snap.serverUrl.isNotEmpty) _serverUrl = snap.serverUrl;
    final version = snap.version > 0
        ? snap.version
        : (snap.versionText.isNotEmpty && snap.versionText != '0' ? 1 : 0);
    return tier.TrustedSignerSnapshot(
      version: version,
      publicKey: snap.trust?['publicKey'] as String?,
      centerUrl: snap.serverUrl.isEmpty ? null : snap.serverUrl,
      expiresAt: snap.expiresAt?.toLocal(),
      trustJson: snap.trustJson,
      policy: snap.policy,
    );
  });
}
