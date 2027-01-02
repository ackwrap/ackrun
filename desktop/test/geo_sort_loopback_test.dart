import 'dart:convert';
import 'dart:io';

import 'package:ackwrap_desktop/ackwrap_api.dart';
import 'package:ackwrap_desktop/dns_api.dart';
import 'package:ackwrap_desktop/routing_api.dart';
import 'package:ackwrap_desktop/ui/dns_page.dart';
import 'package:ackwrap_desktop/ui/routing_page.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  for (final width in [1440.0, 420.0]) {
    testWidgets('Geo controls use loopback HTTP at ${width.toInt()} px', (
      tester,
    ) async {
      _size(tester, width);
      await _withFixture(tester, (fixture, client) async {
        final api = RoutingApi(client.workspaceRequest);
        final useSocket = width >= 640;
        final events = useSocket ? client.events().asBroadcastStream() : null;
        await tester.pumpWidget(
          _host(
            RoutingPage(api: api, realtimeEvents: events),
            dark: width < 640,
          ),
        );
        await _until(tester, () => _text('1 / 2 可用'));
        if (useSocket) await _until(tester, () => fixture.socket != null);
        await _tap(tester, _key('routing-geo-disclosure'));
        final ip = _key('geo-asset:11'), site = _key('geo-asset:12');
        expect(_key('geo-lookup-target'), findsNothing);
        await _tap(tester, _key('geo-query:11'));
        await _tap(tester, _key('geo-query:12'));
        final target = _key('geo-lookup-target'),
            resolve = _key('geo-lookup-dns');
        if (width >= 640) {
          expect(
            tester.getTopLeft(site).dx,
            greaterThan(tester.getTopLeft(ip).dx),
          );
          expect(
            tester.getTopLeft(resolve).dx,
            greaterThan(tester.getTopLeft(target).dx),
          );
        } else {
          expect(
            tester.getTopLeft(site).dy,
            greaterThan(tester.getTopLeft(ip).dy),
          );
          expect(
            tester.getTopLeft(resolve).dy,
            greaterThan(tester.getTopLeft(target).dy),
          );
        }
        expect(
          tester
              .widget<AckwrapActionButton>(_key('geosite-lookup-submit'))
              .onPressed,
          isNull,
        );
        expect(
          fixture.calls.any((call) => call.path.contains('/geo/')),
          isFalse,
        );
        expect(fixture.writes, isEmpty);

        await tester.enterText(
          target,
          'https://fixture.example/?token=synthetic',
        );
        await _tap(tester, _key('geo-lookup-submit'));
        expect(_text('请输入域名或 IP，不含 URL 路径。'), isTrue);
        expect(fixture.forPath('rules/geo/lookup'), isEmpty);
        await tester.enterText(target, 'fixture.example');
        await _choose(tester, resolve, 'system');
        await _tap(tester, _key('geo-lookup-submit'));
        await _until(tester, () => _shown(_key('geo-lookup-dialog')));
        expect(_text('Geo 查询结果 · fixture.example'), isTrue);
        expect(_text('192.0.2.4 => fixture'), isTrue);
        expect(_text('GeoSite 命中'), isTrue);
        expect(_text('category-test (fixture.example)'), isTrue);
        expect(find.textContaining(_private), findsNothing);
        expect(fixture.forPath('rules/geo/lookup').single.query, {
          'target': 'fixture.example',
          'dns_server': 'system',
        });
        await _escape(tester);
        await _tap(tester, _key('routing-geo-disclosure'));
        await _tap(tester, _key('routing-geo-disclosure'));
        expect(
          tester.widget<TextFormField>(target).controller!.text,
          'fixture.example',
        );

        await _assetAction(tester, site, 'GeoSite', '更新');
        await _until(tester, () => _text('Geo 数据库已开始更新'));
        expect(fixture.writes.single.path, 'rules/geo/12/sync');
        expect(fixture.writes.single.body, isNull);
        await tester.runAsync(() async {
          fixture.geo[12] = {
            ...fixture.geo[12]!,
            'available': true,
            'sync_status': 'updated',
            'updated_at': 43,
          };
        });
        await tester.pump(const Duration(seconds: 2));
        await _until(tester, () => _text('2 / 2 可用'));

        final tag = _key('geosite-lookup-tag');
        await tester.ensureVisible(tag);
        await tester.enterText(tag, 'cate');
        await _tap(tester, _key('geosite-lookup-submit'));
        await _until(tester, () => _text('未找到精确 GeoSite tag。'));
        await _tap(
          tester,
          find.widgetWithText(AckwrapActionButton, 'category-test'),
        );
        await _until(tester, () => _text('category-test · 共 101 条'));
        await _tap(tester, find.text('下一页'));
        await _until(tester, () => _text('101–101 / 101'));
        await _tap(tester, find.text('上一页'));
        await _until(tester, () => _text('1–100 / 101'));
        expect(
          fixture.forPath('rules/geo/domains').map((entry) => entry.query),
          [
            {'tag': 'cate', 'limit': '100', 'offset': '0'},
            {'tag': 'category-test', 'limit': '100', 'offset': '0'},
            {'tag': 'category-test', 'limit': '100', 'offset': '100'},
            {'tag': 'category-test', 'limit': '100', 'offset': '0'},
          ],
        );
        await _escape(tester);

        await _assetAction(tester, ip, 'GeoIP', '自动更新');
        await _choose(tester, _key('geo-schedule-mode'), 'monthly');
        await tester.enterText(_key('geo-schedule-time'), '09:12:34');
        await tester.enterText(_key('geo-schedule-day'), '0');
        await _tap(tester, _key('geo-schedule-save'));
        expect(_text('请输入 1–31。'), isTrue);
        expect(fixture.writes, hasLength(1));
        await tester.enterText(_key('geo-schedule-day'), '12');
        await _tap(tester, find.text('下载走代理'));
        await _tap(tester, _key('geo-schedule-save'));
        await _until(tester, () => _text('GeoIP 自动更新设置已保存'));
        expect(fixture.forPath('rules/geo/11').single.body, {
          'sync_mode': 'monthly',
          'sync_time': '09:12:34',
          'sync_weekday': 12,
          'use_proxy': true,
        });
        expect(
          fixture
              .calls[fixture.calls.indexOf(
                    fixture.forPath('rules/geo/11').single,
                  ) +
                  1]
              .target,
          'GET /api/v1/rules/geo',
        );
        await tester.runAsync(() async {
          fixture.geo[11] = {
            ...fixture.geo[11]!,
            'sync_status': 'updated',
            'updated_at': 75,
          };
        });
        await tester.pump(const Duration(seconds: 2));
        await _until(tester, () => _text('更新全部'));

        // The failure body contains an intentionally private marker.
        fixture.failOnce = 'POST /api/v1/rules/geo/sync';
        await _tap(tester, find.text('更新全部'));
        await _until(tester, () => _text('未能确认更新已开始，正在重新读取状态。'));
        await _tap(tester, find.text('更新全部'));
        await _until(
          tester,
          () => fixture.forPath('rules/geo/sync').length == 2,
        );
        if (useSocket) {
          await tester.runAsync(() async {
            fixture.geoEvent(11, 'syncing', 37.5);
          });
          await _until(tester, () => _text('更新中 38%'));
        }
        await tester.runAsync(() async {
          fixture.completeBatch();
        });
        if (!useSocket) await tester.pump(const Duration(seconds: 2));
        await _until(tester, () => _text('1 项更新失败'));
        if (useSocket) expect(_text('Geo 数据库更新完成，1 项失败'), isTrue);
        expect(_text('更新失败，请检查网络或下载代理设置。现有缓存仍可查询。'), isTrue);
        expect(find.textContaining(_private), findsNothing);
        expect(fixture.writes.map((item) => item.target), [
          'POST /api/v1/rules/geo/12/sync',
          'PUT /api/v1/rules/geo/11',
          'POST /api/v1/rules/geo/sync',
          'POST /api/v1/rules/geo/sync',
        ]);
      });
    });

    testWidgets(
      'rule and DNS ordering sends complete orders at ${width.toInt()} px',
      (tester) async {
        _size(tester, width);
        await _withFixture(tester, (fixture, client) async {
          final routing = RoutingApi(client.workspaceRequest);
          await tester.pumpWidget(
            _host(RoutingPage(api: routing), dark: width < 640),
          );
          await _until(tester, () => _shown(_key('routing-order:2')));
          expect(find.byTooltip('固定在首位'), findsOneWidget);
          expect(find.byTooltip('固定在末位'), findsOneWidget);
          expect(_shown(_key('routing-order:1')), isFalse);
          if (width >= 640) {
            await _drag(
              tester,
              _key('routing-order:2'),
              _key('routing-rule:3'),
            );
          } else {
            await _tap(tester, _key('routing-order:2'));
            await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
          }
          await _until(tester, () => _text('规则顺序已保存，将自动应用。'));
          expect(fixture.forPath('rules/reorder').single.body, {
            'ids': [1, 3, 2, 4],
          });
          expect(
            tester.getTopLeft(_key('routing-rule:3')).dy,
            lessThan(tester.getTopLeft(_key('routing-rule:2')).dy),
          );

          fixture.failOnce = 'POST /api/v1/rules/reorder';
          await _tap(tester, _key('routing-order:2'));
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
          await _until(tester, () => _text('未能确认规则排序结果，正在重新读取。'));
          await _until(tester, () => fixture.forPath('rules').length >= 5);
          expect(fixture.rules.map((row) => row['id']), [1, 3, 2, 4]);

          final dns = DnsApi(
            client.workspaceRequest,
            management: client.callManagement,
          );
          await tester.pumpWidget(_host(DnsPage(api: dns), dark: width < 640));
          await _until(tester, () => _shown(_key('dns-server-order:21')));
          expect(find.byTooltip('旧版 FakeIP 不参与排序'), findsOneWidget);
          expect(find.byTooltip('系统 FakeIP 固定在末位'), findsOneWidget);
          if (width >= 640) {
            await _drag(
              tester,
              _key('dns-server-order:21'),
              _key('dns-server-22'),
            );
          } else {
            expect(find.byType(AckwrapMobileTable), findsNWidgets(3));
            expect(find.byType(AckwrapTableCard), findsNothing);
            await _tap(tester, _key('dns-server-order:21'));
            await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
          }
          await _until(tester, () => _text('DNS 服务器顺序已保存。'));
          expect(fixture.forPath('dns/servers/reorder').single.body, [
            22,
            21,
            23,
          ]);
          expect(
            tester.getTopLeft(_key('dns-server-22')).dy,
            lessThan(tester.getTopLeft(_key('dns-server-21')).dy),
          );

          expect(_shown(_key('dns-rule-32')), isFalse);
          if (width >= 640) {
            expect(
              tester
                  .widget<AckwrapIconAction>(_key('dns-rule-order:33:1'))
                  .onPressed,
              isNull,
            );
          } else {
            expect(
              tester
                  .widget<AckwrapMobileIconBtn>(_key('dns-rule-order:33:1'))
                  .onPressed,
              isNull,
            );
          }
          await _tap(tester, _key('dns-rule-order:31:1'));
          await _until(tester, () => _text('DNS 规则顺序已保存。'));
          expect(fixture.forPath('dns/rules/reorder').single.body, [
            33,
            32,
            31,
            34,
          ]);
          expect(
            tester.getTopLeft(_key('dns-rule-33')).dy,
            lessThan(tester.getTopLeft(_key('dns-rule-31')).dy),
          );
          expect(_shown(_key('dns-system-rule')), isTrue);
          final posts = fixture.writes.where(
            (call) => call.path.endsWith('/reorder'),
          );
          for (final call in posts.where(
            (call) => call != fixture.forPath('rules/reorder').last,
          )) {
            final prefix = call.path.substring(
              0,
              call.path.length - '/reorder'.length,
            );
            final index = fixture.calls.indexOf(call);
            expect(fixture.calls[index - 1].path, prefix);
            expect(fixture.calls[index + 1].path, prefix);
          }

          fixture.failOnce = 'POST /api/v1/dns/rules/reorder';
          await _tap(tester, _key('dns-rule-order:31:-1'));
          await _until(tester, () => _text('未确认 DNS 排序结果，请刷新后核对。'));
          await _until(tester, () => _shown(_key('dns-rule-33')));
          expect(fixture.forPath('dns/rules/reorder').last.body, [
            31,
            32,
            33,
            34,
          ]);
          expect(fixture.dnsRules.map((row) => row['id']), [33, 32, 31, 34]);
          expect(
            tester.getTopLeft(_key('dns-rule-33')).dy,
            lessThan(tester.getTopLeft(_key('dns-rule-31')).dy),
          );
        });
      },
    );
  }
}

