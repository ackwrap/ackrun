import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ackwrap_desktop/ackwrap_api.dart';
import 'package:ackwrap_desktop/management_api.dart';
import 'package:flutter_test/flutter_test.dart';

const _token = 'synthetic-management-token';
const _privateDetail = 'synthetic-private-detail';
const _subscriptionUrl = 'https://subscription.invalid/feed?key=Synthetic%2f+X';
const _newUrl = 'http://subscription.invalid/path?key=Other%2B+Y';
const _date = 1700000000123;
const _uid = 'synthetic-node-1';
const _share = 'vmess://synthetic-not-a-real-node';

const _subscription = {
  'id': 7,
  'name': '合成订阅',
  'url': _subscriptionUrl,
  'user_agent': 'synthetic-agent/9.0',
  'sync_interval_minutes': 17,
  'sync_mode': 'monthly',
  'sync_time': '12:34:56',
  'sync_weekday': 19,
  'sync_status': 'syncing',
  'sync_progress': 35.5,
  'sync_timeout_seconds': 37,
  'node_count': 5,
  'expire_at': _date + 100000,
  'last_sync_at': _date,
};
final _manual = {
  ..._subscription,
  'id': 9,
  'url': 'manual://local',
  'name': '手动导入',
  'user_agent': 'manual',
  'sync_mode': 'off',
  'sync_time': '',
  'sync_weekday': 0,
  'sync_status': 'updated',
  'sync_progress': 100,
  'last_sync_at': 0,
};
const _node = {
  'uid': _uid,
  'name': '合成节点',
  'type': 'vmess',
  'subscription_name': '合成订阅',
  'enabled': true,
  'preferred': false,
  'latency_ms': 16,
  'server': 'node.invalid',
  'raw': _share,
  'raw_json': '{"password":"$_privateDetail"}',
};
const _generateDefaults = {
  'default_outbound': '合成策略',
  'inbound_listen': '0.0.0.0',
  'inbound_port': 7443,
  'tun_ipv4_address': '198.18.0.1/30',
  'tun_ipv6_address': 'fd00::1/126',
  'log_level': 'warn',
  'other_setting': {'enabled': true},
};

