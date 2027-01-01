import 'package:ackwrap_desktop/ackwrap_api.dart' show ApiException;
import 'package:ackwrap_desktop/routing_api.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('retains backend order and reads protected and unknown rules', () async {
    final api = RoutingApi((method, path, {query, body}) async {
      expect(method, 'GET');
      expect(path, ['rules']);
      expect(query, isNull);
      expect(body, isNull);
      return [
        _rule(9, type: 'mixed', systemKey: 'ad_block'),
        _rule(3),
        _rule(4, type: 'source_ip_cidr', directDomains: ['allowed.example']),
        _rule(1, type: 'future_type'),
        _rule(5, outbound: 'proxy'),
        _rule(6, outbound: 'bypass'),
        _rule(7, outbound: 'future_action'),
        _rule(8, directDomains: ['advanced.example']),
        _rule(10, isSystem: true),
        _rule(2, name: '全球直连', type: 'fallback', values: []),
      ];
    });
    final rules = await api.listRules();
    expect(rules.map((rule) => rule.id), [9, 3, 4, 1, 5, 6, 7, 8, 10, 2]);
    expect(rules.where((rule) => rule.canEdit).map((rule) => rule.id), [
      3,
      5,
      6,
    ]);
    expect(rules.where((rule) => rule.canDelete).map((rule) => rule.id), [
      3,
      4,
      1,
      5,
      6,
      7,
      8,
      2,
    ]);
    expect(rules.first.isSystemRule, isTrue);
    expect(rules[2].isDeviceRule, isTrue);
    expect(rules[2].directDomains, ['allowed.example']);
    expect(rules[3].ruleType, 'future_type');
    expect(rules[6].outbound, 'future_action');
    expect(rules.last.isFinal, isTrue);
  });

  test(
    'ordinary rules reject missing strategies and binding changes',
    () async {
      final api = RoutingApi((method, path, {query, body}) async {
        expect(method, 'GET');
        return [_rule(1), _rule(2, outbound: 'proxy')];
      });
      final rules = await api.listRules();
      for (final type in [
        ManualRouteType.domain,
        ManualRouteType.domainSuffix,
        ManualRouteType.domainKeyword,
        ManualRouteType.ipCidr,
      ]) {
        final proxy = _draft(
          type: type,
          values: [
            type == ManualRouteType.ipCidr ? '192.0.2.0/24' : 'example.org',
          ],
          action: ManualRouteAction.proxy,
        );
        await expectLater(api.createRule(proxy), throwsArgumentError);
        await expectLater(
          api.updateRule(rules.first, proxy),
          throwsUnsupportedError,
        );
      }
      await expectLater(
        api.updateRule(rules.last, _draft()),
        throwsUnsupportedError,
      );
    },
  );

  test('uses full JSON bodies and reads before editing or deleting', () async {
    final calls = <String>[];
    final writes = <Map<String, Object?>>[];
    Map<String, Object?>? saved;
    final api = RoutingApi((method, path, {query, body}) async {
      calls.add('$method /${path.join('/')}');
      expect(query, isNull);
      switch (method) {
        case 'GET':
          return [?saved];
        case 'POST':
          writes.add(body!);
          saved = {...body, 'id': 4, 'priority': 20, 'is_system': false};
          return saved;
        case 'PUT':
          writes.add(body!);
          saved = {...saved!, ...body};
          return saved;
        case 'DELETE':
          expect(body, isNull);
          saved = null;
          return {'success': true, 'message': 'deleted'};
        default:
          throw StateError('Unexpected method');
      }
    });
    final created = await api.createRule(
      _draft(
        name: '  Sample  ',
        values: [' test.example ', '', 'test.example'],
      ),
    );
    expect(created.priority, 20);
    final updated = await api.updateRule(
      created,
      _draft(
        name: 'Address range',
        type: ManualRouteType.ipCidr,
        values: ['192.0.2.0/24', '2001:db8::/32', '2001:db8::1'],
        action: ManualRouteAction.block,
        invert: true,
      ),
    );
    final disabled = await api.setEnabled(updated, false);
    expect(disabled.enabled, isFalse);
    await api.deleteRule(disabled);

    expect(calls, [
      'POST /rules',
      'GET /rules',
      'PUT /rules/4',
      'GET /rules',
      'PUT /rules/4',
      'GET /rules',
      'DELETE /rules/4',
    ]);
    expect(writes, [
      {
        'name': 'Sample',
        'priority': 0,
        'rule_type': 'domain_suffix',
        'values': ['test.example'],
        'outbound': 'direct',
        'enabled': true,
        'invert': false,
      },
      {
        'name': 'Address range',
        'priority': 20,
        'rule_type': 'ip_cidr',
        'values': ['192.0.2.0/24', '2001:db8::/32', '2001:db8::1'],
        'outbound': 'block',
        'enabled': true,
        'invert': true,
      },
      {
        'name': 'Address range',
        'priority': 20,
        'rule_type': 'ip_cidr',
        'values': ['192.0.2.0/24', '2001:db8::/32', '2001:db8::1'],
        'outbound': 'block',
        'enabled': false,
        'invert': true,
      },
    ]);
  });

  test(
    'rechecks device exclusions and system protection before deletion',
    () async {
      final device = _rule(
        2,
        type: 'source_ip_cidr',
        outbound: 'proxy',
        directDomains: ['allowed.example'],
      );
      var row = device;
      final api = RoutingApi((method, path, {query, body}) async {
        expect(method, 'GET');
        return [row];
      });
      final original = (await api.listRules()).single;
      for (row in [
        {
          ...device,
          'direct_domains': ['changed.example'],
        },
        {...device, 'is_system': true},
      ]) {
        await expectLater(
          api.deleteRule(original),
          throwsA(isA<RouteRuleChanged>()),
        );
      }
    },
  );

  test('does not write protected or stale rows', () async {
    var reads = 0;
    var rows = [
      _rule(1),
      _rule(3, isSystem: true),
      _rule(2, type: 'source_ip_cidr'),
    ];
    final api = RoutingApi((method, path, {query, body}) async {
      expect(method, 'GET');
      reads++;
      return rows;
    });
    final rules = await api.listRules();
    final ordinary = rules.first;
    final device = rules.last;
    await expectLater(api.deleteRule(rules[1]), throwsUnsupportedError);
    await expectLater(api.setEnabled(device, false), throwsUnsupportedError);
    await expectLater(api.updateRule(device, _draft()), throwsUnsupportedError);
    expect(reads, 1);

    rows = [_rule(1, outbound: 'proxy')];
    await expectLater(
      api.deleteRule(ordinary),
      throwsA(isA<RouteRuleChanged>()),
    );
    rows = [
      _rule(1, values: ['updated.example']),
    ];
    await expectLater(
      api.updateRule(ordinary, _draft()),
      throwsA(isA<RouteRuleChanged>()),
    );
    expect(reads, 3);
  });

  test('reorder rejects fixed rows and a concurrently changed order', () async {
    final ad = _rule(1, type: 'mixed', systemKey: 'ad_block');
    final last = _rule(4, name: '最终策略', isSystem: true);
    var rows = [ad, _rule(2), _rule(3), last];
    var reads = 0;
    final api = RoutingApi((method, path, {query, body}) async {
      expect(method, 'GET');
      expect(path, ['rules']);
      reads++;
      return rows;
    });
    final before = await api.listRules();
    await expectLater(
      api.reorderRules(before, [1, 4, 2, 3]),
      throwsA(isA<RouteRuleChanged>()),
    );
    expect(reads, 1);

    rows = [ad, _rule(3), _rule(2), last];
    await expectLater(
      api.reorderRules(before, [1, 3, 2, 4]),
      throwsA(isA<RouteRuleChanged>()),
    );
    expect(reads, 2);
  });

  test('invalid drafts are rejected without a request', () async {
    final api = RoutingApi((method, path, {query, body}) async {
      fail('Validation should happen before the request');
    });
    for (final draft in [
      _draft(name: '  '),
      _draft(name: 'REJECT'),
      _draft(name: '广告拦截'),
      _draft(values: [' ']),
      _draft(type: ManualRouteType.ipCidr, values: ['example.com']),
      _draft(type: ManualRouteType.ipCidr, values: ['192.0.2.0/33']),
      _draft(type: ManualRouteType.ipCidr, values: ['2001:db8::/129']),
    ]) {
      await expectLater(api.createRule(draft), throwsArgumentError);
    }
  });

  test('rejects malformed lists and failed action bodies', () async {
    Object? response = [
      {
        ..._rule(1),
        'values': [true],
      },
    ];
    final api = RoutingApi(
      (method, path, {query, body}) async =>
          method == 'DELETE' ? {'success': false} : response,
    );
    await expectLater(api.listRules(), throwsA(isA<ApiException>()));
    response = [_rule(1)];
    final rule = (await api.listRules()).single;
    await expectLater(api.deleteRule(rule), throwsA(isA<ApiException>()));
  });

  test(
    'reads Geo availability and omits sensitive subscription metadata',
    () async {
      final paths = <List<String>>[];
      const secret = 'https://example.invalid/rules?token=synthetic';
      final api = RoutingApi((method, path, {query, body}) async {
        expect(method, 'GET');
        expect(query, isNull);
        expect(body, isNull);
        paths.add(path);
        return switch (path.last) {
          'geo' => [
            {
              'id': 1,
              'name': secret,
              'type': 'geoip',
              'available': true,
              'url': secret,
              'sync_status': 'updated',
            },
          ],
          'subscriptions' => [
            {
              'id': 2,
              'name': secret,
              'tag': 'fixture',
              'enabled': true,
              'format': secret,
              'sync_mode': 'weekly',
              'sync_weekday': 1,
              'sync_time': secret,
              'use_proxy': true,
              'sync_status': 'failed',
              'sync_progress': 0,
              'sync_error': secret,
              'url': secret,
            },
          ],
          _ => throw StateError('Unexpected request'),
        };
      });
      final geo = (await api.listGeoAssets()).single;
      expect(geo.name, 'Geo 数据库 #1');
      expect(geo.available, isTrue);
      final sub = (await api.listRuleSubscriptions()).single;
      expect(sub.name, '规则订阅 #2');
      expect(sub.tag, 'fixture');
      expect(sub.format, '—');
      expect(sub.syncMode, 'weekly');
      expect(sub.syncDay, 1);
      expect(sub.syncTime, '—');
      expect(sub.useProxy, isTrue);
      expect(paths, [
        ['rules', 'geo'],
        ['rules', 'subscriptions'],
      ]);
    },
  );
}

Map<String, Object?> _rule(
  int id, {
  String name = 'Sample',
  String type = 'domain_suffix',
  List<String> values = const ['test.example'],
  String outbound = 'direct',
  bool isSystem = false,
  String? systemKey,
  List<String>? directDomains,
}) => {
  'id': id,
  'name': name,
  'enabled': true,
  'priority': id * 10,
  'rule_type': type,
  'values': values,
  'outbound': outbound,
  'invert': false,
  'is_system': isSystem,
  'system_key': ?systemKey,
  'direct_domains': ?directDomains,
};

RouteRuleDraft _draft({
  String name = 'Sample',
  ManualRouteType type = ManualRouteType.domainSuffix,
  List<String> values = const ['test.example'],
  ManualRouteAction action = ManualRouteAction.direct,
  bool invert = false,
}) => RouteRuleDraft(
  name: name,
  type: type,
  values: values,
  action: action,
  enabled: true,
  invert: invert,
);