const _token = 'synthetic-geo-order';
const _private = 'https://example.invalid/?token=private-synthetic';

Future<void> _withFixture(
  WidgetTester tester,
  Future<void> Function(_Fixture, AckwrapApi) scenario,
) async {
  final fixture = _Fixture();
  final server = (await tester.runAsync(() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(fixture.handle);
    return server;
  }))!;
  final client = AckwrapApi(
    baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
    token: _token,
  );
  try {
    await scenario(fixture, client);
    expect(fixture.unexpected, isEmpty);
    expect(tester.takeException(), isNull);
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    client.close();
    await tester.runAsync(() async {
      await fixture.socket?.close();
      await server.close(force: true);
    });
  }
}

void _size(WidgetTester tester, double width) {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = Size(width, 900);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}

Widget _host(Widget page, {required bool dark}) => MaterialApp(
  theme: ackwrapTheme(dark ? Brightness.dark : Brightness.light),
  builder: (_, child) => AckwrapToastHost(child: child!),
  home: Scaffold(body: page),
);

Finder _key(String key) => find.byKey(ValueKey(key));
bool _shown(Finder finder) => finder.evaluate().isNotEmpty;
bool _text(String value) => _shown(find.text(value));

Future<void> _until(WidgetTester tester, bool Function() ready) async {
  for (var attempt = 0; attempt < 120; attempt++) {
    await tester.pump(const Duration(milliseconds: 16));
    if (ready()) {
      await tester.pump(const Duration(milliseconds: 250));
      return;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 8)),
    );
  }
  fail('Expected UI readback did not appear.');
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await Scrollable.ensureVisible(tester.element(finder), alignment: .5);
  await tester.pump(const Duration(milliseconds: 250));
  await Scrollable.ensureVisible(tester.element(finder), alignment: .5);
  await tester.pump();
  await tester.tap(finder);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 250));
}

