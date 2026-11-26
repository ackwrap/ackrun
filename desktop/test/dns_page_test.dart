import 'dart:async';
import 'dart:convert';

import 'package:ackwrap_desktop/dns_api.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:ackwrap_desktop/ui/dns_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('reads the four DNS API shapes, including empty Go slices', () async {
    final data = _DnsFixture(servers: null, rules: null);
    final api = DnsApi(data.request);
    final (servers, hosts, rules, global) = await (
      api.listServers(),
      api.listHosts(),
      api.listRules(),
      api.getGlobal(),
    ).wait;
    expect(servers, isEmpty);
    expect(rules, isEmpty);
    expect(hosts.single.addresses, ['192.0.2.10', '2001:db8::10']);
    expect(global.fakeIpEnabled, isTrue);
    expect(global.fakeIpV6Label, 'fc00::/18');
    expect(data.readPaths, [
      'dns/servers',
      'dns/hosts',
      'dns/rules',
      'dns/global',
    ]);
    expect(data.writes, isEmpty);
  });

  test(
    'preserves unedited DNS fields and rejects system server writes',
    () async {
      final data = _DnsFixture(
        servers: [
          _server(1, 'remote', 'https://resolver.example/fixture-private-path')
            ..addAll({
              'address_strategy': 'ipv4_only',
              'address_resolver': 'bootstrap',
              'strategy': 'prefer_ipv6',
              'client_subnet': '192.0.2.0/24',
              'options_json': '{"tls":{"server_name":"resolver.example"}}',
            }),
          _server(2, 'old', '192.0.2.53', type: 'fakeip'),
        ],
      );
      final api = DnsApi(data.request);
      final [server, legacy] = await api.listServers();
      expect(server.addressLabel, '地址已隐藏');
      final global = await api.getGlobal();
      await api.saveServer(
        existing: server,
        tag: 'ignored-rename',
        type: server.type,
        enabled: false,
        detour: 'direct',
      );
      expect(data.writes.last.method, 'PUT');
      expect(data.writes.last.path, 'dns/servers/1');
      expect(data.writes.last.body, {
        'tag': 'remote',
        'server_type': 'https',
        'enabled': false,
        'address': 'https://resolver.example/fixture-private-path',
        'detour': 'direct',
        'address_resolver': 'bootstrap',
        'address_strategy': 'ipv4_only',
        'strategy': 'prefer_ipv6',
        'client_subnet': '192.0.2.0/24',
        'options': {
          'tls': {'server_name': 'resolver.example'},
        },
      });
      await expectLater(api.deleteServer(legacy), throwsA(isA<DnsException>()));
      await expectLater(
        api.saveServer(
          existing: legacy,
          tag: legacy.tag,
          type: 'udp',
          enabled: true,
          detour: '',
        ),
        throwsA(isA<DnsException>()),
      );
      expect(data.writes, hasLength(1));
      await api.saveGlobal(
        global,
        enabled: true,
        finalServer: 'remote',
        proxyFinalServer: '',
        strategy: global.strategy,
        fakeIpEnabled: false,
      );
      final put = data.writes.last;
      expect(put.path, 'dns/global');
      expect(put.body, {
        ...(_global()..remove('independent_cache_supported')),
        'final': 'remote',
        'fakeip_enabled': false,
      });
    },
  );

  test(
    'validates upstream addresses locally and redacts request failures',
    () async {
      expect(dnsServerAddressError('2001:db8::53', 'udp'), isNull);
      expect(dnsServerAddressError('[2001:db8::53]:853', 'tls'), isNull);
      expect(
        dnsServerAddressError('https://resolver.example/dns-query', 'h3'),
        isNull,
      );
      expect(
        dnsServerAddressError('tcp://resolver.example:53', 'udp'),
        isNotNull,
      );
      expect(dnsServerAddressError('resolver.example:65536', 'udp'), isNotNull);
      expect(
        dnsServerAddressError(
          'https://resolver.example/?token=fixture',
          'https',
        ),
        isNotNull,
      );

      final data = _DnsFixture()..writeError = StateError(_rawError);
      final api = DnsApi(data.request);
      await expectLater(
        api.saveServer(
          tag: 'new',
          type: 'https',
          enabled: true,
          detour: '',
          replacementAddress: 'https://user:secret@resolver.example/dns-query',
        ),
        throwsA(isA<DnsException>()),
      );
      expect(data.writes, isEmpty);
      await expectLater(
        api.saveServer(tag: 'new', type: 'local', enabled: true, detour: ''),
        throwsA(
          isA<DnsException>().having(
            (error) => error.toString(),
            'safe error',
            isNot(contains(_rawError)),
          ),
        ),
      );
    },
  );

  testWidgets(
    'makes all sections readable in a narrow window without exposing secrets',
    (tester) async {
      tester.view.physicalSize = const Size(390, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final fixture = _DnsFixture();
      final api = DnsApi(fixture.request);
      await tester.pumpWidget(_host(api));
      await tester.pumpAndSettle();

      expect(find.text('legacy-fake'), findsOneWidget);
      expect(find.text('系统 FakeIP'), findsOneWidget);
      expect(find.byKey(const ValueKey('dns-delete-server-2')), findsNothing);
      expect(find.byKey(const ValueKey('dns-edit-server-2')), findsNothing);
      expect(
        find.byKey(const ValueKey('dns-delete-server-1')),
        findsNothing,
      ); // default + rule
      expect(find.textContaining('地址已隐藏'), findsOneWidget);
      expect(find.textContaining('fixture-password'), findsNothing);
      await _tap(tester, 'dns-edit-server-1');
      expect(find.text('当前：地址已隐藏'), findsOneWidget);
      final address = tester.widget<EditableText>(
        find.descendant(
          of: _key('dns-server-address'),
          matching: find.byType(EditableText),
        ),
      );
      expect(address.obscureText, isTrue);
      expect(address.controller.text, isEmpty);
      await _tapText(tester, '取消');

      await _tap(tester, 'dns-tab-hosts');
      expect(find.text('api.example.test'), findsOneWidget);
      await _tap(tester, 'dns-tab-rules');
      expect(find.textContaining('domain_suffix：example.test'), findsOneWidget);
      expect(find.text('系统 FakeIP 兜底'), findsOneWidget);
      await _tap(tester, 'dns-tab-global');
      expect(find.text('代理 DNS Final'), findsOneWidget);
      expect(find.text('FakeIP'), findsOneWidget);
      expect(fixture.writes, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('creates and edits a supported server and confirms deletion', (
    tester,
  ) async {
    final fixture = _DnsFixture(servers: [], rules: []);
    await tester.pumpWidget(_host(DnsApi(fixture.request)));
    await tester.pumpAndSettle();
    await _tapText(tester, '新增服务器');
    expect(fixture.writes, isEmpty);
    await tester.enterText(_key('dns-server-tag'), 'fixture-doh');
    await tester.enterText(
      _key('dns-server-address'),
      'https://resolver.example/dns-query',
    );
    expect(find.textContaining('可能自动协调核心配置'), findsOneWidget);
    await _tap(tester, 'dns-confirm-save');
    expect(fixture.writes.single.path, 'dns/servers');
    expect(fixture.writes.single.body?['server_type'], 'https');
    expect(find.text('fixture-doh'), findsOneWidget);

    await _tap(tester, 'dns-edit-server-30');
    await tester.enterText(
      _key('dns-server-address'),
      'https://alt.example/dns-query',
    );
    await _tap(tester, 'dns-confirm-save');
    expect(fixture.writes.last.path, 'dns/servers/30');
    expect(
      fixture.writes.last.body?['address'],
      'https://alt.example/dns-query',
    );
    expect(find.textContaining('alt.example'), findsOneWidget);

    await _tap(tester, 'dns-delete-server-30');
    await _tapText(tester, '取消');
    expect(fixture.writes, hasLength(2));
    await _tap(tester, 'dns-delete-server-30');
    await _tap(tester, 'dns-confirm-delete');
    expect(fixture.writes.last.method, 'DELETE');
    expect(find.text('fixture-doh'), findsNothing);
  });

  testWidgets('validates and saves Hosts, retaining input on a safe failure', (
    tester,
  ) async {
    final fixture = _DnsFixture();
    await tester.pumpWidget(_host(DnsApi(fixture.request)));
    await tester.pumpAndSettle();
    await _tap(tester, 'dns-tab-hosts');
    await _tapText(tester, '新增映射');
    await tester.enterText(_key('dns-host-domain'), '*.example.test');
    await tester.enterText(_key('dns-host-addresses'), '192.0.2.11/24');
    await _tap(tester, 'dns-confirm-save');
    expect(fixture.writes, isEmpty);
    expect(find.textContaining('不支持通配符'), findsOneWidget);

    await tester.enterText(_key('dns-host-domain'), 'new.example.test');
    await tester.enterText(
      _key('dns-host-addresses'),
      '192.0.2.11，2001:db8::11\n192.0.2.11',
    );
    fixture.writeError = StateError(_rawError);
    await _tap(tester, 'dns-confirm-save');
    expect(find.textContaining('未确认 DNS 请求结果'), findsOneWidget);
    expect(find.textContaining(_rawError), findsNothing);
    expect(find.text('新增 Hosts 映射'), findsOneWidget);
    fixture.writeError = null;
    await _tap(tester, 'dns-confirm-save');
    expect(fixture.writes.last.body, {
      'domain': 'new.example.test',
      'addresses': ['192.0.2.11', '2001:db8::11'],
      'enabled': true,
      'comment': '',
    });
    expect(find.text('new.example.test'), findsOneWidget);

    await _tap(tester, 'dns-edit-host-31');
    await tester.enterText(_key('dns-host-comment'), 'fixture');
    await _tap(tester, 'dns-confirm-save');
    expect(fixture.writes.last.path, 'dns/hosts/31');
    expect(fixture.writes.last.body?['comment'], 'fixture');
    await _tap(tester, 'dns-delete-host-31');
    await _tap(tester, 'dns-confirm-delete');
    expect(fixture.writes.last.method, 'DELETE');
    expect(find.text('new.example.test'), findsNothing);
  });

  testWidgets('a refresh ignores old reads and reloads all sections', (
    tester,
  ) async {
    final oldServers = Completer<Object?>();
    final fixture = _DnsFixture()..nextServerRead = oldServers.future;
    final api = DnsApi(fixture.request);
    await tester.pumpWidget(_host(api));
    await tester.pump();
    expect(find.text('正在读取DNS 服务器…'), findsOneWidget);
    fixture.servers = [_server(4, 'fresh', '192.0.2.54', type: 'udp')];
    await tester.pumpWidget(_host(api, revision: 1));
    await tester.pumpAndSettle();
    expect(find.text('fresh'), findsOneWidget);
    oldServers.complete([_server(5, 'stale', '192.0.2.55', type: 'udp')]);
    await tester.pumpAndSettle();
    expect(find.text('stale'), findsNothing);
    expect(fixture.readPaths, hasLength(8));
    expect(fixture.writes, isEmpty);
  });

  testWidgets('edits domain rules without rewriting advanced or legacy rules', (
    tester,
  ) async {
    final fixture = _DnsFixture(
      rules: [
        ..._rules,
        {
          ..._rules.single,
          'id': 6,
          'priority': 11,
          'conditions_json': '{"domain":["example.test"],"query_type":["A"]}',
        },
        {..._rules.single, 'id': 7, 'priority': 12, 'server': 'legacy-fake'},
      ],
    );
    await tester.pumpWidget(_host(DnsApi(fixture.request)));
    await tester.pumpAndSettle();
    await _tap(tester, 'dns-tab-rules');
    expect(_key('dns-delete-rule-6'), findsNothing);
    expect(_key('dns-edit-rule-7'), findsNothing);
    expect(_key('dns-delete-rule-7'), findsNothing);
    await _tap(tester, 'dns-edit-rule-3');
    await tester.enterText(_key('dns-rule-values'), 'address.example.test');
    await _tap(tester, 'dns-confirm-save');
    expect(fixture.writes.single.path, 'dns/rules/3');
    expect(fixture.writes.single.body, {
      'enabled': true,
      'priority': 10,
      'rule_type': 'default',
      'conditions': {
        'domain_suffix': ['address.example.test'],
      },
      'server': 'dns_proxy',
      'disable_cache': true,
      'rewrite_ttl': 60,
      'client_subnet': '192.0.2.0/24',
    });

    await _tapText(tester, '新增规则');
    await tester.enterText(_key('dns-rule-values'), 'new.example.test');
    await _tap(tester, 'dns-confirm-save');
    expect(
      fixture.writes,
      hasLength(1),
    ); // Requires an explicit resolver choice.
    await _tap(tester, 'dns-rule-server');
    await _tapFinder(tester, find.text('dns_proxy').last);
    await _tap(tester, 'dns-confirm-save');
    expect(fixture.writes.last.path, 'dns/rules');
    expect(fixture.writes.last.body?['priority'], 13);
    expect(
      find.textContaining('domain_suffix：new.example.test'),
      findsOneWidget,
    );
    await _tap(tester, 'dns-delete-rule-32');
    await _tap(tester, 'dns-confirm-delete');
    expect(fixture.writes.last.method, 'DELETE');
    expect(fixture.writes.last.path, 'dns/rules/32');
  });

  testWidgets('changes DNS mode only when explicitly saved', (tester) async {
    final fixture = _DnsFixture();
    await tester.pumpWidget(_host(DnsApi(fixture.request)));
    await tester.pumpAndSettle();
    await _tap(tester, 'dns-tab-global');
    await _tapText(tester, '编辑全局设置');
    await _tap(tester, 'dns-global-mode');
    await _tapFinder(tester, find.text('真实 IP（redir-host）').last);
    expect(fixture.writes, isEmpty);
    await _tap(tester, 'dns-confirm-save');
    expect(fixture.writes.single.path, 'dns/global');
    expect(fixture.writes.single.body?['fakeip_enabled'], false);
    expect(fixture.writes.single.body?['cache_capacity'], 4096);
    expect(find.text('真实 IP（redir-host）'), findsOneWidget);
    await _tap(tester, 'dns-tab-rules');
    expect(find.text('系统 FakeIP 兜底'), findsNothing);
  });

  testWidgets('does not write a dialog from a replaced API connection', (
    tester,
  ) async {
    final oldFixture = _DnsFixture();
    await tester.pumpWidget(_host(DnsApi(oldFixture.request)));
    await tester.pumpAndSettle();
    await _tap(tester, 'dns-tab-hosts');
    await _tap(tester, 'dns-delete-host-5');

    final currentFixture = _DnsFixture();
    await tester.pumpWidget(_host(DnsApi(currentFixture.request)));
    await tester.pumpAndSettle();
    await _tap(tester, 'dns-confirm-delete');
    expect(find.textContaining('连接或数据已刷新'), findsOneWidget);
    expect(oldFixture.writes, isEmpty);
    expect(currentFixture.writes, isEmpty);
    await _tapText(tester, '取消');
    expect(find.text('api.example.test'), findsOneWidget);
  });
}

Widget _host(DnsApi api, {int revision = 0}) => MaterialApp(
  theme: ackwrapTheme(Brightness.light),
  builder: (_, child) => AckwrapToastHost(child: child!),
  home: Scaffold(
    body: DnsPage(api: api, refreshRevision: revision),
  ),
);

Finder _key(String value) => find.byKey(ValueKey(value));

Future<void> _tap(WidgetTester tester, String key) =>
    _tapFinder(tester, _key(key));

Future<void> _tapText(WidgetTester tester, String value) =>
    _tapFinder(tester, find.text(value));

Future<void> _tapFinder(WidgetTester tester, Finder find) async {
  await tester.ensureVisible(find);
  await tester.tap(find);
  await tester.pumpAndSettle();
}

const _rawError = 'fixture API body with token and private endpoint';

Map<String, Object?> _server(
  int id,
  String tag,
  String address, {
  String type = 'https',
}) => {
  'id': id,
  'tag': tag,
  'enabled': true,
  'server_type': type,
  'address': address,
  'detour': '',
  'address_resolver': '',
  'address_strategy': '',
  'strategy': '',
  'client_subnet': '',
  'options_json': '{}',
};

Map<String, Object?> _global() => {
  'enabled': true,
  'final': 'dns_proxy',
  'proxy_final': '',
  'strategy': 'prefer_ipv4',
  'disable_cache': true,
  'disable_expire': false,
  'independent_cache': false,
  'independent_cache_supported': true,
  'reverse_mapping': true,
  'cache_capacity': 4096,
  'client_subnet': '',
  'fakeip_enabled': true,
  'fakeip_inet4_range': '198.18.0.1/16',
  'fakeip_inet6_range': 'fc00::/18',
};

const _servers = <Map<String, Object?>>[
  {
    'id': 1,
    'tag': 'dns_proxy',
    'server_type': 'https',
    'enabled': true,
    'address':
        'https://user:fixture-password@resolver.example/fixture-path?token=fixture-token',
    'detour': 'proxy',
    'address_resolver': '',
    'address_strategy': '',
    'strategy': '',
    'client_subnet': '',
    'options_json': '{}',
  },
  {
    'id': 2,
    'tag': 'legacy-fake',
    'server_type': 'fakeip',
    'enabled': true,
    'address': '',
    'detour': '',
    'address_resolver': '',
    'address_strategy': '',
    'strategy': '',
    'client_subnet': '',
    'options_json': '{}',
  },
];

const _rules = <Map<String, Object?>>[
  {
    'id': 3,
    'enabled': true,
    'priority': 10,
    'rule_type': 'default',
    'conditions_json': '{"domain_suffix":["example.test"]}',
    'server': 'dns_proxy',
    'disable_cache': true,
    'rewrite_ttl': 60,
    'client_subnet': '192.0.2.0/24',
  },
];

typedef _Write = ({String method, String path, Map<String, Object?>? body});

class _DnsFixture {
  _DnsFixture({
    List<Map<String, Object?>>? servers = _servers,
    List<Map<String, Object?>>? rules = _rules,
  }) : servers = servers?.toList(),
       rules = rules?.toList();

  List<Map<String, Object?>>? servers;
  final List<Map<String, Object?>>? rules;
  final hosts = <Map<String, Object?>>[
    {
      'id': 5,
      'domain': 'api.example.test',
      'addresses': ['192.0.2.10', '2001:db8::10'],
      'enabled': true,
      'comment': '',
    },
  ];
  final global = _global();
  final readPaths = <String>[];
  final writes = <_Write>[];
  Future<Object?>? nextServerRead;
  Object? writeError;

  Future<Object?> request(
    String method,
    List<String> path, {
    Map<String, String>? query,
    Map<String, Object?>? body,
  }) async {
    final endpoint = path.join('/');
    expect(query, isNull);
    if (method == 'GET') {
      readPaths.add(endpoint);
      expect(body, isNull);
      if (endpoint == 'dns/servers' && nextServerRead != null) {
        final pending = nextServerRead;
        nextServerRead = null;
        return pending;
      }
      return switch (endpoint) {
        'dns/servers' => servers,
        'dns/hosts' => hosts,
        'dns/rules' => rules,
        'dns/global' => global,
        _ => throw StateError('Unexpected DNS fixture GET'),
      };
    }
    writes.add((method: method, path: endpoint, body: body));
    if (writeError case final error?) throw error;
    if (endpoint == 'dns/global' && method == 'PUT') {
      global.addAll(body!);
      return {'success': true};
    }
    final section = path[1];
    final (items, newId) = switch (section) {
      'servers' => (servers!, 30),
      'hosts' => (hosts, 31),
      'rules' => (rules!, 32),
      _ => throw StateError('Unexpected DNS fixture write'),
    };
    final id = path.length == 3 ? int.parse(path[2]) : newId;
    if (method == 'DELETE') {
      items.removeWhere((item) => item['id'] == id);
      return {'success': true};
    }
    final item = <String, Object?>{'id': id, ...body!};
    if (section == 'servers') {
      item['options_json'] = jsonEncode(item.remove('options'));
    }
    if (section == 'rules') {
      item['conditions_json'] = jsonEncode(item.remove('conditions'));
    }
    items.removeWhere((item) => item['id'] == id);
    items.add(item);
    if (section == 'rules') {
      items.sort(
        (a, b) => (a['priority'] as int).compareTo(b['priority'] as int),
      );
    }
    return section != 'hosts' && method == 'PUT' ? {'success': true} : item;
  }
}
