part of 'routing_api.dart';

class RuleStrategyEdit {
  const RuleStrategyEdit._(this._rule, this._collection, this.options);

  final DesktopRouteRule _rule;
  final _RuleStrategyCollection? _collection;
  final RuleReferenceOptions options;

  String get name => libraryDisplayLabel(_rule.name, strings.bindingRules);
  bool get devicePolicy => _rule.isDeviceRule;
  RuleReferenceStrategy? get values => _collection?.values;
}

extension RuleStrategyApi on RoutingApi {
  Future<RuleStrategyEdit> loadRuleStrategy(DesktopRouteRule rule) async {
    if (!rule.canEditStrategy) throw const RouteRuleChanged();
    final (collection, options) = await (
      _readRuleStrategy(rule),
      _loadRuleReferenceOptions(
        devicePolicy: rule.isDeviceRule,
        includeEmpty: true,
      ),
    ).wait;
    return RuleStrategyEdit._(rule, collection, options);
  }

  Future<void> saveRuleStrategy(
    RuleStrategyEdit edit,
    RuleReferenceStrategy draft, {
    bool Function()? isCurrent,
  }) async {
    if (isCurrent?.call() == false) throw const RouteRuleChanged();
    final original = edit._collection, rule = edit._rule;
    final body = _ruleStrategyBody(
      rule.name,
      draft,
      edit.options,
      ruleId: rule.id,
      devicePolicy: edit.devicePolicy,
      // An already referenced group can be empty, disabled, or no longer
      // visible in the chooser. Do not silently drop it on unrelated edits.
      currentGroupIds: original?.values.groupIds ?? const {},
    );
    final current = await _readRuleStrategy(rule);
    if (isCurrent?.call() == false ||
        original?.id != current?.id ||
        (original != null &&
            !_sameStrategyFields(original.fields, current!.fields))) {
      throw const RouteRuleChanged();
    }

    final int collectionId;
    if (current == null) {
      const route = ManagementRoute.postCollections;
      final response = await _request(
        route.method,
        route.bind(const {}),
        body: body,
      );
      if (response case {
        'id': final int id,
        'route_rule_id': final int bound,
      } when id > 0 && bound == rule.id) {
        collectionId = id;
      } else {
        throw const RouteRuleWriteUnconfirmed();
      }
    } else {
      const route = ManagementRoute.putCollectionsById;
      collectionId = current.id;
      final response = await _request(
        route.method,
        route.bind({'id': '$collectionId'}),
        body: body,
      );
      if (response is! Map<String, Object?> || response['success'] != true) {
        throw const RouteRuleWriteUnconfirmed();
      }
    }
    if (isCurrent?.call() == false) throw const RouteRuleChanged();
    final _RuleStrategyCollection? saved;
    try {
      saved = await _readRuleStrategy(rule);
    } catch (_) {
      throw const RouteRuleWriteUnconfirmed();
    }
    if (saved == null ||
        saved.id != collectionId ||
        !_sameStrategyFields(body, saved.fields, normalizedTestUrl: true)) {
      throw const RouteRuleWriteUnconfirmed();
    }
  }

  Future<_RuleStrategyCollection?> _readRuleStrategy(
    DesktopRouteRule rule,
  ) async {
    const route = ManagementRoute.getRulesStrategies;
    final data = await _request(route.method, route.bind(const {}));
    if (data is! List<Object?>) throw RoutingApi._invalidResponse;
    final matches = data.whereType<Map<String, Object?>>().where(
      (row) => row['rule_id'] == rule.id,
    );
    if (matches.length != 1) throw const RouteRuleChanged();
    final row = matches.single;
    final devicePolicy = row['device_policy'] ?? false;
    if (row['kind'] != 'proxy' ||
        row['read_only'] != false ||
        row['name'] != rule.name ||
        devicePolicy != rule.isDeviceRule) {
      throw const RouteRuleChanged();
    }
    final collection = row['collection'];
    return collection == null
        ? null
        : _RuleStrategyCollection.parse(collection, rule.id);
  }
}

class _RuleStrategyCollection {
  const _RuleStrategyCollection(this.id, this.fields, this.values);

  final int id;
  final Map<String, Object?> fields;
  final RuleReferenceStrategy values;

  static _RuleStrategyCollection parse(Object data, int ruleId) {
    if (data case {
      'id': final int id,
      'name': final String name,
      'route_rule_id': final int binding,
      'type': final String type,
      'source_type': final String sourceType,
      // Unlike PUT, Go sends the stored JSON string for referenced_group_ids.
      'referenced_group_ids': final String groupJson,
      'enabled': final bool enabled,
      'tolerance': final int tolerance,
      'test_url': final String testUrl,
      'test_interval': final int testInterval,
    } when id > 0 && binding == ruleId) {
      final kind = NodeGroupKind.values.asNameMap()[type];
      final source = RuleStrategySource.values
          .where((item) => item.wireName == sourceType)
          .firstOrNull;
      if (kind == null || source == null) throw RoutingApi._invalidResponse;
      final List<int> groupIds;
      try {
        groupIds = _strategyIds(
          groupJson.isEmpty ? null : jsonDecode(groupJson),
        );
      } on FormatException {
        throw RoutingApi._invalidResponse;
      }
      final ruleIds = _strategyIds(data['route_rule_ids']);
      final uids = RoutingApi._stringList(data['node_uids']);
      return _RuleStrategyCollection(
        id,
        {
          'name': name,
          'type': type,
          'source_type': sourceType,
          'referenced_group_ids': groupIds,
          'route_rule_id': binding,
          'route_rule_ids': ruleIds,
          'node_uids': uids,
          'enabled': enabled,
          'tolerance': tolerance,
          'test_url': testUrl,
          'test_interval': testInterval,
        },
        (
          kind: kind,
          source: source,
          groupIds: Set.unmodifiable(groupIds),
          nodeUids: Set.unmodifiable(uids.where((uid) => uid != 'direct')),
          includeDirect: uids.contains('direct'),
          enabled: enabled,
          tolerance: tolerance,
        ),
      );
    }
    throw RoutingApi._invalidResponse;
  }
}

List<int> _strategyIds(Object? value) {
  if (value == null) return const [];
  if (value is! List || value.any((id) => id is! int || id <= 0)) {
    throw RoutingApi._invalidResponse;
  }
  return List.unmodifiable(value.cast<int>());
}

bool _sameStrategyFields(
  Map<String, Object?> a,
  Map<String, Object?> b, {
  bool normalizedTestUrl = false,
}) =>
    a.length == b.length &&
    a.entries.every((entry) {
      final expected = entry.value, actual = b[entry.key];
      if (expected == actual) return true;
      if (normalizedTestUrl &&
          entry.key == 'test_url' &&
          expected is String &&
          actual is String) {
        // Go can percent-encode the configured path when saving a collection.
        final uri = Uri.tryParse(expected);
        return uri != null && uri == Uri.tryParse(actual);
      }
      if (expected is List) {
        return actual is List &&
            expected.length == actual.length &&
            expected.indexed.every((item) => item.$2 == actual[item.$1]);
      }
      return false;
    });