void main() {
  test('large connection snapshots keep only newest valid rows', () async {
    final DashboardApi api = await _serve((request) async {
      await _json(request, {
        'uploadTotal': 0,
        'downloadTotal': 0,
        'connections': [
          for (var i = 0; i <= 2000; i++)
            {
              'id': 'flow-$i',
              'metadata': {},
              'upload': i == 2000 ? -1 : 0,
              'download': 0,
              'start': DateTime.utc(2026, 1, 1, 0, 0, i ~/ 2).toIso8601String(),
            },
          null,
        ],
      });
    });
    final snapshot = await api.getConnections();
    expect(snapshot.activeCount, 2002);
    expect(snapshot.flows.map((flow) => flow.id), [
      for (
        var i = 1998;
        i >= 2000 - DashboardConnections.flowLimit;
        i -= 2
      ) ...['flow-$i', 'flow-${i + 1}'],
    ]);
  });

  test(
    'control panel decodes real summary units and only retains safe flow labels',
    () async {
      final DashboardApi api = await _serve((request) async {
        switch (request.uri.path) {
          case '/api/v1/runtime/summary':
            await _json(request, {
              'monthly_traffic': {'upload_bytes': 12, 'download_bytes': 36},
              'subscription_total_bytes': 0,
              'subscription_count': 2,
              'traffic_reported_count': 0,
              'expired_subscription_count': 1,
              'next_expiry': {'name': _privateDetail, 'expire_at': _date},
            });
          case '/api/v1/clash/connections':
            await _json(request, {
              'uploadTotal': 12,
              'downloadTotal': 36,
              'memory': 5120,
              'connections': [
                {
                  'id': 'fixture',
                  'metadata': {
                    'processPath':
                        'C:\\Users\\$_privateDetail\\fixture.exe ($_privateDetail)',
                    'destinationIP': '::1',
                    'destinationPort': '9898',
                  },
                  'chains': [_share],
                  'upload': 12,
                  'download': 36,
                },
              ],
            });
          default:
            fail('Unexpected route');
        }
      });
      final summary = await api.getUsage();
      expect(summary.monthlyBytes, 48);
      expect(summary.subscriptionBytes, isNull);
      expect(summary.nextExpiry?.millisecondsSinceEpoch, _date);
      final snapshot = await api.getConnections();
      expect(snapshot.activeCount, 1);
      expect(snapshot.memoryBytes, 5120);
      final flow = snapshot.flows.single;
      expect(flow.source, 'fixture.exe');
      expect(flow.target, '[::1]:9898');
      expect(flow.outbound, '[REDACTED]');
    },
  );

  test(
    'traffic uses the authenticated Clash WebSocket without fake samples',
    () async {
      final peerClosed = Completer<void>();
      var connections = 0;
      final DashboardApi api = await _serve((request) async {
        expect(request.method, 'GET');
        expect(request.uri.toString(), '/api/v1/clash/traffic');
        expect(
          request.headers.value(HttpHeaders.acceptEncodingHeader),
          'identity',
        );
        final socket = await WebSocketTransformer.upgrade(request);
        addTearDown(socket.close);
        socket.listen(
          (_) {},
          onDone: () {
            if (!peerClosed.isCompleted) peerClosed.complete();
          },
        );
        socket.add('{bad-json');
        socket.add([0, 1]);
        socket.add('{"up":"5","down":1}');
        socket.add('{"up":-1,"down":1}');
        socket.add('{"up":5,"down":1,"padding":"${'x' * 1024}"}');
        if (connections++ == 0) {
          socket.add('{"up":0,"down":0}');
          socket.add('{"up":123,"down":4294967297}');
        } else {
          await socket.close();
        }
      });

      final samples = await api.traffic().take(2).toList();
      expect(samples.map((sample) => (sample.up, sample.down)), [
        (0, 0),
        (123, 4294967297),
      ]);
      await peerClosed.future.timeout(const Duration(seconds: 2));
      expect(await api.traffic().toList(), isEmpty);
      expect(connections, 2);
    },
  );

  test('reads and writes backend modes and reports conflict safely', () async {
    final calls = <String>[];
    var status = HttpStatus.ok;
    var proxyMode = 'rule';
    final DesktopConfigApi api = await _serve((request) async {
      calls.add('${request.method} ${request.uri}');
      switch ((request.method, request.uri.pathSegments.last)) {
        case ('GET', 'proxy-mode'):
          await _json(request, {'mode': proxyMode});
        case ('GET', 'inbound-mode'):
          await _json(request, {'mode': 'tun_mixed'});
        case ('PUT', 'proxy-mode'):
          expect(await _body(request), {'mode': 'global'});
          await _json(request, {'success': true});
        case ('PUT', 'inbound-mode'):
          expect(await _body(request), {'mode': 'mixed'});
          await _json(request, {
            'success': true,
            'error': _privateDetail,
          }, status: status);
        default:
          fail('Unexpected mode request.');
      }
    });

    expect(await api.getProxyMode(), 'rule');
    expect(await api.getInboundMode(), 'tun_mixed');
    await api.setProxyMode('global');
    await api.setInboundMode('mixed');
    status = HttpStatus.conflict;
    await expectLater(
      api.setInboundMode('mixed'),
      throwsA(_safeError(status: status, message: '停止核心')),
    );
    await expectLater(api.setProxyMode('invalid'), throwsA(_safeError()));
    proxyMode = 'invalid';
    await expectLater(api.getProxyMode(), throwsA(_safeError()));
    expect(calls, [
      'GET /api/v1/settings/proxy-mode',
      'GET /api/v1/settings/inbound-mode',
      'PUT /api/v1/settings/proxy-mode',
      'PUT /api/v1/settings/inbound-mode',
      'PUT /api/v1/settings/inbound-mode',
      'GET /api/v1/settings/proxy-mode',
    ]);
  });

  test('preserves subscription URL and current settings on update', () async {
    final writes = <String>[];
    var expiry = _date;
    String? replacement;
    final LibraryApi api = await _serve((request) async {
      const route = '/api/v1/subscriptions';
      if (request.method == 'GET' && request.uri.path == route) {
        await _json(request, [
          {..._subscription, 'expire_at': expiry},
          _manual,
        ]);
        return;
      }
      writes.add('${request.method} ${request.uri}');
      switch ((request.method, request.uri.path)) {
        case ('PUT', '$route/7'):
          final body = await _body(request);
          expect(body, {
            'name': '新的名称',
            'url': replacement ?? _subscriptionUrl,
            'user_agent': _subscription['user_agent'],
            'sync_interval_minutes': _subscription['sync_interval_minutes'],
            'sync_mode': _subscription['sync_mode'],
            'sync_time': _subscription['sync_time'],
            'sync_weekday': _subscription['sync_weekday'],
            'sync_timeout_seconds': _subscription['sync_timeout_seconds'],
            'expire_at': expiry,
          });
          await _json(request, {..._subscription, ...body});
        case ('POST', route):
          final body = await _body(request);
          expect(body, {'name': '新订阅', 'url': _newUrl});
          await _json(request, {..._subscription, ...body, 'id': 13});
        case ('POST', '$route/7/sync'):
        case ('POST', '$route/sync'):
        case ('DELETE', '$route/7'):
          expect(await utf8.decoder.bind(request).join(), isEmpty);
          await _json(request, {'success': true});
        default:
          fail('Unexpected subscription request.');
      }
    });

    final [remote, manual] = await api.listSubscriptions();
    expect(remote.name, '合成订阅');
    expect(remote.syncStatus, 'syncing');
    expect(remote.syncProgress, 35.5);
    expect(remote.nodeCount, 5);
    expect(remote.lastSync?.millisecondsSinceEpoch, _date);
    expect(remote.isManual, isFalse);
    expect(remote.toString(), isNot(contains(_subscriptionUrl)));
    expect(manual.isManual, isTrue);
    expect(manual.lastSync, isNull);

    expiry += 100000; // A sync has changed expiry since the UI loaded its list.
    await api.saveSubscription(existing: remote, name: ' 新的名称 ', url: ' ');
    replacement = _newUrl;
    await api.saveSubscription(existing: remote, name: '新的名称', url: _newUrl);
    await api.saveSubscription(
      name: '新订阅',
      url: _newUrl.replaceFirst('http', 'HTTP'),
    );
    await api.syncSubscriptions(id: remote.id);
    await api.syncSubscriptions();
    await api.deleteSubscription(remote.id);
    expect(writes, [
      'PUT /api/v1/subscriptions/7',
      'PUT /api/v1/subscriptions/7',
      'POST /api/v1/subscriptions',
      'POST /api/v1/subscriptions/7/sync',
      'POST /api/v1/subscriptions/sync',
      'DELETE /api/v1/subscriptions/7',
    ]);
  });

  test(
    'rejects manual-source mutations and non-HTTP subscription URLs',
    () async {
      final calls = <String>[];
      final LibraryApi api = await _serve((request) {
        calls.add('${request.method} ${request.uri}');
        return _json(request, [_manual]);
      });
      final manual = (await api.listSubscriptions()).single;
      await expectLater(
        api.saveSubscription(existing: manual, name: '新名称', url: _newUrl),
        throwsA(_safeError(message: '手动导入')),
      );
      await expectLater(
        api.saveSubscription(
          existing: DesktopSubscription(id: manual.id, name: '未验证来源'),
          name: '新名称',
          url: _newUrl,
        ),
        throwsA(_safeError(message: '手动导入')),
      );
      await expectLater(
        api.syncSubscriptions(id: manual.id),
        throwsA(_safeError(message: '手动导入')),
      );
      await expectLater(
        api.deleteSubscription(manual.id),
        throwsA(_safeError(message: '手动导入')),
      );
      for (final url in [
        '',
        'manual://local',
        'file:///synthetic',
        'https:///no-host',
        'http://$_privateDetail invalid',
      ]) {
        await expectLater(
          api.saveSubscription(name: '合成订阅', url: url),
          throwsA(_safeError()),
        );
      }
      expect(calls, List.filled(4, 'GET /api/v1/subscriptions'));
    },
  );

  test(
    'maps node searches, boolean writes and Ackwrap probe results',
    () async {
      const filter = '合成 +#% &节点';
      final calls = <String>[];
      var probe = 0;
      var listedNode = _node;
      final LibraryApi api = await _serve((request) async {
        calls.add('${request.method} ${request.uri.path}');
        switch ((request.method, request.uri.path)) {
          case ('GET', '/api/v1/nodes'):
            expect(request.uri.queryParameters, {
              'keyword': filter,
              'offset': '50',
              'limit': '25',
            });
            await _json(request, {
              'items': [
                {...listedNode, 'id': 12},
                {
                  ..._node,
                  'uid': 'node-2',
                  'name': '节点 $_share',
                  'latency_ms': 0,
                },
                {
                  ..._node,
                  'uid': 'node-3',
                  'name': 'fixturehost',
                  'server': 'fixturehost',
                },
              ],
              'total': 67,
            });
          case ('PUT', '/api/v1/nodes/$_uid/enabled'):
            expect(await _body(request), {'id': 12, 'value': false});
            await _json(request, {'success': true});
          case ('PUT', '/api/v1/nodes/$_uid/preferred'):
            expect(await _body(request), {'value': true});
            await _json(request, {'success': true});
          case ('POST', '/api/v1/nodes/tcping'):
            expect(await _body(request), {
              'uids': [_uid],
            });
            await _json(request, [
              if (probe < 2)
                {
                  'uid': _uid,
                  'success': false,
                  'latency_ms': 0,
                  'error': _privateDetail,
                },
              if (probe == 0) {'uid': _uid, 'success': true, 'latency_ms': 99},
              if (probe++ == 2)
                {'uid': 'different-uid', 'success': true, 'latency_ms': 15},
            ]);
          default:
            fail('Unexpected node request.');
        }
      });

      final page = await api.listNodes(
        keyword: ' $filter ',
        offset: 50,
        limit: 25,
      );
      expect(page.total, 67);
      final [first, second, third] = page.items;
      expect(first.uid, _uid);
      expect(first.name, '合成节点');
      expect(first.protocol, 'vmess');
      expect(first.source, '合成订阅');
      expect(first.enabled, isTrue);
      expect(first.preferred, isFalse);
      expect(first.latencyMs, 16);
      expect(second.name, '节点 [REDACTED]');
      expect(second.latencyMs, isNull);
      expect(third.name, '未命名节点');
      await api.setNodeEnabled(_uid, false, id: first.id);
      await api.setNodePreferred(_uid, true);
      expect(await api.testNode(_uid), 99);
      expect(await api.testNode(_uid), isNull);
      await expectLater(api.testNode(_uid), throwsA(_safeError()));
      await expectLater(api.listNodes(limit: 201), throwsA(_safeError()));
      await expectLater(api.setNodeEnabled('..', false), throwsA(_safeError()));
      listedNode = {..._node, 'enabled': 'true'};
      await expectLater(
        api.listNodes(keyword: filter, offset: 50, limit: 25),
        throwsA(_safeError()),
      );
      expect(calls, [
        'GET /api/v1/nodes',
        'PUT /api/v1/nodes/$_uid/enabled',
        'PUT /api/v1/nodes/$_uid/preferred',
        'POST /api/v1/nodes/tcping',
        'POST /api/v1/nodes/tcping',
        'POST /api/v1/nodes/tcping',
        'GET /api/v1/nodes',
      ]);
    },
  );

  test(
    'imports over HTTP with safe previews, rejection and a readback source ID',
    () async {
      const content = '\n$_share\n合成示例\n';
      final calls = <String>[];
      var previewCount = 2;
      var rejectImport = true;
      final LibraryApi api = await _serve((request) async {
        calls.add('${request.method} ${request.uri}');
        expect(await _body(request), {'content': content});
        if (request.uri.path.endsWith('/preview')) {
          await _json(request, {
            'count': previewCount,
            'items': [
              {..._node, 'name': '示例 $_share'},
              {
                ..._node,
                'name': 'fixturehost',
                'server': 'fixturehost',
                'type': _share,
              },
            ],
          });
        } else if (rejectImport) {
          rejectImport = false;
          await _json(request, {
            'error': {'message': _privateDetail},
          }, status: HttpStatus.badRequest);
        } else {
          await _json(request, {
            'imported': 1,
            'subscription_id': 9,
            'warning': _privateDetail,
          });
        }
      });

      final preview = await api.previewNodeImport(content);
      expect(preview.count, 2);
      expect(preview.items, [
        (name: '示例 [REDACTED]', protocol: 'vmess'),
        (name: '未命名节点', protocol: '未知'),
      ]);
      await expectLater(
        api.importNodes(content),
        throwsA(_safeError(status: 400)),
      );
      expect(await api.importNodes(content), (
        imported: 1,
        subscriptionId: 9,
        hasWarning: true,
      ));
      previewCount = 3;
      await expectLater(api.previewNodeImport(content), throwsA(_safeError()));
      await expectLater(api.importNodes(' \n '), throwsA(_safeError()));
      await expectLater(
        api.importNodes('测' * 700000),
        throwsA(_safeError(message: '过大')),
      );
      expect(calls, [
        'POST /api/v1/nodes/import/preview',
        'POST /api/v1/nodes/import',
        'POST /api/v1/nodes/import',
        'POST /api/v1/nodes/import/preview',
      ]);
    },
  );

  test(
    'clear local subscription verifies its identity and never deletes remote',
    () async {
      final calls = <String>[];
      var count = 5;
      final LibraryApi api = await _serve((request) {
        calls.add('${request.method} ${request.uri.path}');
        if (request.method == 'GET') {
          return _json(request, [
            _subscription,
            {..._manual, 'node_count': count},
          ]);
        }
        expect(request.uri.path, '/api/v1/subscriptions/9');
        count = 0;
        return _json(request, {'success': true});
      });
      await expectLater(api.clearLocalSubscription(7), throwsA(_safeError()));
      await api.clearLocalSubscription(9);
      final local = (await api.listSubscriptions()).singleWhere(
        (item) => item.isManual,
      );
      expect(local.id, 9);
      expect(local.nodeCount, 0);
      await expectLater(api.clearLocalSubscription(9), throwsA(_safeError()));
      expect(calls, [
        'GET /api/v1/subscriptions',
        'GET /api/v1/subscriptions',
        'DELETE /api/v1/subscriptions/9',
        'GET /api/v1/subscriptions',
        'GET /api/v1/subscriptions',
      ]);
    },
  );

  test('maps generation diagnostics to local advice without reflecting server text', () async {
    var status = 500;
    var code = 'GENERATE_FAILED';
    var diagnostic = '';
    var useDiagnostic = true;
    final api = await _serve((request) async {
      if (request.method == 'GET' && code != 'CONFIG_GENERATE_SETTINGS_ERROR') {
        await _json(request, _generateDefaults);
        return;
      }
      await request.drain<void>();
      await _json(request, {
        'error': {
          'code': code,
          'message': useDiagnostic ? '$_privateDetail $_token' : diagnostic,
          if (useDiagnostic) 'diagnostic': diagnostic,
        },
      }, status: status);
    });
    Future<void> check(String expected, {bool known = true}) => expectLater(
      api.generateConfiguration(),
      throwsA(
        _safeError(status: status, message: expected).having(
          configGenerationErrorMessage,
          'user-facing cause',
          known ? contains(expected) : isNull,
        ),
      ),
    );
    for (final (cause, expected) in [
      (
        'Could not generate outbounds: Proxy rules "$_privateDetail"  Enabled, but not tied to a valid policy group, complete the policy group configuration or disable the rule',
        '未绑定有效策略组',
      ),
      (
        'Could not generate outbounds: Proxy Groups $_token  Generate failed: No nodes available for the policy group',
        '策略组没有可用节点',
      ),
      (
        'Could not validate the DNS detour: DNS server $_token detour $_privateDetail includes a direct option. Choose a proxy-only outbound',
        '包含直连',
      ),
      (
        'Failed to generate DNS configuration: DNS leak protection requires an available remote DNS server.',
        '远程 DNS',
      ),
      (
        'TUN IPv6 address invalid: Host address must be filled in, not available',
        'TUN IPv6',
      ),
      (
        'Could not generate inbounds: Mixed entry port cannot connect to Ackwrap DNS port 1053  Conflict',
        'Mixed 端口',
      ),
      (
        'The device rules require TUN or TUN + Mixed to take over from Linux/ OpenWrt',
        '设备规则',
      ),
      (
        'MAC device rules cannot be combined with source address bypasses',
        '来源地址排除',
      ),
      (
        'MAC Device Rules cannot be activated with the exclusion of interfaces or direct links from sources',
        '流量排除',
      ),
      (
        'Could not write the temporary configuration file: $_privateDetail',
        '临时配置',
      ),
      (
        'Could not generate routing configuration: GeoIP Database is not ready, please sync Geo data first',
        '同步 Geo 数据库',
      ),
      (
        'Failed to generate DNS configuration: DNS Hosts mapping 8 has an invalid configuration: $_token',
        'DNS Hosts',
      ),
      ('Failed to save configuration generation parameters: $_token', '保存生成参数'),
    ]) {
      diagnostic = cause;
      await check(expected);
      useDiagnostic = false;
    }
    code = 'CONFIG_GENERATE_SETTINGS_ERROR';
    await check('读取生成参数');
    code = 'NO_ENABLED_NODES';
    status = 409;
    await check('没有可用节点');
    code = 'INVALID_REQUEST';
    status = 400;
    await check('生成参数无效');
    code = 'GENERATE_FAILED';
    status = 500;
    diagnostic = '$_privateDetail $_token';
    await check('HTTP 500', known: false);
    diagnostic = "TUN IPv6 address invalid: ${'x' * 8192}";
    await check('HTTP 500', known: false);
    diagnostic = 'TUN IPv6 address invalid: $_privateDetail';
    code = 'UNRELATED';
    await check('HTTP 500', known: false);
  });

  test(
    'locates sing-box validation failures without exposing raw details',
    () async {
      var diagnostic = '';
      final api = await _serve((request) async {
        if (request.method == 'GET') return _json(request, _generateDefaults);
        await request.drain<void>();
        await _json(request, {
          'valid': false,
          'error': 'Inline core configuration verification failed: $diagnostic',
        });
      });
      for (final (cause, expected) in [
        (
          'outbounds[2]: unknown outbound type: $_privateDetail',
          'outbounds[2]',
        ),
        (
          'initialize router: parse rule[3]: rule-set not found: $_token',
          '找不到规则集',
        ),
        ('duplicate outbound/endpoint tag: $_privateDetail', '名称重复'),
        ('initialize DNS server[0]: $_token', 'dns.servers[0]'),
        ('dns rule[1]: server not found: $_token', '找不到引用的 DNS 服务器'),
        ('inbounds[0].listen_port: $_token', 'inbounds[0].listen_port'),
        ('outbounds[1].$_privateDetail: $_token', 'outbounds[1]'),
        ('$_privateDetail $_token', '未通过 sing-box 校验'),
      ]) {
        diagnostic = cause;
        await expectLater(
          api.generateConfiguration(),
          throwsA(
            allOf(
              isA<ConfigValidationException>(),
              _safeError(message: expected),
            ),
          ),
        );
      }
    },
  );

  test('generates a loopback candidate without saving or reloading it', () async {
    final calls = <String>[];
    final bodies = <Map<String, Object?>>[];
    var valid = true;
    var defaults = _generateDefaults;
    var candidateLevel = 'warn';
    final DesktopConfigApi api = await _serve((request) async {
      calls.add('${request.method} ${request.uri}');
      expect(request.uri.path, '/api/v1/config/generate');
      if (request.method == 'GET') {
        await _json(request, defaults);
      } else {
        expect(request.method, 'POST');
        bodies.add(await _body(request));
        await _json(request, {
          'valid': valid,
          'config': {
            'log': {
              'level': candidateLevel,
              'timestamp': true,
              'output': 'logs/fixture.log',
            },
            'outbounds': [
              {
                'tag': 'fixture-node',
                'server': 'edge.fixture.invalid',
                'server_port': 443,
                'password': _privateDetail,
                'uuid': _privateDetail,
                'transport': {
                  'headers': {'Authorization': 'Bearer $_token'},
                },
              },
              {
                'type': 'selector',
                'tag': 'proxy',
                'outbounds': ['fixture-node'],
              },
            ],
            'route': {
              'rules': [
                {
                  'domain_suffix': ['fixture.invalid'],
                  'outbound': 'proxy',
                },
                {'network': 'udp', 'outbound': 'direct'},
                {'action': 'sniff'},
                {
                  'type': 'logical',
                  'rules': [
                    {
                      'source_ip_cidr': ['192.0.2.7/32'],
                    },
                  ],
                  'outbound': 'direct',
                },
              ],
              'rule_set': [
                {
                  'type': 'remote',
                  'url':
                      'https://fixture:$_privateDetail@rules.fixture.invalid/set.srs?token=$_token',
                },
              ],
              'final': 'proxy',
            },
          },
          'error': _privateDetail,
          'file_path': 'C:\\synthetic\\$_privateDetail',
        });
      }
    });

    final hints = await api.getGenerationDefaults();
    expect(hints.outbound, isNull); // custom labels are not echoed in the form
    expect(hints.mixedPort, 7443);
    expect(hints.logLevel, 'warn');
    final preview = await api.generateConfiguration();
    expect(preview.counts[ConfigModule.outbounds], 2);
    expect(preview.counts[ConfigModule.routingRules], 3);
    expect(preview.logLevel, 'warn');
    expect(preview.moduleData(ConfigModule.log), {
      'level': 'warn',
      'timestamp': true,
      'output': 'logs/fixture.log',
    });
    expect(preview.moduleData(ConfigModule.outbounds), [
      {
        'tag': 'fixture-node',
        'server': 'edge.fixture.invalid',
        'server_port': 443,
        'password': '[REDACTED]',
        'uuid': '[REDACTED]',
        'transport': {
          'headers': {'Authorization': '[REDACTED]'},
        },
      },
      {
        'type': 'selector',
        'tag': 'proxy',
        'outbounds': ['fixture-node'],
      },
    ]);
    expect(preview.moduleData(ConfigModule.ruleSets), [
      {
        'type': 'remote',
        'url': 'https://rules.fixture.invalid/set.srs?[REDACTED]',
      },
    ]);
    final details = jsonEncode(preview.config);
    expect(details, contains('"final":"proxy"'));
    expect(details, isNot(contains('192.0.2.7/32')));
    expect(details, isNot(contains(_privateDetail)));
    expect(details, isNot(contains(_token)));
    candidateLevel = _privateDetail;
    final sanitized = await api.generateConfiguration(
      mixedPort: 16800,
      outbound: 'direct',
      logLevel: 'info',
      tunIpv4: '198.18.1.1/30',
      tunIpv6: 'fd01::1/126',
    );
    expect(sanitized.logLevel, isNull);
    valid = false;
    await expectLater(
      api.generateConfiguration(),
      throwsA(_safeError(message: '未通过 sing-box 校验')),
    );
    // Unexpected values for known fields must not be sent back for generation.
    defaults = {..._generateDefaults, 'inbound_port': '7443'};
    await expectLater(
      api.generateConfiguration(),
      throwsA(
        _safeError().having(
          configGenerationErrorMessage,
          'invalid settings response',
          contains('配置数据不完整'),
        ),
      ),
    );
    await expectLater(
      api.generateConfiguration(mixedPort: 0),
      throwsA(_safeError()),
    );
    await expectLater(
      api.generateConfiguration(mixedPort: 65536),
      throwsA(_safeError()),
    );
    await expectLater(
      api.generateConfiguration(tunIpv4: 'fd00::1/126'),
      throwsA(_safeError()),
    );
    expect(bodies, [
      {..._generateDefaults, 'inbound_listen': '127.0.0.1'},
      {
        ..._generateDefaults,
        'inbound_listen': '127.0.0.1',
        'inbound_port': 16800,
        'default_outbound': 'direct',
        'log_level': 'info',
        'tun_ipv4_address': '198.18.1.1/30',
        'tun_ipv6_address': 'fd01::1/126',
      },
      {..._generateDefaults, 'inbound_listen': '127.0.0.1'},
    ]);
    expect(calls, [
      'GET /api/v1/config/generate',
      for (var i = 0; i < 3; i++) ...[
        'GET /api/v1/config/generate',
        'POST /api/v1/config/generate',
      ],
      'GET /api/v1/config/generate',
    ]);
  });

  test(
    'selects, saves and backs up config with Go-compatible filenames',
    () async {
      final calls = <String>[];
      var selectedValid = true;
      var applyStatus = HttpStatus.ok;
      var applied = true;
      final DesktopConfigApi api = await _serve((request) async {
        calls.add('${request.method} ${request.uri}');
        switch (request.uri.path) {
          case '/api/v1/config/files':
            await _json(request, [
              {
                'name': '现有.JSON',
                'path': 'C:\\synthetic\\$_privateDetail',
                'active': true,
                'size_bytes': 123,
                'updated_at': _date,
              },
            ]);
          case '/api/v1/config/active':
            expect(await _body(request), {'file_name': '现有.JSON'});
            await _json(request, {
              'file_name': '现有.JSON',
              'has_config': true,
              'validated': true,
              'valid': selectedValid,
            });
          case '/api/v1/config/apply':
            expect(await _body(request), {'file_name': '候选.json'});
            await _json(request, {
              'success': applied,
              'message': _privateDetail,
            }, status: applyStatus);
          case '/api/v1/config/backup':
            expect(await utf8.decoder.bind(request).join(), isEmpty);
            await _json(request, {'success': true});
          default:
            fail('Unexpected config request.');
        }
      });
      final file = (await api.listConfigFiles()).single;
      expect(file.name, '现有.JSON');
      expect(file.active, isTrue);
      expect(file.sizeBytes, 123);
      expect(file.updatedAt?.millisecondsSinceEpoch, _date);

      await api.selectConfig(' 现有.JSON ');
      await api.saveGeneratedConfig('  候选  ');
      await api.backupConfig();
      selectedValid = false;
      await expectLater(api.selectConfig('现有.JSON'), throwsA(_safeError()));
      applied = false;
      await expectLater(
        api.saveGeneratedConfig('候选.JSON'),
        throwsA(_safeError(message: '重新生成')),
      );
      applyStatus = HttpStatus.internalServerError;
      await expectLater(
        api.saveGeneratedConfig('候选'),
        throwsA(_safeError(status: applyStatus, message: '重新生成')),
      );
      for (final name in [
        '../path',
        r'..\path.json',
        'absolute/path.json',
        r'C:\path.json',
        'C:relative.json',
        '.',
        '..',
        '.json',
        'stem..json',
        'stem .json',
        'archive.bak.json',
        'Config.Backup.12.JSON',
        'CON',
        'COM4.temp.json',
        'LPT9.json',
        'bad\u009f.json',
        '${'汉' * 124}.json',
      ]) {
        await expectLater(api.selectConfig(name), throwsA(_safeError()));
        await expectLater(api.saveGeneratedConfig(name), throwsA(_safeError()));
      }
      expect(calls, [
        'GET /api/v1/config/files?validate=false',
        'PUT /api/v1/config/active',
        'POST /api/v1/config/apply',
        'POST /api/v1/config/backup',
        'PUT /api/v1/config/active',
        'POST /api/v1/config/apply',
        'POST /api/v1/config/apply',
      ]);
    },
  );

  test(
    'reads only safe backup metadata and restores with a bodyless POST',
    () async {
      final calls = <String>[];
      var id = 0;
      var valid = true;
      var accepted = true;
      final DesktopConfigApi api = await _serve((request) async {
        calls.add('${request.method} ${request.uri}');
        switch (request.uri.path) {
          case '/api/v1/config/backups':
            expect(await utf8.decoder.bind(request).join(), isEmpty);
            final name = valid ? 'fixture.JSON' : '../$_privateDetail.json';
            await _json(request, [
              {
                'id': ++id,
                'config_name': name,
                'file_name': '$name.20261102.bak.json',
                'path': 'C:\\synthetic\\$_privateDetail',
                'backup_date': '2026-11-02',
                'size_bytes': 123,
                'created_at': _date,
              },
            ]);
          case '/api/v1/config/restore':
            expect(await utf8.decoder.bind(request).join(), isEmpty);
            await _json(request, {
              'success': accepted,
              'message': _privateDetail,
            });
          default:
            fail('Unexpected backup request.');
        }
      });
      final backup = (await api.listConfigBackups()).single;
      expect(backup, (await api.listConfigBackups()).single);
      expect(backup.configName, 'fixture.JSON');
      expect(backup.fileName, 'fixture.JSON.20261102.bak.json');
      expect(backup.createdAt.millisecondsSinceEpoch, _date);
      expect(backup.sizeBytes, 123);
      expect(backup.toString(), isNot(contains(_privateDetail)));
      await api.restoreLatestConfigBackup();
      accepted = false;
      await expectLater(api.restoreLatestConfigBackup(), throwsA(_safeError()));
      valid = false;
      await expectLater(api.listConfigBackups(), throwsA(_safeError()));
      expect(calls, [
        'GET /api/v1/config/backups',
        'GET /api/v1/config/backups',
        'POST /api/v1/config/restore',
        'POST /api/v1/config/restore',
        'GET /api/v1/config/backups',
      ]);
    },
  );
}

