import 'dart:async';
import 'dart:convert';

import 'package:ackwrap_desktop/dns_api.dart';
import 'package:ackwrap_desktop/l10n/desktop_language.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:ackwrap_desktop/ui/dns_page.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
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
      expect(_key('dns-system-server'), findsOneWidget);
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

      expect(find.text('api.example.test'), findsOneWidget);
      expect(
        find.textContaining('domain_suffix: ["example.test"]'),
        findsOneWidget,
      );
      expect(_key('dns-system-rule'), findsOneWidget);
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
    await _tapText(tester, '新增 Server');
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
    await _tapText(tester, '新增映射');
    await tester.enterText(_key('dns-host-domain'), '*.example.test');
    await tester.enterText(_key('dns-host-addresses'), '192.0.2.11/24');
    await _tap(tester, 'dns-confirm-save');
    expect(fixture.writes, isEmpty);
    expect(find.text(dnsHostDomainError('*.example.test')!), findsOneWidget);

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

  testWidgets('edits domain rules without rewriting device or legacy rules', (
    tester,
  ) async {
    final fixture = _DnsFixture(
      rules: [
        ..._rules,
        {
          ..._rules.single,
          'id': 6,
          'priority': 11,
          'conditions_json':
              '{"domain":["example.test"],"source_ip_cidr":["192.0.2.0/24"]}',
        },
        {..._rules.single, 'id': 7, 'priority': 12, 'server': 'legacy-fake'},
      ],
    );
    await tester.pumpWidget(_host(DnsApi(fixture.request)));
    await tester.pumpAndSettle();
    expect(_key('dns-delete-rule-6'), findsNothing);
    expect(_key('dns-edit-rule-7'), findsNothing);
    expect(_key('dns-delete-rule-7'), findsNothing);
    await _tap(tester, 'dns-edit-rule-3');
    await tester.enterText(_key('dns-rule-values'), 'address.example.test');
    await tester.enterText(_key('dns-rule-ttl'), '-1');
    await _tap(tester, 'dns-confirm-save');
    expect(fixture.writes, isEmpty);
    expect(find.text('请输入 0–4294967295 的整数。'), findsOneWidget);
    await tester.enterText(_key('dns-rule-ttl'), '60');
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
    await _tapFinder(tester, find.text('dns_proxy').hitTestable().last);
    await _tap(tester, 'dns-confirm-save');
    expect(fixture.writes.last.path, 'dns/rules');
    expect(fixture.writes.last.body?['priority'], 13);
    expect(
      find.textContaining('domain_suffix: ["new.example.test"]'),
      findsOneWidget,
    );
    await _tap(tester, 'dns-delete-rule-32');
    await _tap(tester, 'dns-confirm-delete');
    expect(fixture.writes.last.method, 'DELETE');
    expect(fixture.writes.last.path, 'dns/rules/32');
  });

  for (final width in [1440.0, 420.0]) {
    testWidgets('edits DNS server resolver, strategies and ECS at $width', (
      tester,
    ) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = Size(width, 740);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final fixture = _DnsFixture(
        servers: [
          _server(1, 'dns_proxy', 'https://resolver.example/test-path')
            ..['options_json'] = '{"tls":{"server_name":"resolver.example"}}',
          _server(4, 'bootstrap', '192.0.2.53', type: 'udp'),
        ],
        detours: [
          {'name': 'Fixture DNS policy', 'enabled': true},
          {'name': 'Disabled policy', 'enabled': false},
        ],
      );
      await tester.pumpWidget(
        _host(DnsApi(fixture.request), dark: width < 640),
      );
      await tester.pumpAndSettle();

      await _tap(tester, 'dns-edit-server-1');
      await tester.enterText(_key('dns-server-address-resolver'), 'temporary');
      await _tapText(tester, '取消');
      expect(fixture.writes, isEmpty);

      await _tap(tester, 'dns-edit-server-1');
      expect(_textValue(tester, 'dns-server-address-resolver'), isEmpty);
      await tester.enterText(_key('dns-server-address-resolver'), 'bootstrap');
      await _choose(tester, 'dns-server-address-strategy', 'ipv4_only');
      await _choose(tester, 'dns-server-strategy', 'prefer_ipv6');
      await _tap(tester, 'dns-server-detour-choice');
      expect(find.text('Disabled policy'), findsNothing);
      await _tapFinder(tester, find.text('Fixture DNS policy').last);
      await tester.enterText(_key('dns-server-subnet'), '192.0.2.1/33');
      await _tap(tester, 'dns-confirm-save');
      expect(fixture.writes, isEmpty);
      await tester.enterText(_key('dns-server-subnet'), '2001:db8::/32');
      fixture.writeError = StateError(_rawError);
      await _tap(tester, 'dns-confirm-save');
      expect(find.textContaining('未确认 DNS 请求结果'), findsOneWidget);
      expect(find.textContaining(_rawError), findsNothing);
      expect(_textValue(tester, 'dns-server-subnet'), '2001:db8::/32');
      // Initial list plus one check before the failed PUT. No draft reload.
      expect(
        fixture.readPaths.where((path) => path == 'dns/servers'),
        hasLength(2),
      );
      fixture.writeError = null;
      await _tap(tester, 'dns-confirm-save');
      expect(fixture.writes, hasLength(2));
      expect(fixture.writes.last.method, 'PUT');
      expect(fixture.writes.last.path, 'dns/servers/1');
      expect(fixture.writes.last.body, {
        'tag': 'dns_proxy',
        'server_type': 'https',
        'enabled': true,
        'address': 'https://resolver.example/test-path',
        'detour': 'Fixture DNS policy',
        'address_resolver': 'bootstrap',
        'address_strategy': 'ipv4_only',
        'strategy': 'prefer_ipv6',
        'client_subnet': '2001:db8::/32',
        'options': {
          'tls': {'server_name': 'resolver.example'},
        },
      });
      // Retry rechecks the row, then refreshes only after success.
      expect(
        fixture.readPaths.where((path) => path == 'dns/servers'),
        hasLength(4),
      );
      await _tap(tester, 'dns-edit-server-1');
      expect(_textValue(tester, 'dns-server-address-resolver'), 'bootstrap');
      expect(_textValue(tester, 'dns-server-subnet'), '2001:db8::/32');
      expect(
        tester
            .widget<FormField<String>>(_key('dns-server-strategy'))
            .initialValue,
        'prefer_ipv6',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('adds and preserves compound DNS matches at $width', (
      tester,
    ) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = Size(width, 740);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final fixture = _DnsFixture(
        rules: [
          {
            ..._rules.single,
            'conditions_json':
                '{"query_type":[65,"AAAA"],"domain":"example.test"}',
          },
        ],
      );
      await tester.pumpWidget(
        _host(DnsApi(fixture.request), dark: width < 640),
      );
      await tester.pumpAndSettle();

      await _tap(tester, 'dns-edit-rule-3');
      expect(_textValue(tester, 'dns-rule-values'), '65\nAAAA');
      expect(_textValue(tester, 'dns-rule-values:1'), 'example.test');
      await _tap(tester, 'dns-rule-add-match');
      await _choose(tester, 'dns-rule-condition:2', 'clash_mode');
      await tester.enterText(_key('dns-rule-values:2'), 'global');
      await _tap(tester, 'dns-rule-add-match');
      await _tap(tester, 'dns-rule-remove:3');
      expect(fixture.writes, isEmpty);
      await _tap(tester, 'dns-confirm-save');
      expect(fixture.writes.single.path, 'dns/rules/3');
      expect(fixture.writes.single.body?['conditions'], {
        'query_type': [65, 'AAAA'],
        'domain': 'example.test',
        'clash_mode': 'global',
      });
      expect(fixture.writes.single.body?['priority'], 10);
      expect(
        fixture.readPaths.where((path) => path == 'dns/rules'),
        hasLength(3),
      );
      await _tap(tester, 'dns-edit-rule-3');
      expect(_textValue(tester, 'dns-rule-values:2'), 'global');
      expect(tester.takeException(), isNull);
    });
  }

  test(
    'stale DNS items cannot update or delete another panel’s changes',
    () async {
      final data = _DnsFixture();
      final api = DnsApi(data.request);
      final server = (await api.listServers()).first;
      final rule = (await api.listRules()).first;
      final host = (await api.listHosts()).first;
      data.servers![0] = {...data.servers!.first, 'options_json': '{"tls":{}}'};
      data.rules![0] = {
        ...data.rules!.first,
        'conditions_json': '{"domain":["two.test"]}',
      };
      data.hosts.first['addresses'] = ['192.0.2.42'];
      final rejected = throwsA(isA<DnsException>());
      await expectLater(api.deleteServer(server), rejected);
      await expectLater(api.setRuleEnabled(rule, server, false), rejected);
      await expectLater(api.deleteRule(rule), rejected);
      await expectLater(api.deleteHost(host), rejected);
      expect(data.writes, isEmpty);
      await api.setRuleEnabled((await api.listRules()).first, server, false);
      expect(data.writes.single.body!['conditions'], {
        'domain': ['two.test'],
      });
    },
  );

  test(
    'stale DNS cards cannot replace settings changed by another panel',
    () async {
      final data = _DnsFixture();
      final api = DnsApi(data.request);
      final original = await api.getGlobal();
      Future<void> save(DnsGlobalSettings settings) => api.saveGlobal(
        settings,
        enabled: true,
        finalServer: settings.finalServer,
        proxyFinalServer: settings.proxyFinalServer,
        strategy: settings.strategy,
        fakeIpEnabled: false,
      );
      data.global['fakeip_inet4_range'] = '198.19.0.0/16';
      await expectLater(save(original), throwsA(isA<DnsException>()));
      expect(data.writes, isEmpty);
      final newer = await api.getGlobal();
      data.global['disable_cache'] = !newer.disableCache;
      await expectLater(save(newer), throwsA(isA<DnsException>()));
      expect(data.writes, isEmpty);
      await save(await api.getGlobal());
      expect(data.writes.single.body!['fakeip_inet4_range'], '198.19.0.0/16');
      expect(data.writes.single.body!['disable_cache'], !newer.disableCache);
    },
  );

  testWidgets('changes DNS mode only when explicitly saved', (tester) async {
    final fixture = _DnsFixture();
    await tester.pumpWidget(_host(DnsApi(fixture.request)));
    await tester.pumpAndSettle();
    await tester.enterText(_key('dns-global-cache'), '8128');
    await _tap(tester, 'dns-global-mode');
    await _tapFinder(tester, find.text('真实 IP（redir-host）').last);
    expect(fixture.writes, isEmpty);
    await _tapText(tester, '保存 DNS 模式');
    expect(fixture.writes.single.path, 'dns/global');
    expect(fixture.writes.single.body?['fakeip_enabled'], false);
    expect(fixture.writes.single.body?['cache_capacity'], 4096);
    expect(find.text('真实 IP（redir-host）'), findsOneWidget);
    expect(_key('dns-system-rule'), findsNothing);
    await _tapText(tester, '保存全局设置');
    expect(fixture.writes.last.body?['cache_capacity'], 8128);
    expect(fixture.writes.last.body?['fakeip_enabled'], false);
  });

  testWidgets('real IP exceptions open a read-only list and jump to rules', (
    tester,
  ) async {
    final fixture = _DnsFixture();
    await tester.pumpWidget(_host(DnsApi(fixture.request)));
    await tester.pumpAndSettle();

    await _tapText(tester, '真实 IP 例外');
    final panel = _key('dns-exceptions-panel');
    expect(panel, findsOneWidget);
    expect(
      find.descendant(of: panel, matching: find.text('example.test')),
      findsOneWidget,
    );
    await _tapText(tester, '前往 DNS 规则');
    expect(panel, findsNothing);
    expect(find.text('新增规则').hitTestable(), findsOneWidget);
    expect(fixture.writes, isEmpty);
  });

  testWidgets('pending DNS save cannot be dismissed or submitted again', (
    tester,
  ) async {
    final pending = Completer<void>();
    final fixture = _DnsFixture()..pendingWrite = pending.future;
    await tester.pumpWidget(_host(DnsApi(fixture.request)));
    await tester.pumpAndSettle();

    await _tap(tester, 'dns-edit-host-5');
    await _tap(tester, 'dns-confirm-save');
    final panel = _key('dns-host-panel');
    expect(find.text('处理中…'), findsOneWidget);
    expect(
      tester.widget<AckwrapActionButton>(_key('dns-confirm-save')).onPressed,
      isNull,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.tapAt(const Offset(3, 3));
    await tester.pumpAndSettle();
    expect(panel, findsOneWidget);
    expect(fixture.writes, hasLength(1));

    pending.complete();
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    expect(fixture.writes, hasLength(1));
  });

  testWidgets('does not write a dialog from a replaced API connection', (
    tester,
  ) async {
    final oldFixture = _DnsFixture();
    await tester.pumpWidget(_host(DnsApi(oldFixture.request)));
    await tester.pumpAndSettle();
    await _tap(tester, 'dns-delete-host-5');

    final currentFixture = _DnsFixture();
    await tester.pumpWidget(_host(DnsApi(currentFixture.request)));
    await tester.pumpAndSettle();
    expect(_key('dns-confirm-delete'), findsNothing);
    expect(oldFixture.writes, isEmpty);
    expect(currentFixture.writes, isEmpty);
    expect(find.text('api.example.test'), findsOneWidget);
  });

  for (final (width, height, isCard, dark) in [
    (1920.0, 1014.0, false, false),
    (1440.0, 860.0, false, true),
    (1055.0, 850.0, false, false),
    (637.0, 790.0, true, true),
  ]) {
    testWidgets(
      'deployed DNS breakpoints and dialog focus at ${width.round()}',
      (tester) async {
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = Size(width, height);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final fixture = _DnsFixture();
        await tester.pumpWidget(
          _host(DnsApi(fixture.request), dark: dark, workspace: true),
        );
        await tester.pumpAndSettle();
        final settings = tester.getRect(_key('dns-global-section'));
        final mode = tester.getRect(_key('dns-mode-section'));
        if (isCard) {
          expect(settings.left, mode.left);
          expect(mode.top, greaterThan(settings.bottom));
        } else {
          expect(settings.top, mode.top);
          expect(settings.height, mode.height);
          expect(mode.left, greaterThan(settings.right));
        }
        for (final section in ['servers', 'hosts', 'rules']) {
          final table = _key('dns-$section-table');
          expect(
            find.descendant(of: table, matching: find.byType(AckwrapTableCard)),
            findsNothing,
          );
          if (isCard) {
            final mobileTable = tester.widget<AckwrapMobileTable>(table);
            expect(
              mobileTable.columns.length,
              {'servers': 4, 'hosts': 3, 'rules': 4}[section],
            );
          } else {
            final tableWidget = tester.widget<AckwrapTable>(table);
            expect(tableWidget.minimumWidth, 760);
            expect(
              tableWidget.columns.length,
              {'servers': 7, 'hosts': 5, 'rules': 6}[section],
            );
          }
        }
        if (width == 1055) {
          final scrollable = find.descendant(
            of: _key('dns-servers-table'),
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is Scrollable &&
                  widget.axisDirection == AxisDirection.right,
            ),
          );
          final position = tester.state<ScrollableState>(scrollable).position;
          expect(position.maxScrollExtent, closeTo(42, .1));
          final tagX = tester.getTopLeft(find.text('标签')).dx;
          position.jumpTo(position.maxScrollExtent);
          await tester.pumpAndSettle();
          expect(tester.getTopLeft(find.text('标签')).dx, closeTo(tagX - 42, .1));
        }

        Future<void> press(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key);
          await tester.pumpAndSettle();
        }

        await _tapText(tester, '新增 Server');
        final panel = _key('dns-server-panel');
        expect(tester.getSize(panel).width, isCard ? 605 : 760);
        final tag = tester.widget<EditableText>(
          find.descendant(
            of: _key('dns-server-tag'),
            matching: find.byType(EditableText),
          ),
        );
        expect(tag.focusNode.hasFocus, isFalse);
        await press(LogicalKeyboardKey.tab);
        expect(tag.focusNode.hasFocus, isTrue);
        final tagRect = tester.getRect(_key('dns-server-tag'));
        final type = tester.getRect(_key('dns-server-type'));
        expect(type.top > tagRect.top, isCard);
        await press(LogicalKeyboardKey.escape);
        expect(panel, findsNothing);
        await press(LogicalKeyboardKey.enter);
        expect(panel, findsOneWidget);
        await press(LogicalKeyboardKey.escape);
        expect(fixture.writes, isEmpty);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'the preset only opens a draft, and Hosts state preserves values',
    (tester) async {
      final fixture = _DnsFixture();
      await tester.pumpWidget(_host(DnsApi(fixture.request)));
      await tester.pumpAndSettle();
      await _tapText(tester, '加入内置 Server');
      expect(fixture.writes, isEmpty);
      final preset = tester.widget<EditableText>(
        find.descendant(
          of: _key('dns-server-address'),
          matching: find.byType(EditableText),
        ),
      );
      expect(preset.controller.text, 'https://dns.alidns.com/dns-query');
      expect(preset.obscureText, isTrue);
      await _tapText(tester, '取消');
      await _tap(tester, 'dns-toggle-host-5');
      expect(fixture.writes.single.body, {
        'domain': 'api.example.test',
        'addresses': ['192.0.2.10', '2001:db8::10'],
        'enabled': false,
        'comment': '',
      });
    },
  );

  testWidgets('Hosts and rule editors return keyboard focus to their row', (
    tester,
  ) async {
    final fixture = _DnsFixture();
    await tester.pumpWidget(_host(DnsApi(fixture.request), dark: true));
    await tester.pumpAndSettle();

    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }

    await _tap(tester, 'dns-edit-host-5');
    await press(LogicalKeyboardKey.tab);
    final domain = tester.widget<EditableText>(
      find.descendant(
        of: _key('dns-host-domain'),
        matching: find.byType(EditableText),
      ),
    );
    expect(domain.focusNode.hasFocus, isTrue);
    await press(LogicalKeyboardKey.escape);
    expect(_key('dns-host-panel'), findsNothing);
    await press(LogicalKeyboardKey.enter);
    expect(_key('dns-host-panel'), findsOneWidget);
    await press(LogicalKeyboardKey.escape);

    await _tap(tester, 'dns-edit-rule-3');
    await press(LogicalKeyboardKey.tab);
    final focused = FocusManager.instance.primaryFocus?.context;
    expect(
      focused?.findAncestorWidgetOfExactType<AckwrapSelect<String>>()?.fieldKey,
      const ValueKey('dns-rule-condition'),
    );
    await press(LogicalKeyboardKey.escape);
    expect(_key('dns-rule-panel'), findsNothing);
    await press(LogicalKeyboardKey.enter);
    expect(_key('dns-rule-panel'), findsOneWidget);
    await press(LogicalKeyboardKey.escape);
    expect(fixture.writes, isEmpty);
  });

  testWidgets('English DNS labels and hidden subnet are correct', (
    tester,
  ) async {
    initializeDesktopLanguage(const [Locale('en')]);
    addTearDown(() => initializeDesktopLanguage(const [Locale('zh')]));
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(1440, 980);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final fixture = _DnsFixture(
      rules: [
        _rules.single,
        {..._rules.single, 'id': 4, 'disable_cache': false},
      ],
    )..global['client_subnet'] = 'legacy-fixture-value';
    await tester.pumpWidget(_host(DnsApi(fixture.request)));
    await tester.pumpAndSettle();
    final heading = find.descendant(
      of: _key('dns-rules-table'),
      matching: find.text('Disable Cache'),
    );
    expect(
      tester.renderObject<RenderParagraph>(heading).didExceedMaxLines,
      isFalse,
    );

    for (final width in [1440.0, 430.0]) {
      tester.view.physicalSize = Size(width, 980);
      await tester.pumpAndSettle();
      for (final (id, value) in [('dns-rule-3', 'Yes'), ('dns-rule-4', 'No')]) {
        if (width < 640) {
          await _tap(tester, id);
        }
        expect(
          find.descendant(of: _key(id), matching: find.text(value)),
          findsOneWidget,
        );
      }
    }
    expect(_textValue(tester, 'dns-global-subnet'), isEmpty);
    await _tapText(tester, 'Save global settings');
    expect(
      fixture.writes.single.body?['client_subnet'],
      'legacy-fixture-value',
    );
    expect(tester.takeException(), isNull);
  });
}