Future<void> _escape(WidgetTester tester) async {
  await tester.sendKeyEvent(LogicalKeyboardKey.escape);
  await tester.pumpAndSettle();
}

Future<void> _choose(WidgetTester tester, Finder field, String value) async {
  await _tap(tester, field);
  await _tap(tester, find.text(value).last);
}

Future<void> _assetAction(
  WidgetTester tester,
  Finder card,
  String name,
  String label,
) async {
  final menu = find.descendant(of: card, matching: find.byTooltip('展开$name操作'));
  if (_shown(menu)) {
    await _tap(tester, menu);
    await _tap(tester, find.widgetWithText(MenuItemButton, label));
  } else {
    await _tap(tester, find.descendant(of: card, matching: find.text(label)));
  }
}

Future<void> _drag(WidgetTester tester, Finder handle, Finder row) async {
  await tester.ensureVisible(row);
  await tester.ensureVisible(handle);
  await tester.pump();
  final from = tester.getCenter(handle);
  final r = tester.getRect(row);
  final mouse = await tester.startGesture(from, kind: PointerDeviceKind.mouse);
  await mouse.moveBy(const Offset(0, 12));
  await tester.pump();
  await mouse.moveTo(Offset(from.dx, r.center.dy));
  await tester.pump();
  await mouse.up();
  await tester.pump();
}

