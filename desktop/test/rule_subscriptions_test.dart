import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ackwrap_desktop/ackwrap_api.dart';
import 'package:ackwrap_desktop/routing_api.dart';
import 'package:ackwrap_desktop/ui/routing_page.dart';
import 'package:ackwrap_desktop/ui/source_group_widgets.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // This suite only opens sockets for the explicitly bound loopback fixture.
  HttpOverrides.global = null;

  test(
    'all seven subscription routes use authenticated loopback HTTP',
    () async {
      final fixture = _Fixture();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      const token = 'test-rule-subscription-token';
      final serving = server.listen((request) async {
        final path = request.uri.pathSegments;
        final text = await utf8.decoder.bind(request).join();
        final authorized =
            request.headers.value('authorization') == 'Bearer $token';
        try {
          if (!authorized || path.take(2).join('/') != 'api/v1') {
            request.response.statusCode = 401;
          } else {
            final data = await fixture.request(
              request.method,
              path.skip(2).toList(),
              query: request.uri.hasQuery ? request.uri.queryParameters : null,
              body: text.isEmpty
                  ? null
                  : (jsonDecode(text) as Map<String, Object?>),
            );
            request.response.headers.contentType = ContentType.json;
            request.response.write(jsonEncode(data));
          }
        } catch (_) {
          request.response.statusCode = 500;
        } finally {
          await request.response.close();
        }
      });
      final transport = AckwrapApi(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
        token: token,
      );
      addTearDown(() async {
        transport.close();
        await serving.cancel();
        await server.close(force: true);
      });
      final api = RoutingApi(transport.workspaceRequest);
      final original = (await api.listRuleSubscriptions()).single;
      expect(original.canEdit, isTrue);
      final preview = await api.previewRuleSubscription(original);
      expect(preview.partial, isTrue);
      expect(preview.json, contains('docs.example'));
      expect(preview.json, isNot(contains(_privateExample)));
      expect(preview.json, isNot(contains('password')));
      expect(preview.json, isNot(contains('outbounds')));
      final created = await api.createRuleSubscription(_draft());
      final updated = await api.updateRuleSubscription(
        created,
        _draft(url: '', name: 'Renamed'),
      );
      final disabled = await api.toggleRuleSubscription(updated);
      expect(disabled.enabled, isFalse);
      await api.syncRuleSubscription(disabled);
      await api.syncAllRuleSubscriptions();
      await api.deleteRuleSubscription(disabled);
      expect((await api.listRuleSubscriptions()).map((item) => item.id), [1]);
      expect(fixture.calls.map((call) => call.target), [
        'GET /rules/subscriptions',
        'GET /rules/subscriptions/1/content',
        'POST /rules/subscriptions',
        'GET /rules/subscriptions',
        'PUT /rules/subscriptions/2',
        'GET /rules/subscriptions',
        'PUT /rules/subscriptions/2',
        'POST /rules/subscriptions/2/sync',
        'POST /rules/subscriptions/sync',
        'GET /rules/subscriptions',
        'DELETE /rules/subscriptions/2',
        'GET /rules/subscriptions',
      ]);
      expect(fixture.writes[1].body, {
        ...fixture.writes.first.body!,
        'name': 'Renamed',
      });
      expect(fixture.writes[2].body, {
        ...fixture.writes[1].body!,
        'enabled': false,
      });
      expect(fixture.calls.every((call) => call.query == null), isTrue);
      expect(fixture.writes.skip(3).every((call) => call.body == null), isTrue);
    },
  );

  testWidgets(
    'adds with a reference, edits without revealing the address, toggles and deletes',
    (tester) async {
      _setSize(tester, const Size(1120, 900));
      final fixture = _Fixture();
      await tester.pumpWidget(_host(fixture.api));
      await tester.pumpAndSettle();
      expect(fixture.writes, isEmpty);
      expect(find.text('地址已隐藏'), findsOneWidget);
      expect(find.textContaining(_privateExample), findsNothing);
      await _tap(tester, find.text('支持的格式'));
      expect(find.textContaining('Clash Rule Provider YAML'), findsOneWidget);
      expect(fixture.writes, isEmpty);

      await _tap(tester, find.text('新增订阅'));
      await _tap(tester, _key('rule-subscription-save'));
      expect(find.text('请输入订阅名称。'), findsOneWidget);
      expect(find.text('请输入有效的 HTTP(S) 下载地址。'), findsOneWidget);
      expect(fixture.writes, isEmpty);
      await tester.enterText(_key('rule-subscription-name'), ' Added rules ');
      await tester.enterText(_key('rule-subscription-tag'), 'added-rules');
      await tester.enterText(_key('rule-subscription-url'), _newUrl);
      await _choose(tester, 'rule-subscription-format', 'clash');
      await _choose(tester, 'rule-subscription-cycle', 'weekly');
      await tester.enterText(_key('rule-subscription-time'), '02:03:04');
      await tester.enterText(_key('rule-subscription-day'), '7');
      await _tap(tester, _key('rule-subscription-save'));
      expect(find.text('请输入 0–6（0 为星期日）。'), findsOneWidget);
      expect(fixture.writes, isEmpty);
      await tester.enterText(_key('rule-subscription-day'), '2');
      await _tap(tester, find.text('下载走代理'));
      await _choose(tester, 'rule-subscription-outbound', 'bypass');
      await _tap(tester, _key('rule-subscription-save'));
      expect(fixture.writes.map((call) => call.target), [
        'POST /rules/subscriptions',
        'POST /rules',
      ]);
      expect(fixture.writes.first.body, {
        'name': 'Added rules',
        'tag': 'added-rules',
        'url': _newUrl,
        'enabled': true,
        'format': 'clash',
        'use_proxy': true,
        'sync_mode': 'weekly',
        'sync_time': '02:03:04',
        'sync_weekday': 2,
      });
      expect(fixture.writes.last.body, {
        'name': 'Added rules',
        'enabled': true,
        'priority': 0,
        'rule_type': 'rule_set',
        'values': ['added-rules'],
        'outbound': 'bypass',
        'invert': false,
      });
      expect(find.text('引用规则已生成，将自动应用。'), findsOneWidget);

      await _manage(tester, 2, '编辑订阅');
      final url = _key('rule-subscription-url');
      expect(
        tester
            .widget<EditableText>(
              find.descendant(of: url, matching: find.byType(EditableText)),
            )
            .obscureText,
        isTrue,
      );
      expect(tester.widget<TextFormField>(url).controller!.text, isEmpty);
      expect(find.textContaining(_newUrl), findsNothing);
      expect(find.text('留空保留原地址'), findsOneWidget);
      await tester.enterText(_key('rule-subscription-name'), 'Updated rules');
      await _choose(tester, 'rule-subscription-cycle', 'monthly');
      await tester.enterText(_key('rule-subscription-day'), '31');
      await _tap(tester, _key('rule-subscription-save'));
      expect(fixture.writes.last.body?['url'], _newUrl);
      expect(fixture.writes.last.body?['sync_weekday'], 31);
      expect(find.text('每月 31 日 / 02:03:04'), findsOneWidget);
      await _manage(tester, 2, '停用');
      expect(fixture.writes.last.target, 'PUT /rules/subscriptions/2');
      expect(fixture.writes.last.body?['enabled'], isFalse);
      await _manage(tester, 2, '删除订阅');
      expect(_key('rule-subscription-delete'), findsOneWidget);
      final before = fixture.writes.length;
      await _tap(tester, find.text('取消'));
      expect(fixture.writes.length, before);
      await _manage(tester, 2, '删除订阅');
      await _tap(tester, find.text('确认删除'));
      expect(fixture.writes.last.target, 'DELETE /rules/subscriptions/2');
      expect(_key('rule-subscription-manage:2'), findsNothing);
      expect(find.text('规则订阅已删除'), findsOneWidget);
      expect(fixture.rules.single['outbound'], 'bypass');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'reports server sync through realtime and fallbacks; preview reads only on demand',
    (tester) async {
      _setSize(tester, const Size(1120, 900));
      final fixture = _Fixture()..subscriptions[2] = _row(2, format: 'binary');
      final events = StreamController<RealtimeEvent>.broadcast();
      addTearDown(events.close);
      await tester.pumpWidget(_host(fixture.api, events: events.stream));
      await tester.pumpAndSettle();
      expect(fixture.contentReads, 0);
      await _manage(tester, 1, '预览 JSON');
      expect(fixture.contentReads, 1);
      expect(fixture.writes, isEmpty);
      final json = tester
          .widget<TextFormField>(_key('rule-subscription-json'))
          .initialValue!;
      expect(json, contains('docs.example'));
      expect(json, isNot(contains(_privateExample)));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await _tap(tester, _key('rule-subscription-manage:2'));
      expect(
        tester
            .widget<AckwrapActionButton>(
              find.widgetWithText(AckwrapActionButton, '预览 JSON'),
            )
            .onPressed,
        isNull,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(fixture.contentReads, 1);

      await _manage(tester, 1, '立即同步');
      expect(fixture.writes.single.target, 'POST /rules/subscriptions/1/sync');
      expect(find.text('同步中 30%'), findsOneWidget);
      expect(_syncAllButton(tester).onPressed, isNull);
      fixture.status(1, 'failed');
      events.add(const RealtimeEvent(type: 'route_rule_subscription.sync'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle();
      expect(find.text('同步失败'), findsOneWidget);
      expect(find.textContaining(_privateExample), findsNothing);
      expect(_syncAllButton(tester).onPressed, isNotNull);

      await _tap(tester, find.text('同步全部'));
      expect(fixture.writes.last.target, 'POST /rules/subscriptions/sync');
      expect(find.text('等待同步'), findsNWidgets(2));
      expect(_syncAllButton(tester).onPressed, isNull);
      fixture.status(1, 'updated');
      fixture.status(2, 'syncing');
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(find.text('同步中 30%'), findsOneWidget);
      fixture.status(2, 'updated');
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(find.text('已更新'), findsNWidgets(2));
      expect(_syncAllButton(tester).onPressed, isNotNull);
      expect(fixture.writes, hasLength(2));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'keeps an uncertain create and refuses to overwrite a stale edit',
    (tester) async {
      _setSize(tester, const Size(1120, 900));
      final fixture = _Fixture();
      await tester.pumpWidget(_host(fixture.api));
      await tester.pumpAndSettle();
      await _tap(tester, find.text('新增订阅'));
      await tester.enterText(_key('rule-subscription-name'), 'Pending rules');
      await tester.enterText(_key('rule-subscription-url'), _newUrl);
      final wait = Completer<void>();
      fixture.writeBarrier = wait.future;
      fixture.writeError = const ApiException(_privateExample, statusCode: 500);
      final save = _key('rule-subscription-save');
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.tap(save);
      await tester.pump();
      expect(fixture.writes, hasLength(1));
      expect(tester.widget<AckwrapActionButton>(save).onPressed, isNull);
      wait.complete();
      await tester.pumpAndSettle();
      expect(find.textContaining('未能确认保存结果'), findsOneWidget);
      expect(find.textContaining(_privateExample), findsNothing);
      expect(find.text('Pending rules'), findsOneWidget);
      expect(tester.widget<AckwrapActionButton>(save).onPressed, isNull);
      await _tap(tester, find.text('取消'));

      fixture.writeBarrier = null;
      fixture.writeError = null;
      await _manage(tester, 1, '编辑订阅');
      fixture.subscriptions[1]!['url'] = _newUrl;
      await tester.enterText(
        _key('rule-subscription-name'),
        'Do not overwrite',
      );
      await _tap(tester, save);
      expect(find.textContaining('规则订阅已变化'), findsOneWidget);
      expect(fixture.writes, hasLength(1));
      expect(fixture.subscriptions[1]!['url'], _newUrl);
    },
  );

  testWidgets(
    'configures a proxy reference atomically and leaves no orphan on cancel',
    (tester) async {
      _setSize(tester, const Size(1440, 860));
      final fixture = _Fixture();
      await tester.pumpWidget(_host(fixture.api, dark: true));
      await tester.pumpAndSettle();
      await _manage(tester, 1, 'proxy');
      expect(_key('reference-strategy-dialog'), findsOneWidget);
      expect(
        tester
            .widget<AckwrapActionButton>(_key('reference-strategy-save'))
            .onPressed,
        isNull,
      );
      await _choose(tester, 'reference-strategy-source', '手动选择节点');
      await _tap(tester, _key('reference-strategy-pick'));
      expect(find.text('演示节点'), findsOneWidget);
      await _tap(tester, find.byType(Checkbox));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('手动选择节点（已选择 1 个）'), findsOneWidget);
      await _tap(tester, find.text('取消'));
      expect(fixture.writes, isEmpty);

      await _manage(tester, 1, 'proxy');
      await _choose(tester, 'reference-strategy-source', '引用节点组和节点');
      await _choose(tester, 'reference-strategy-kind', '自动选择（测速）');
      final direct = find.widgetWithText(
        SourceGroupChoice,
        '全球直连（DIRECT）  固定直连出口 · 仅限手动选择',
      );
      expect(tester.widget<SourceGroupChoice>(direct).onChanged, isNull);
      await _tap(tester, find.text('全选当前'));
      await tester.enterText(_key('reference-strategy-tolerance'), '101');
      await _tap(tester, _key('reference-strategy-save'));
      expect(fixture.writes.single.target, 'POST /rules');
      expect(fixture.writes.single.body?['values'], ['fixture-direct']);
      expect(fixture.writes.single.body?['strategy'], {
        'name': '演示规则订阅',
        'type': 'urltest',
        'source_type': 'node_groups_and_nodes',
        'referenced_group_ids': [3],
        'route_rule_id': 0,
        'route_rule_ids': [0],
        'node_uids': [],
        'enabled': true,
        'tolerance': 101,
        'test_url': 'https://check.example/204',
        'test_interval': 300,
      });
      expect(find.text('引用规则与代理策略已保存，将自动应用。'), findsOneWidget);
      await _manage(tester, 1, 'proxy');
      await _tap(tester, _key('reference-strategy-group:3'));
      await _tap(tester, _key('reference-strategy-save'));
      expect(find.text('引用规则已存在。'), findsOneWidget);
      expect(fixture.writes, hasLength(1));
    },
  );

  testWidgets(
    'fits a narrow layout and discards an editor on connection replacement',
    (tester) async {
      _setSize(tester, const Size(365, 720));
      final fixture = _Fixture();
      final next = _Fixture()..subscriptions[1]!['name'] = 'Next connection';
      await tester.pumpWidget(_host(fixture.api, dark: true));
      await tester.pumpAndSettle();
      expect(find.byType(AckwrapMobileTable), findsNWidgets(2));
      expect(find.byType(AckwrapTableCard), findsNothing);
      await _tap(tester, find.byTooltip('展开规则订阅操作'));
      await _tap(tester, find.text('新增订阅'));
      expect(tester.getSize(_key('rule-subscription-form')).width, 333);
      final y = tester.getTopLeft(_key('rule-subscription-name')).dy;
      expect(
        tester.getTopLeft(_key('rule-subscription-tag')).dy,
        greaterThan(y),
      );
      await tester.enterText(
        _key('rule-subscription-name'),
        'Discard this draft',
      );
      await tester.pumpWidget(_host(next.api, dark: true));
      await tester.pumpAndSettle();
      expect(_key('rule-subscription-form'), findsNothing);
      expect(find.text('Discard this draft'), findsNothing);
      expect(find.text('Next connection'), findsOneWidget);
      expect(fixture.writes, isEmpty);
      expect(next.writes, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
}

const _privateExample = 'https://rules.example/direct.json?token=synthetic';
const _newUrl = 'https://rules.example/sample.yaml?token=new-synthetic';
const _action = {'success': true};

RuleSubscriptionDraft _draft({
  String name = 'Synthetic source',
  String url = _newUrl,
}) => (
  name: name,
  tag: 'sample',
  url: url,
  enabled: true,
  useProxy: false,
  format: 'source',
  syncMode: 'daily',
  syncTime: '04:00:00',
  syncDay: 0,
);

Map<String, Object?> _row(int id, {String format = 'source'}) => {
  'id': id,
  'name': id == 1 ? '演示规则订阅' : 'Binary fixture',
  'url': _privateExample,
  'tag': id == 1 ? 'fixture-direct' : 'binary-fixture',
  'enabled': true,
  'use_proxy': false,
  'format': format,
  'sync_mode': 'daily',
  'sync_time': '04:00:00',
  'sync_weekday': 0,
  'sync_status': 'updated',
  'sync_progress': 100,
  'updated_at': 42,
};

typedef _Call = ({
  String target,
  Map<String, String>? query,
  Map<String, Object?>? body,
});

class _Fixture {
  final subscriptions = {1: _row(1)};
  final rules = <Map<String, Object?>>[];
  final calls = <_Call>[];
  late final api = RoutingApi(request);
  int _tick = 42, _nextId = 1;
  int contentReads = 0;
  Future<void>? writeBarrier;
  ApiException? writeError;

  List<_Call> get writes =>
      calls.where((call) => !call.target.startsWith('GET ')).toList();

  void status(int id, String value) => subscriptions[id]!.addAll({
    'sync_status': value,
    'sync_progress': value == 'syncing'
        ? 30
        : value == 'updated'
        ? 100
        : 0,
    'sync_error': value == 'failed' ? _privateExample : '',
    'updated_at': ++_tick,
  });

  Future<Object?> request(
    String method,
    List<String> path, {
    Map<String, String>? query,
    Map<String, Object?>? body,
  }) async {
    final target = '$method /${path.join('/')}';
    calls.add((target: target, query: query, body: body));
    if (method != 'GET') {
      await writeBarrier;
      if (writeError case final error?) throw error;
    }
    switch ((method, path)) {
      case ('GET', ['rules']):
        return rules.map(Map<String, Object?>.of).toList();
      case ('GET', ['rules', 'geo']):
        return <Object?>[];
      case ('GET', ['rules', 'subscriptions']):
        return subscriptions.values.map(Map<String, Object?>.of).toList();
      case ('GET', ['rules', 'subscriptions', '1', 'content']):
        contentReads++;
        return {
          'version': 1,
          'rules': [
            {
              'domain_suffix': [
                'docs.example',
                'static.example',
                _privateExample,
              ],
              'password': 'synthetic-secret',
            },
          ],
          'outbounds': [_privateExample],
        };
      case ('POST', ['rules', 'subscriptions']):
        final id = ++_nextId;
        final row = subscriptions[id] = {...body!, 'id': id};
        status(id, 'idle');
        final response = Map<String, Object?>.of(row);
        status(id, 'updated');
        return response;
      case ('PUT', ['rules', 'subscriptions', final id]):
        final row = subscriptions[int.parse(id)]!..addAll(body!);
        status(int.parse(id), 'idle');
        final response = Map<String, Object?>.of(row);
        status(int.parse(id), 'updated');
        return response;
      case ('DELETE', ['rules', 'subscriptions', final id]):
        subscriptions.remove(int.parse(id));
        return _action;
      case ('POST', ['rules', 'subscriptions', final id, 'sync']):
        status(int.parse(id), 'syncing');
        return _action;
      case ('POST', ['rules', 'subscriptions', 'sync']):
        return _action; // The server may claim the first item after this response.
      case ('POST', ['rules']):
        final row = {...body!, 'id': rules.length + 1, 'is_system': false};
        rules.add(row);
        return row;
      case ('GET', ['settings', 'connectivity']):
        return {
          'test_url': 'https://check.example/204',
          'interval_seconds': 300,
        };
      case ('GET', ['node-groups']):
        return [
          {
            'id': 3,
            'name': '演示分组',
            'type': 'selector',
            'enabled': true,
            'matched_node_count': 2,
            'filter_protocols': '',
            'filter_subscriptions': '',
            'filter_include': '',
            'filter_exclude': '',
            'node_uids': '[]',
            'test_url': '',
            'test_interval': 300,
            'tolerance': 100,
            'priority': 0,
          },
        ];
      case ('GET', ['nodes']):
        return {
          'total': 1,
          'items': [
            {
              'uid': '0123456789abcdef',
              'name': '演示节点',
              'type': 'ss',
              'subscription_name': '演示来源',
              'enabled': true,
              'preferred': false,
              'status': 'unknown',
              'latency_ms': 0,
            },
          ],
        };
      default:
        throw StateError('Unexpected fixture request: $target');
    }
  }
}

Widget _host(
  RoutingApi api, {
  bool dark = false,
  Stream<RealtimeEvent>? events,
}) => MaterialApp(
  theme: ackwrapTheme(dark ? Brightness.dark : Brightness.light),
  builder: (_, child) => AckwrapToastHost(child: child!),
  home: Scaffold(
    body: RoutingPage(api: api, realtimeEvents: events),
  ),
);

void _setSize(WidgetTester tester, Size size) {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}

Finder _key(String key) => find.byKey(ValueKey(key));

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _choose(WidgetTester tester, String id, String option) async {
  await _tap(tester, _key(id));
  await _tap(tester, find.text(option).last);
}

Future<void> _manage(WidgetTester tester, int id, String command) async {
  await _tap(tester, _key('rule-subscription-manage:$id'));
  await _tap(
    tester,
    find.descendant(
      of: _key('rule-subscription-actions'),
      matching: find.text(command),
    ),
  );
}

AckwrapActionButton _syncAllButton(WidgetTester tester) =>
    tester.widget(find.widgetWithText(AckwrapActionButton, '同步全部'));