Widget _host(
  DnsApi api, {
  int revision = 0,
  bool dark = false,
  bool workspace = false,
}) => MaterialApp(
  theme: ackwrapTheme(dark ? Brightness.dark : Brightness.light),
  builder: (_, child) => AckwrapToastHost(child: child!),
  home: Scaffold(
    body: Builder(
      builder: (context) => Padding(
        padding: EdgeInsets.only(
          left: workspace && MediaQuery.sizeOf(context).width >= 1024 ? 224 : 0,
        ),
        child: DnsPage(api: api, refreshRevision: revision),
      ),
    ),
  ),
);

Finder _key(String value) => find.byKey(ValueKey(value));

String _textValue(WidgetTester tester, String key) => tester
    .widget<EditableText>(
      find.descendant(of: _key(key), matching: find.byType(EditableText)),
    )
    .controller
    .text;

Future<void> _choose(WidgetTester tester, String key, String label) async {
  await _tap(tester, key);
  await _tapFinder(tester, find.text(label).last);
}

Future<void> _tap(WidgetTester tester, String key) =>
    _tapFinder(tester, _key(key));

Future<void> _tapText(WidgetTester tester, String value) =>
    _tapFinder(tester, find.text(value));

Future<void> _tapFinder(WidgetTester tester, Finder find) async {
  await Scrollable.ensureVisible(tester.element(find), alignment: .45);
  await tester.pumpAndSettle();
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
    'address': 'https://user:fixture-password@resolver.example/fixture-path?token=fixture-token',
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
    this.detours = const [],
  }) : servers = servers?.toList(),
       rules = rules?.toList();

  List<Map<String, Object?>>? servers;
  final List<Map<String, Object?>>? rules;
  final List<Map<String, Object?>> detours;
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
  Future<void>? pendingWrite;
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
        'collections' => detours,
        _ => throw StateError('Unexpected DNS fixture GET'),
      };
    }
    writes.add((method: method, path: endpoint, body: body));
    await pendingWrite;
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