typedef _Call = ({
  String method,
  String path,
  String target,
  Map<String, String> query,
  Object? body,
});

class _Fixture {
  final calls = <_Call>[], unexpected = <String>[];
  final geo = {
    11: _geo(11, 'GeoIP', 'geoip', true),
    12: _geo(12, 'GeoSite', 'geosite', false),
  };
  List<Map<String, Object?>> rules = [
    _rule(1, sys: 'ad_block'),
    _rule(2),
    _rule(3),
    _rule(4, sys: 'global_direct'),
  ];
  List<Map<String, Object?>> servers = [
    _server(21, 'local'),
    _server(22, 'local'),
    _server(23, 'fakeip'),
  ];
  List<Map<String, Object?>> dnsRules = [
    _dnsRule(31),
    _dnsRule(32, hidden: true),
    _dnsRule(33),
    _dnsRule(34, fake: true),
  ];
  String? failOnce;
  WebSocket? socket;
  List<_Call> get writes =>
      calls.where((call) => call.method != 'GET').toList();
  List<_Call> forPath(String path) =>
      calls.where((call) => call.path == path).toList();

  Future<void> handle(HttpRequest req) async {
    if (req.uri.path == '/api/v1/realtime/ws' &&
        req.headers.value('authorization') == 'Bearer $_token') {
      socket = await WebSocketTransformer.upgrade(req);
      socket!.listen((_) {});
      return;
    }
    final response = req.response;
    response.headers.contentType = ContentType.json;
    final path = req.uri.path.replaceFirst('/api/v1/', '');
    final target = '${req.method} ${req.uri.path}';
    try {
      if (req.headers.value('authorization') != 'Bearer $_token') {
        throw StateError('auth');
      }
      final text = await utf8.decoder.bind(req).join();
      final body = text.isEmpty ? null : jsonDecode(text);
      final query = req.uri.queryParameters;
      calls.add((
        method: req.method,
        path: path,
        target: target,
        query: query,
        body: body,
      ));
      if (failOnce == target) {
        failOnce = null;
        response.statusCode = 500;
        response.write(
          jsonEncode({
            'error': {'message': _private},
          }),
        );
      } else {
        final result = switch ((req.method, path)) {
          ('GET', 'rules') => rules,
          ('GET', 'rules/subscriptions') => [],
          ('GET', 'rules/geo') => geo.values.toList(),
          ('GET', 'rules/geo/lookup') => {
            'target': query['target'],
            'target_type': 'domain',
            'resolved_ips': ['192.0.2.4'],
            'geoip_matches': ['192.0.2.4 => fixture'],
            'geosite_matches': ['category-test (fixture.example)'],
            'geo_assets': [
              {
                'name': 'GeoIP',
                'ready': true,
                'updated_at': 42,
                'error': _private,
              },
            ],
            'message': '查询完成',
          },
          ('GET', 'rules/geo/domains') => _domainPage(query),
          ('PUT', 'rules/geo/11') => _saveGeo(body),
          ('POST', 'rules/geo/12/sync') => _startGeo(12),
          ('POST', 'rules/geo/sync') => _startGeo(11),
          ('POST', 'rules/reorder') => _reorder(
            'routing',
            (body as Map)['ids'],
          ),
          ('GET', 'dns/servers') => servers,
          ('GET', 'dns/rules') => dnsRules,
          ('GET', 'dns/hosts') => [],
          ('GET', 'dns/global') => _dnsGlobal,
          ('POST', 'dns/servers/reorder') => _reorder('servers', body),
          ('POST', 'dns/rules/reorder') => _reorder('dnsRules', body),
          _ => throw StateError('unexpected'),
        };
        response.write(jsonEncode(result));
      }
    } catch (_) {
      unexpected.add(target);
      response.statusCode = 500;
      response.write('{}');
    } finally {
      await response.close();
    }
  }

