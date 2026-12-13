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

/// Only the ACL may be round-tripped from this decoded view. Member IDs in
/// the original policy can exceed the native integer range.
class AckTierPolicySource {
  factory AckTierPolicySource.fromJson(tier.Json policy) =>
      AckTierPolicySource._({
        ...policy,
        'members': policy['members'] is List ? policy['members'] : const [],
        'acl': policy['acl'] is Map<String, Object?>
            ? policy['acl']
            : <String, Object?>{
                'groups': <String, Object?>{},
                'hosts': <String, Object?>{},
                'acls': <Object?>[],
              },
      });

  AckTierPolicySource._(this.policy)
    : acl = _object(policy['acl']),
      members = _objects(policy['members']);

  final tier.Json policy, acl;
  final List<tier.Json> members;
  late final rules = _objects(acl['acls']);
  late final groups = {
    for (final entry in _object(
      acl['groups'] ?? const <String, dynamic>{},
    ).entries)
      entry.key: _strings(entry.value),
  };
  late final hosts = {
    for (final entry in _object(
      acl['hosts'] ?? const <String, dynamic>{},
    ).entries)
      entry.key: _requiredString(entry.value),
  };

  late final visibleGroups = <String, List<String>>{
    for (final entry in groups.entries)
      entry.key: entry.value.where((v) => !_hidden(v)).toList(),
  };

  late final visibleHosts = <String, String>{
    for (final entry in hosts.entries)
      if (!_isDefaultRoute(entry.value)) entry.key: entry.value,
  };

  List<String> mergeGroupMembers(String name, List<String> visible) => [
    ...visible,
    ...?groups[name]?.where(_hidden),
  ];

  bool isHiddenHostAlias(String alias) => _isDefaultRoute(hosts[alias] ?? '');

  /// Preserves hidden default-route / internet selectors when editing or
  /// deleting a visible rule slice.
  void replaceRule(List<tier.Json> targetRules, int index, tier.Json? edited) {
    final original = targetRules[index];
    final retained = <tier.Json>[];
    var remaining = original;
    for (final field in ['src', 'dst']) {
      final values = _strings(original[field]);
      final hidden = values.where(_hidden).toList();
      if (hidden.isEmpty) continue;
      retained.add({...remaining, field: hidden});
      remaining = {
        ...remaining,
        field: values.where((s) => !_hidden(s)).toList(),
      };
    }
    targetRules.replaceRange(index, index + 1, [...retained, ?edited]);
  }

  AckTierPolicySource editAcl(void Function(tier.Json) edit) {
    final next = <String, dynamic>{
      ...policy,
      'acl': jsonDecode(jsonEncode(acl)),
    };
    edit(next);
    return AckTierPolicySource._(next);
  }

  // The embedded editor filters its own selectors. The host also renders
  // read-only rules, header counts and source previews outside the editor.
  static final _hiddenSelector = RegExp(
    r'^(?:autogroup:internet|\[?(?:0\.0\.0\.0|::)/0+\]?)(?::|$)',
    caseSensitive: false,
  );

  bool _hidden(String token) {
    final target = token.trim();
    return _hiddenSelector.hasMatch(target) ||
        _isDefaultRoute(hosts[target.split(':').first] ?? '');
  }

  late final visibleHostCount = hosts.values
      .where((v) => !_isDefaultRoute(v))
      .length;
  late final visibleRules = <(int, tier.Json)>[
    for (final (index, rule) in rules.indexed)
      if (_visibleRule(rule) case final visible?) (index, visible),
  ];

  tier.Json? _visibleRule(tier.Json rule) {
    var visible = rule;
    for (final field in ['src', 'dst']) {
      final values = _strings(rule[field]);
      final kept = values.where((value) => !_hidden(value)).toList();
      if (kept.length == values.length) continue;
      if (kept.isEmpty) return null;
      visible = {...visible, field: kept};
    }
    return visible;
  }

  late final hasHiddenSettings =
      visibleHostCount != hosts.length ||
      groups.values.any((values) => values.any(_hidden)) ||
      visibleRules.length != rules.length ||
      visibleRules.any((entry) => !identical(entry.$2, rules[entry.$1])) ||
      members.any((member) => _strings(member['routes']).any(_isDefaultRoute));
}

class AckTierDraft {
  factory AckTierDraft._(Map<String, Object?> data) {
    final draft = _object(data['draft']);
    final policy = AckTierPolicySource._(_object(draft['policy']));
    return AckTierDraft._parsed(
      AckTierDraftInfo._(draft),
      _requiredString(data['policyJSON']),
      List.unmodifiable(
        policy.members.map(
          (member) => (
            key: _requiredString(member['nodeKey']),
            name: _text(member['name']),
            ipv4: _text(member['ipv4']),
            ipv6: _text(member['ipv6']),
            tags: _strings(member['tags']),
            routes: _subnets(member['routes']),
          ),
        ),
      ),
      policy,
      AckTierPolicyAnalysis._(_object(data['analysis'])),
    );
  }

  AckTierDraft._parsed(
    this.info,
    this.source,
    this.members,
    this.view,
    this.analysis,
  );

  final AckTierDraftInfo info;
  final String source;
  final List<AckTierMember> members;
  final AckTierPolicySource view;
  final AckTierPolicyAnalysis analysis;

  Map<String, Object?> get dnsStun => {
    for (final key in ['dns', 'stunAddr', 'stunAltAddr'])
      if (view.policy.containsKey(key)) key: view.policy[key],
  };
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
  bool get isExpired => expired || expiresAt?.isBefore(DateTime.now()) == true;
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
      review = AckTierPolicyReview._(data) {
    if (data case {
      'hasActive': true,
      'policySourceAvailable': true,
      'policy': final Map<String, Object?> policy,
    }) {
      source = policy['acl'] == null ? null : AckTierPolicySource._(policy);
    } else {
      source = null;
    }
  }

  final bool hasActive;
  final AckTierAuthorization? authorization;
  final AckTierPolicyReview review;
  late final AckTierPolicySource? source;

  // Only a matching source has the original selectors and rule order.
  List<(int, tier.Json)> get rules =>
      source?.visibleRules ?? review.rules.indexed.toList();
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
