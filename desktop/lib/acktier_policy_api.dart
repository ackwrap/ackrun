part of 'acktier_api.dart';

const ackTierPolicyFileLimit = 512 * 1024;
const ackTierAuthorizationFileLimit = 1024 * 1024;

class AckTierSignedAuthorization {
  AckTierSignedAuthorization.fromSource(String source)
    : _body = _authorization(source);

  final ManagementJsonSource _body;

  static ManagementJsonSource _authorization(String source) {
    final text = _sourceText(source);
    final invalid = ApiException(strings.ackTierInvalidAuthorization);
    if (utf8.encode(text).length > ackTierAuthorizationFileLimit) throw invalid;
    final data = _parseSource(text, invalid);
    if (data
        case {
          'payload': final String payload,
          'signature': final String signature,
        }
        when data.length == 2 && payload.isNotEmpty && signature.isNotEmpty) {
      return ManagementJsonSource(text);
    }
    throw invalid;
  }
}

class AckTierPolicyApi {
  const AckTierPolicyApi._(this._transport);

  final AckwrapApi _transport;

  Future<AckTierActivePolicy> active() async => AckTierActivePolicy._(
    _object(
      await _transport.callManagement(ManagementRoute.getAckTierPolicyActive),
    ),
  );

  Future<List<AckTierDraftInfo>> drafts() async => List.unmodifiable(
    _objects(
      await _transport.callManagement(ManagementRoute.getAckTierPolicyDrafts),
    ).map(AckTierDraftInfo._),
  );

  Future<AckTierDraft> draft(String id) async => _draft(
    await _transport.callManagement(
      ManagementRoute.getAckTierPolicyDraft,
      path: {'id': id},
    ),
    expectedId: id,
  );

  Future<AckTierDraft> create({
    required String name,
    required String note,
    required bool fromActive,
    String? source,
  }) async {
    final fields = {'name': name, 'note': note, 'fromActive': fromActive};
    return _draft(
      await _transport.callManagement(
        ManagementRoute.postAckTierPolicyDrafts,
        body: source == null ? fields : _policyBody(source, fields),
      ),
    );
  }

  Future<AckTierPolicyAnalysis> validate(String source) async =>
      AckTierPolicyAnalysis._(
        _object(
          await _transport.callManagement(
            ManagementRoute.postAckTierPolicyValidate,
            body: _policyBody(source),
          ),
        ),
      );

  Future<AckTierDraft> update(
    AckTierDraftInfo original, {
    required String name,
    required String note,
    required bool rebase,
    required String source,
  }) => _mutate(
    ManagementRoute.putAckTierPolicyDraft,
    original,
    _policyBody(source, {'name': name, 'note': note, 'rebase': rebase}),
  );

  Future<AckTierDraft> saveAcl(
    AckTierDraftInfo original,
    Map<String, Object?> acl,
  ) => _mutate(ManagementRoute.postAckTierPolicyAcl, original, acl);

  Future<AckTierDraft> addMember(
    AckTierDraftInfo original, {
    required String nodeKey,
    required String name,
    required String ipv4,
    required String ipv6,
    required List<String> tags,
    required List<String> routes,
  }) async {
    if (routes.any(_isDefaultRoute)) {
      throw ApiException(strings.ackTierSubnetOnly);
    }
    return _mutate(ManagementRoute.postAckTierPolicyMember, original, {
      'nodeKey': nodeKey,
      'name': name,
      'ipv4': ipv4,
      'ipv6': ipv6,
      'tags': tags,
      'routes': routes,
    });
  }

  Future<AckTierDraft> removeMember(
    AckTierDraftInfo original,
    String nodeKey,
  ) => _mutate(
    ManagementRoute.deleteAckTierPolicyMember,
    original,
    null,
    nodeKey: nodeKey,
  );

  Future<AckTierDraft> _mutate(
    ManagementRoute route,
    AckTierDraftInfo original,
    Object? body, {
    String? nodeKey,
  }) async => _draft(
    await _transport.callManagement(
      route,
      path: {'id': original.id, 'key': ?nodeKey},
      query: {'revision': original.revision},
      body: body,
    ),
    expectedId: original.id,
  );