Future<AckwrapApi> _serve(Future<void> Function(HttpRequest) handle) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() => server.close(force: true));
  server.listen((request) {
    expect(
      request.headers.value(HttpHeaders.authorizationHeader),
      'Bearer $_token',
    );
    expect(request.headers.value(HttpHeaders.cookieHeader), isNull);
    unawaited(handle(request));
  });
  final api = AckwrapApi(
    baseUri: Uri(scheme: 'http', host: '127.0.0.1', port: server.port),
    token: _token,
  );
  addTearDown(api.close);
  return api;
}

Future<Map<String, Object?>> _body(HttpRequest request) async {
  expect(request.headers.contentType?.mimeType, 'application/json');
  return jsonDecode(await utf8.decoder.bind(request).join())
      as Map<String, Object?>;
}

Future<void> _json(
  HttpRequest request,
  Object? data, {
  int status = HttpStatus.ok,
}) async {
  request.response.statusCode = status;
  request.response.headers.contentType = ContentType.json;
  request.response.write(jsonEncode(data));
  await request.response.close();
}

TypeMatcher<ApiException> _safeError({int? status, String message = ''}) =>
    isA<ApiException>()
        .having((error) => error.statusCode, 'statusCode', status)
        .having(
          (error) => error.message,
          'message',
          allOf(
            contains(message),
            isNot(contains(_privateDetail)),
            isNot(contains(_token)),
          ),
        );
