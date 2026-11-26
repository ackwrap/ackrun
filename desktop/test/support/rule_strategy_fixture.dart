part of 'geo_rule_fixture.dart';

class RuleStrategyFixture {
  static const secondGroup = '合成备选节点组';
  static const normalName = '合成业务代理规则';
  static const deviceName = '合成设备代理规则';
  static const unboundName = '合成未绑定代理规则';
  static const nodeA = 'aaaaaaaaaaaaaaaa', nodeB = 'bbbbbbbbbbbbbbbb';
  static const firstNode = '合成节点甲', secondNode = '合成节点乙';
  static const testUrl = 'http://127.0.0.1:1/fixture-ignored';
  static const rejection = '合成容差拒绝';

  final rules = {
    31: _strategyRule(31, normalName, 'domain_suffix', [
      'business.example.invalid',
    ]),
    32: _strategyRule(32, deviceName, 'source_ip_cidr', ['192.0.2.10']),
    33: _strategyRule(33, unboundName, 'domain_suffix', [
      'unbound.example.invalid',
    ]),
    34: {
      ..._strategyRule(34, '最终策略', 'fallback', const []),
      'is_system': true,
      'system_key': 'global_direct',
    },
  };
  final groups = [
    {..._group, 'matched_node_count': 0},
    {..._group, 'id': 8, 'name': secondGroup, 'priority': 20},
  ];
  final collections = <int, Map<String, Object?>>{
    81: _strategyDraft(
      31,
      normalName,
      'node_groups',
      [7],
      ['direct'],
      tolerance: 160,
    ),
    82: _strategyDraft(32, deviceName, 'manual', [], [nodeA]),
  };
  bool failNextReadback = false, _rejectRead = false;

  List<Map<String, Object?>> get receipt => [
    for (final entry in collections.entries) {'id': entry.key, ...entry.value},
  ];

  List<Map<String, Object?>> read() {
    if (_rejectRead) {
      _rejectRead = false;
      throw const _FixtureError(500, GeoRuleFixture.privateError);
    }
    return [
      for (final row in rules.values)
        {
          'rule_id': row['id'],
          'name': row['name'],
          'priority': row['priority'],
          'kind': row['is_system'] == true ? 'final' : 'proxy',
          'enabled': row['enabled'],
          'read_only': row['is_system'],
          'outbound_tag': 'proxy',
          if (row['rule_type'] == 'source_ip_cidr') 'device_policy': true,
          for (final entry in collections.entries)
            if (entry.value['route_rule_id'] == row['id'])
              'collection': wire(entry.key, entry.value),
        },
    ];
  }

  Map<String, Object?> wire(int id, Map<String, Object?> draft) {
    final groupIds = draft['referenced_group_ids']! as List;
    final uids = draft['node_uids']! as List;
    return {
      ...draft,
      'id': id,
      'referenced_group_ids': jsonEncode(groupIds),
      'referenced_groups': groupIds.isEmpty
          ? null
          : groups.where((group) => groupIds.contains(group['id'])).toList(),
      'node_uids': uids.isEmpty ? null : uids,
    };
  }

  Object save(int? id, Object? body) {
    final draft = Map<String, Object?>.of(body as Map<String, Object?>);
    final ruleId = draft['route_rule_id'];
    final bound = rules[ruleId];
    final ruleIds = draft['route_rule_ids'];
    if (bound == null ||
        bound['is_system'] == true ||
        draft['name'] != bound['name'] ||
        ruleIds is! List ||
        ruleIds.length != 1 ||
        ruleIds.single != ruleId) {
      throw StateError('Strategy bind did not match an editable fixture rule');
    }
    if (draft['tolerance'] == 333) {
      throw const _FixtureError(
        400,
        '$rejection；${GeoRuleFixture.privateError}',
      );
    }
    if (id == null && (ruleId != 33 || collections.containsKey(83)) ||
        id != null && collections[id]?['route_rule_id'] != ruleId) {
      throw StateError('Unexpected collection mutation');
    }
    final nextId = id ?? 83;
    collections[nextId] = draft;
    _rejectRead = failNextReadback;
    failNextReadback = false;
    return id == null
        ? wire(nextId, draft)
        : {'success': true, 'message': '合成策略已更新'};
  }

  Object nodes(Map<String, String> query) {
    if (query['enabled'] != 'true') {
      throw StateError('Picker must choose enabled nodes');
    }
    final keyword = query['keyword'] ?? '';
    final items = [
      _strategyNode(1, nodeA, firstNode),
      _strategyNode(2, nodeB, secondNode),
    ].where((row) => (row['name']! as String).contains(keyword)).toList();
    return {'items': items, 'total': items.length};
  }
}

Map<String, Object?> _strategyRule(
  int id,
  String name,
  String type,
  List<String> values,
) => {
  'id': id,
  'name': name,
  'enabled': id != 33,
  'rule_type': type,
  'values': values,
  'direct_domains': <String>[],
  'outbound': 'proxy',
  'invert': false,
  'is_system': false,
  'priority': (id - 30) * 10,
};

Map<String, Object?> _strategyDraft(
  int ruleId,
  String name,
  String source,
  List<int> groups,
  List<String> nodes, {
  int tolerance = 100,
}) => {
  'name': name,
  'type': 'selector',
  'source_type': source,
  'referenced_group_ids': groups,
  'route_rule_id': ruleId,
  'route_rule_ids': [ruleId],
  'node_uids': nodes,
  'enabled': true,
  'tolerance': tolerance,
  'test_url': RuleStrategyFixture.testUrl,
  'test_interval': 300,
};

Map<String, Object?> _strategyNode(int id, String uid, String name) => {
  'id': id,
  'uid': uid,
  'name': name,
  'type': 'shadowsocks',
  'server': 'node-$id.example.invalid',
  'enabled': true,
  'preferred': false,
  'subscription_name': '合成来源',
  'latency_ms': 0,
  'status': 'unknown',
};

// The native preview starts on the dashboard. No core or probe is run.
const _strategyPreviewReads = {
  '/api/v1/runtime': {
    'core_mode': 'embedded',
    'platform': 'windows',
    'status': 'stopped',
    'version': '合成预览',
  },
  '/api/v1/config/status': {'has_config': false},
  '/api/v1/settings/inbound-mode': {'mode': 'mixed'},
  '/api/v1/settings/proxy-mode': {'mode': 'rule'},
  '/api/v1/settings/core-restart': {
    'mode': 'off',
    'time': '04:00:00',
    'weekday': 1,
  },
  '/api/v1/runtime/summary': {
    'monthly_traffic': {'upload_bytes': 0, 'download_bytes': 0},
    'subscription_count': 0,
    'subscription_total_bytes': 0,
    'traffic_reported_count': 0,
    'expired_subscription_count': 0,
  },
};
