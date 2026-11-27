part of 'acktier_api.dart';

class AckTierDraftInfo {
  AckTierDraftInfo._(Map<String, Object?> data)
    : id = _requiredString(data['id']),
      revision = _requiredString(data['updatedAt']),
      name = _text(data['name']),
      note = _text(data['note']),
      baseVersion = switch (data['baseVersion']) {
        final int version when version > 0 => '$version',
        final String version when version != '0' => version,
        // Older center responses encode uint64 as JSON numbers. Dart may
        // decode versions above the native int range as imprecise doubles.
        final double version when version > 0 => null,
        _ => '',
      };

  final String id, revision, name, note;
  final String? baseVersion;
}

typedef AckTierMember = ({
  String key,
  String name,
  String ipv4,
  String ipv6,
  List<String> tags,
  List<String> routes,
});

class AckTierDraft {
  factory AckTierDraft._(Map<String, Object?> data) {
    final draft = _object(data['draft']);
    final policy = _object(draft['policy']);
    return AckTierDraft._parsed(
      AckTierDraftInfo._(draft),
      _requiredString(data['policyJSON']),
      List.unmodifiable(
        _objects(policy['members']).map(
          (member) => (
            key: _requiredString(member['nodeKey']),
            name: _text(member['name']),
            ipv4: _text(member['ipv4']),
            ipv6: _text(member['ipv6']),
            tags: _strings(member['tags']),
            routes: _strings(member['routes']),
          ),
        ),
      ),
      Map.unmodifiable(_object(policy['acl'])),
      AckTierPolicyAnalysis._(_object(data['analysis'])),
    );
  }

  AckTierDraft._parsed(
    this.info,
    this.source,
    this.members,
    this.acl,
    this.analysis,
  );

  final AckTierDraftInfo info;
  final String source;
  final List<AckTierMember> members;
  final Map<String, Object?> acl;
  final AckTierPolicyAnalysis analysis;

  List<Map<String, Object?>> get rules => _objects(acl['acls']);
}

class AckTierAuthorization {
  AckTierAuthorization._(
    Map<String, Object?> data, {
    String dateKey = 'expiresAt',
  }) : version = _requiredString(data['version']),
       expiresAt = _date(data[dateKey]),
       expired = data['expired'] == true;

  final String version;
  final DateTime? expiresAt;
  final bool expired;
}

class AckTierPublication {
  AckTierPublication._(Map<String, Object?> data)
    : authorization = AckTierAuthorization._(data),
      publishedAt = _date(data['publishedAt']),
      active = data['active'] == true,
      members = _count(data['members']),
      rules = _count(data['rules']);

  final AckTierAuthorization authorization;
  final DateTime? publishedAt;
  final bool active;
  final int members, rules;
}

class AckTierPolicyReview {
  AckTierPolicyReview._(Map<String, Object?> data)
    : issues = _objects(data['issues']),
      rules = _objects(data['rules']),
      diff = data['diff'] == null
          ? null
          : AckTierPolicyDiff._(_object(data['diff']));

  final List<Map<String, Object?>> issues, rules;
  final AckTierPolicyDiff? diff;
}

class AckTierPolicyDiff {
  AckTierPolicyDiff._(Map<String, Object?> data)
    : added = _objects(data['added']),
      removed = _objects(data['removed']),
      changed = _objects(data['changed']),
      rulesBefore = _count(data['rulesBefore']),
      rulesAfter = _count(data['rulesAfter']),
      rulesSame = data['rulesSame'] == true,
      dnsChanged = data['dnsChanged'] == true,
      stunChanged = data['stunChanged'] == true;

  final List<Map<String, Object?>> added, removed, changed;
  final int rulesBefore, rulesAfter;
  final bool rulesSame, dnsChanged, stunChanged;
}

class AckTierActivePolicy {
  AckTierActivePolicy._(Map<String, Object?> data)
    : hasActive = data['hasActive'] == true,
      authorization = _authorization(data),
      review = AckTierPolicyReview._(data);

  final bool hasActive;
  final AckTierAuthorization? authorization;
  final AckTierPolicyReview review;
}

class AckTierPolicyAnalysis {
  AckTierPolicyAnalysis._(Map<String, Object?> data)
    : valid = data['valid'] == true,
      baseStale = data['baseStale'] == true,
      review = AckTierPolicyReview._(data);

  final bool valid, baseStale;
  final AckTierPolicyReview review;
}

class AckTierPublicationPreview {
  AckTierPublicationPreview._(Map<String, Object?> data)
    : valid = data['valid'] == true,
      idempotent = data['idempotent'] == true,
      reason = _text(data['reason']),
      authorization = _authorization(data),
      review = AckTierPolicyReview._(data);

  final bool valid, idempotent;
  final String reason;
  final AckTierAuthorization? authorization;
  final AckTierPolicyReview review;
}

AckTierAuthorization? _authorization(Map<String, Object?> data) =>
    data['authorization'] == null
    ? null
    : AckTierAuthorization._(_object(data['authorization']));