  Object _saveGeo(Object? body) {
    final patch = body as Map<String, Object?>;
    if (patch.containsKey('url') || patch.containsKey('source')) {
      throw StateError('unexpected field');
    }
    final saved = geo[11] = {...geo[11]!, ...patch, 'updated_at': 44};
    _startGeo(11);
    return saved;
  }

  Object _startGeo(int id) {
    geo[id] = {...geo[id]!, 'sync_status': 'syncing', 'updated_at': 45};
    return {'success': true};
  }

  void geoEvent(int id, String status, num progress) {
    socket?.add(
      jsonEncode({
        'type': 'geo.sync',
        'data': {
          'id': id,
          'status': status,
          'progress': progress,
          'error': _private,
        },
      }),
    );
  }

  void completeBatch() {
    geo[11] = {...geo[11]!, 'sync_status': 'updated', 'updated_at': 81};
    geo[12] = {
      ...geo[12]!,
      'sync_status': 'failed',
      'sync_error': _private,
      'updated_at': 82,
    };
    geoEvent(11, 'updated', 100);
    geoEvent(12, 'failed', 0);
    socket?.add(
      jsonEncode({
        'type': 'geo.sync_all',
        'data': {'status': 'completed', 'total': 2, 'failed': 1},
      }),
    );
  }