  Future<void> delete(AckTierDraftInfo original) async {
    final data = await _transport.callManagement(
      ManagementRoute.deleteAckTierPolicyDraft,
      path: {'id': original.id},
      query: {'revision': original.revision},
    );
    if (data case {'ok': true}) return;
    throw _invalid;
  }

  Future<Uint8List> export(AckTierDraftInfo original) async {
    final result = await _transport.readManagementContent(
      ManagementRoute.getAckTierPolicyExport,
      path: {'id': original.id},
      query: {'revision': original.revision},
    );
    if (result.mediaType != 'application/json' || result.bytes.isEmpty) {
      throw _invalid;
    }
    return result.bytes;
  }

  Future<AckTierAuthorization?> currentAuthorization() async {
    final data = _object(
      await _transport.callManagement(ManagementRoute.getAckTierAuthorization),
    );
    if (data['version'] == null) return null;
    return AckTierAuthorization._(data, dateKey: 'expires_at');
  }

  Future<AckTierPublicationPreview> preview(
    AckTierSignedAuthorization file,
  ) async => AckTierPublicationPreview._(
    _object(
      await _transport.callManagement(
        ManagementRoute.postAckTierPolicyPreview,
        body: file._body,
      ),
    ),
  );

  Future<({String version, bool idempotent})> publish(
    AckTierSignedAuthorization file,
  ) async {
    final data = _object(
      await _transport.callManagement(
        ManagementRoute.postAckTierPolicyPublish,
        body: file._body,
      ),
    );
    return (
      version: _requiredString(data['version']),
      idempotent: data['idempotent'] == true,
    );
  }

  Future<List<AckTierPublication>> history() async => List.unmodifiable(
    _objects(
      await _transport.callManagement(ManagementRoute.getAckTierPolicyHistory),
    ).map(AckTierPublication._),
  );

  Future<AckTierPolicyReview> version(String version) async =>
      AckTierPolicyReview._(
        _object(
          await _transport.callManagement(
            ManagementRoute.getAckTierPolicyVersion,
            path: {'version': version},
          ),
        ),
      );

  static AckTierDraft _draft(Object? value, {String? expectedId}) {
    final result = AckTierDraft._(_object(value));
    if (expectedId != null && result.info.id != expectedId) throw _invalid;
    return result;
  }

  static ManagementJsonSource _policyBody(
    String source, [
    Map<String, Object?>? fields,
  ]) {
    final text = _sourceText(source);
    final invalid = ApiException(strings.ackTierInvalidPolicy);
    if (utf8.encode(text).length > ackTierPolicyFileLimit) throw invalid;
    final data = _parseSource(text, invalid);
    const allowed = {'members', 'acl', 'dns', 'stunAddr', 'stunAltAddr'};
    if (!data.containsKey('members') ||
        data['acl'] is! Map<String, Object?> ||
        data.keys.any((key) => !allowed.contains(key))) {
      throw invalid;
    }
    if (data['members'] case final List<Object?> members) {
      for (final member in members) {
        if (member case {'routes': final List<Object?> routes}) {
          if (routes.whereType<String>().any(_isDefaultRoute)) {
            throw ApiException(strings.ackTierSubnetOnly);
          }
        }
      }
    }
    // Inspect the shape, but never re-encode the policy. A member uint64 can
    // exceed even the native Dart int range and decode as a rounded double.
    if (fields == null) return ManagementJsonSource('{"policy":$text}');
    return ManagementJsonSource(
      '{"policy":$text,${jsonEncode(fields).substring(1)}',
    );
  }
}

String _sourceText(String source) =>
    (source.startsWith('\uFEFF') ? source.substring(1) : source).trim();

Map<String, Object?> _parseSource(String source, ApiException invalid) {
  try {
    final decoded = jsonDecode(source);
    if (decoded is Map<String, Object?>) return decoded;
  } on FormatException {
    // Do not include the original document in an error.
  }
  throw invalid;
}