  Object _reorder(String kind, Object? next) {
    final idList = (next as List).cast<int>();
    final items = switch (kind) {
      'routing' => rules,
      'servers' => servers,
      _ => dnsRules,
    };
    if (items.length != idList.length ||
        idList.toSet().length != idList.length) {
      throw StateError('incomplete');
    }
    final byId = {for (final row in items) row['id']: row};
    final ordered = [
      for (final (index, id) in idList.indexed)
        {...byId[id]!, 'priority': index + 1},
    ];
    switch (kind) {
      case 'routing':
        rules = ordered;
      case 'servers':
        servers = ordered;
      default:
        dnsRules = ordered;
    }
    return {'success': true};
  }

  Object _domainPage(Map<String, String> query) {
    final match = query['tag'] == 'category-test';
    final offset = int.parse(query['offset']!);
    return {
      'tag': query['tag'],
      'total': match ? 101 : 0,
      'offset': offset,
      'limit': 100,
      'ready': true,
      'suggestions': match ? [] : ['category-test'],
      'items': [
        if (match)
          for (var i = offset; i < (offset == 0 ? 100 : 101); i++)
            {'type': 'domain', 'value': 'entry-$i.example'},
      ],
      'message': match ? '查询完成' : '未找到精确 geosite tag',
    };
  }
}

Map<String, Object?> _geo(int id, String label, String type, bool ready) => {
  'id': id,
  'name': label,
  'type': type,
  'available': ready,
  'source': 'sagernet',
  'url': _private,
  'local_path': ready ? 'hidden-cache.db' : '',
  'sync_status': ready ? 'updated' : 'idle',
  'updated_at': 42,
  'sync_time': '03:30:00',
  'sync_weekday': 0,
  'sync_mode': 'daily',
  'use_proxy': false,
};

Map<String, Object?> _rule(int id, {String? sys}) => {
  'id': id,
  'name': '规则 $id',
  'enabled': true,
  'priority': id,
  'is_system': sys != null,
  'rule_type': sys == 'global_direct' ? 'fallback' : 'domain',
  'values': ['fixture.example'],
  'outbound': 'direct',
  'invert': false,
  'system_key': ?sys,
};

Map<String, Object?> _server(int id, String type) => {
  'id': id,
  'tag': 'fixture-$id',
  'server_type': type,
  'enabled': true,
  'address': '',
  'address_resolver': '',
  'address_strategy': '',
  'detour': '',
  'strategy': '',
  'client_subnet': '',
  'options_json': '{}',
  'priority': id,
};

Map<String, Object?> _dnsRule(
  int id, {
  bool hidden = false,
  bool fake = false,
}) => {
  'id': id,
  'server': fake ? 'fixture-23' : 'fixture-21',
  'rule_type': 'default',
  'enabled': true,
  'priority': id,
  'conditions_json': hidden
      ? '{"outbound":["any"]}'
      : '{"domain":["fixture.example"]}',
  'disable_cache': false,
  'rewrite_ttl': 0,
  'client_subnet': '',
};

const _dnsGlobal = {
  'enabled': true,
  'final': 'fixture-21',
  'proxy_final': '',
  'strategy': 'prefer_ipv4',
  'disable_cache': false,
  'disable_expire': false,
  'independent_cache': false,
  'independent_cache_supported': true,
  'reverse_mapping': false,
  'cache_capacity': 4096,
  'client_subnet': '',
  'fakeip_enabled': true,
  'fakeip_inet4_range': '198.18.0.1/16',
  'fakeip_inet6_range': 'fc00::/18',
};
