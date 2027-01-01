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

import 'support/geo_rule_fixture.dart';
import 'support/select_interaction.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  for (final width in [1440, 900, 420]) {
    testWidgets('edit bound proxy strategies over loopback at $width px', (
      tester,
    ) async {
      await _withPage(tester, width, (fixture) async {
        final state = fixture.strategies!;
        final before = fixture.rules.values.toList();
        final panel = _key('reference-strategy-dialog');
        final save = _key('reference-strategy-save');
        final kind = _key('reference-strategy-kind');
        final source = _key('reference-strategy-source');
        final tolerance = _key('reference-strategy-tolerance');
        final direct = _key('reference-strategy-direct');
        final enabled = _key('reference-strategy-enabled');
        final group7 = _key('reference-strategy-group:7');
        final group8 = _key('reference-strategy-group:8');
        final picker = _key('node-group-picker');
        expect(_key('routing-edit-strategy:34'), findsNothing);
        // Narrow rows reveal their actions only after expansion.
        expect(
          _key('routing-edit:31'),
          width >= 640 ? findsOneWidget : findsNothing,
        );
        expect(_key('routing-edit:32'), findsNothing);
        expect(_reads(fixture), isEmpty);

        await _open(tester, 31);
        final dialogWidth = tester.getSize(panel).width;
        final fieldsInline =
            tester.getRect(source).left > tester.getRect(kind).right;
        expect(dialogWidth, closeTo(width >= 640 ? 760 : width - 32, .1));
        expect(fieldsInline, width >= 768);
        expect(_choice(tester, group7).checked, isTrue);
        expect(_choice(tester, group7).count, 0);
        expect(_choice(tester, enabled).checked, isTrue);
        expect(_choice(tester, direct).checked, isTrue);
        await _choose(tester, source, '手动选择节点');
        expect(_key('reference-strategy-pick'), findsOneWidget);
        await _tap(tester, find.text('取消'));
        await _closed(tester, panel);
        expect(fixture.writes, isEmpty);

        await _open(tester, 31);
        expect(_choice(tester, group7).checked, isTrue);
        await _choose(tester, kind, '自动选择（测速）');
        expect(_choice(tester, direct).checked, isFalse);
        expect(_choice(tester, direct).onChanged, isNull);
        expect(_input(tester, tolerance), '160');
        await _choose(tester, source, '引用节点组和节点');
        await _tap(tester, enabled);
        await _enter(tester, _key('reference-strategy-search'), '备选');
        expect(group7, findsNothing);
        await _tap(tester, find.text('全选当前'));
        expect(_choice(tester, group8).checked, isTrue);
        await _enter(tester, tolerance, '333');
        await _tap(tester, save);
        await _wait(
          tester,
          () => _has(find.textContaining('代理策略保存失败')),
          'rejected strategy update',
        );
        expect(_input(tester, tolerance), '333');
        expect(_choice(tester, group8).checked, isTrue);
        expect(_choice(tester, enabled).checked, isFalse);
        expect(find.textContaining(GeoRuleFixture.privateError), findsNothing);
        expect(fixture.writes.single['status'], 400);
        expect(state.collections[81]!['referenced_group_ids'], [7]);

        await _enter(tester, tolerance, '175');
        await _tap(tester, save);
        await _closed(tester, panel);
        await _open(tester, 31);
        expect(_input(tester, tolerance), '175');
        expect(_choice(tester, group8).checked, isTrue);
        expect(_choice(tester, enabled).checked, isFalse);
        expect(_choice(tester, direct).onChanged, isNull);
        await _tap(tester, find.text('取消'));
        await _closed(tester, panel);

        await _open(tester, 32, ready: _key('reference-strategy-pick'));
        expect(kind, findsNothing);
        expect(source, findsNothing);
        expect(direct, findsNothing);
        expect(enabled, findsNothing);
        await _tap(tester, _key('reference-strategy-pick'));
        await _wait(
          tester,
          () => _has(
            _key('node-group-picker-choice:${RuleStrategyFixture.nodeB}'),
          ),
          'device picker',
        );
        if (width >= 640) {
          final label = find.descendant(
            of: _key('node-group-picker-select:${RuleStrategyFixture.nodeB}'),
            matching: find.text('选择'),
          );
          final box = tester.renderObject<RenderBox>(label);
          expect(
            box.size.width,
            greaterThanOrEqualTo(box.getMaxIntrinsicWidth(double.infinity) - .1),
            reason: 'The select label must fit on one line at $width px',
          );
        }
        expect(
          tester
              .widget<RadioGroup<String>>(find.byType(RadioGroup<String>))
              .groupValue,
          RuleStrategyFixture.nodeA,
        );
        await _tap(
          tester,
          _key('node-group-picker-choice:${RuleStrategyFixture.nodeB}'),
        );
        expect(
          tester
              .widget<RadioGroup<String>>(find.byType(RadioGroup<String>))
              .groupValue,
          RuleStrategyFixture.nodeB,
        );
        await _tap(
          tester,
          _key('node-group-picker-select:${RuleStrategyFixture.nodeB}'),
        );
        await _closed(tester, picker);
        expect(fixture.writes, hasLength(2));
        expect(find.text('手动选择节点（已选择 1 个）'), findsOneWidget);
        await _tap(tester, save);
        await _closed(tester, panel);
        await _open(tester, 32, ready: _key('reference-strategy-pick'));
        await _tap(tester, _key('reference-strategy-pick'));
        await _wait(
          tester,
          () => _has(
            _key('node-group-picker-choice:${RuleStrategyFixture.nodeB}'),
          ),
          'device picker readback',
        );
        expect(
          tester
              .widget<RadioGroup<String>>(find.byType(RadioGroup<String>))
              .groupValue,
          RuleStrategyFixture.nodeB,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await _closed(tester, picker);
        await _tap(tester, find.text('取消'));
        await _closed(tester, panel);

        await _open(tester, 33);
        expect(find.text('配置代理策略'), findsOneWidget);
        expect(tester.widget<AckwrapActionButton>(save).onPressed, isNull);
        await _tap(tester, direct);
        await _tap(tester, save);
        await _closed(tester, panel);
        await _open(tester, 33);
        expect(find.text('编辑代理策略'), findsOneWidget);
        expect(_choice(tester, direct).checked, isTrue);
        await _tap(tester, find.text('取消'));
        await _closed(tester, panel);

        final writes = fixture.writes;
        expect(
          writes.map((call) => [call['method'], call['path'], call['status']]),
          [
            ['PUT', '/api/v1/collections/81', 400],
            ['PUT', '/api/v1/collections/81', 200],
            ['PUT', '/api/v1/collections/82', 200],
            ['POST', '/api/v1/collections', 200],
          ],
        );
        final normal = _body(
          31,
          RuleStrategyFixture.normalName,
          type: 'urltest',
          source: 'node_groups_and_nodes',
          groups: [8],
          tolerance: 175,
          enabled: false,
        );
        final device = _body(
          32,
          RuleStrategyFixture.deviceName,
          source: 'manual',
          nodes: [RuleStrategyFixture.nodeB],
        );
        final unbound = _body(
          33,
          RuleStrategyFixture.unboundName,
          nodes: ['direct'],
        );
        expect(writes.map((call) => call['body']), [
          {...normal, 'tolerance': 333},
          normal,
          device,
          unbound,
        ]);
        expect(state.collections, {81: normal, 82: device, 83: unbound});
        expect(fixture.rules.values, before);
        for (final call in writes.skip(1)) {
          expect(fixture.calls[fixture.calls.indexOf(call) + 1], {
            'method': 'GET',
            'path': '/api/v1/rules/strategies',
            'status': 200,
          });
        }
        if (Platform.environment['ACKWRAP_RULE_STRATEGY_EVIDENCE']
            case final root?) {
          await tester.runAsync(() async {
            await File('$root/flutter-$width.json').writeAsString(
              const JsonEncoder.withIndent('  ').convert({
                'width': width,
                'height': 900,
                'dialogWidth': dialogWidth,
                'fieldsInline': fieldsInline,
                'cancelWrites': 0,
                ...fixture.receipt,
              }),
            );
          });
        }
      });
    });
  }

  testWidgets(
    'acknowledged strategy update with failed readback cannot be resent',
    (tester) async {
      await _withPage(tester, 1440, (fixture) async {
        fixture.strategies!.failNextReadback = true;
        await _open(tester, 31);
        await _tap(tester, _key('reference-strategy-enabled'));
        final save = _key('reference-strategy-save');
        await _tap(tester, save);
        await _wait(
          tester,
          () => _has(find.textContaining('已提交，但未能读回确认代理策略')),
          'unconfirmed strategy',
        );
        expect(tester.widget<AckwrapActionButton>(save).onPressed, isNull);
        expect(find.textContaining('代理策略已保存为草稿'), findsNothing);
        expect(fixture.writes.single['status'], 200);
        expect(find.textContaining(GeoRuleFixture.privateError), findsNothing);
        await _tap(tester, find.widgetWithText(AckwrapActionButton, '关闭'));
        await _closed(tester, _key('reference-strategy-dialog'));
        await _open(tester, 31);
        expect(
          _choice(tester, _key('reference-strategy-enabled')).checked,
          isFalse,
        );
        expect(
          _choice(tester, _key('reference-strategy-group:7')).checked,
          isTrue,
        );
        expect(fixture.writes, hasLength(1));
      });
    },
  );

  test(
    'strategy readback accepts the backend encoding the configured URL',
    () async {
      const rawUrl = 'http://127.0.0.1:1/夹具';
      final fixture = RuleStrategyFixture();
      final api = RoutingApi((method, path, {query, body}) async {
        return switch ((method, path.join('/'))) {
          ('GET', 'rules') => fixture.rules.values.toList(),
          ('GET', 'rules/strategies') => fixture.read(),
          ('GET', 'node-groups') => fixture.groups,
          ('GET', 'settings/connectivity') => {
            'test_url': rawUrl,
            'interval_seconds': 300,
          },
          ('PUT', 'collections/81') => fixture.save(81, {
            ...body as Map<String, Object?>,
            'test_url': 'http://127.0.0.1:1/%E5%A4%B9%E5%85%B7',
          }),
          _ => fail('Unexpected strategy request'),
        };
      });
      final edit = await api.loadRuleStrategy((await api.listRules()).first);
      await api.saveRuleStrategy(edit, edit.values!);
    },
  );

  test('strategy snapshot prevents overwriting another client', () async {
    final fixture = await GeoRuleFixture.start(strategy: true);
    final client = AckwrapApi(
      baseUri: fixture.base,
      token: GeoRuleFixture.token,
    );
    addTearDown(() async {
      client.close();
      await fixture.close();
    });
    final api = RoutingApi(client.workspaceRequest);
    final rule = (await api.listRules()).first;
    final edit = await api.loadRuleStrategy(rule);
    fixture.strategies!.collections[81]!['enabled'] = false;
    await expectLater(
      api.saveRuleStrategy(edit, edit.values!),
      throwsA(isA<RouteRuleChanged>()),
    );
    expect(fixture.writes, isEmpty);
  });
}

Map<String, Object?> _body(
  int id,
  String name, {
  String type = 'selector',
  String source = 'node_groups',
  List<int> groups = const [],
  List<String> nodes = const [],
  int tolerance = 100,
  bool enabled = true,
}) => {
  'name': name,
  'type': type,
  'source_type': source,
  'referenced_group_ids': groups,
  'route_rule_id': id,
  'route_rule_ids': [id],
  'node_uids': nodes,
  'enabled': enabled,
  'tolerance': tolerance,
  'test_url': RuleStrategyFixture.testUrl,
  'test_interval': 300,
};

Iterable<Map<String, Object?>> _reads(GeoRuleFixture fixture) =>
    fixture.calls.where((call) => call['path'] == '/api/v1/rules/strategies');

Finder _key(String key) => find.byKey(ValueKey(key));
bool _has(Finder finder) => finder.evaluate().isNotEmpty;
SourceGroupChoice _choice(WidgetTester tester, Finder finder) =>
    tester.widget<SourceGroupChoice>(finder);
String _input(WidgetTester tester, Finder finder) =>
    tester.widget<TextFormField>(finder).controller!.text;

Future<void> _withPage(
  WidgetTester tester,
  int width,
  Future<void> Function(GeoRuleFixture) exercise,
) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = Size(width.toDouble(), 900);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final fixture = (await tester.runAsync(
    () => GeoRuleFixture.start(strategy: true),
  ))!;
  final client = AckwrapApi(baseUri: fixture.base, token: GeoRuleFixture.token);
  try {
    await tester.pumpWidget(
      MaterialApp(
        theme: ackwrapTheme(Brightness.dark),
        builder: (_, child) => AckwrapToastHost(child: child!),
        home: Scaffold(
          body: RoutingPage(api: RoutingApi(client.workspaceRequest)),
        ),
      ),
    );
    await _wait(tester, () => _has(_key('routing-rule:31')), 'rule list');
    await exercise(fixture);
    expect(fixture.unexpected, isEmpty);
    expect(tester.takeException(), isNull);
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    client.close();
    await tester.runAsync(fixture.close);
  }
}

Future<void> _open(WidgetTester tester, int id, {Finder? ready}) async {
  final button = _key('routing-edit-strategy:$id');
  if (!_has(button) && _has(_key('routing-rule:$id'))) {
    final chevron = find.descendant(
      of: _key('routing-rule:$id'),
      matching: find.byType(AckwrapMobileChevron),
    );
    if (_has(chevron)) {
      await _tap(tester, chevron);
    }
  }
  await _wait(
    tester,
    () =>
        _has(button) &&
        tester.widget<AckwrapActionButton>(button).onPressed != null,
    'strategy entry',
  );
  await _tap(tester, button);
  await _wait(
    tester,
    () => _has(ready ?? _key('reference-strategy-kind')),
    'strategy form',
  );
}

Future<void> _choose(WidgetTester tester, Finder field, String label) async {
  await _tap(tester, field);
  await tapMenuChoice(tester, label);
  await tester.pumpAndSettle();
}

Future<void> _enter(WidgetTester tester, Finder finder, String text) async {
  await Scrollable.ensureVisible(tester.element(finder), alignment: .5);
  await tester.pump();
  await tester.enterText(finder, text);
  await tester.pump();
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 2; i++) {
    await Scrollable.ensureVisible(tester.element(finder), alignment: .5);
    await tester.pump(const Duration(milliseconds: 250));
  }
  await tester.tap(finder);
  await tester.pump(const Duration(milliseconds: 250));
}

Future<void> _closed(WidgetTester tester, Finder finder) =>
    _wait(tester, () => !_has(finder), 'dialog closes');

Future<void> _wait(
  WidgetTester tester,
  bool Function() check,
  String phase,
) async {
  for (var i = 0; i < 160; i++) {
    await tester.pump(const Duration(milliseconds: 16));
    if (check()) {
      await tester.pump(const Duration(milliseconds: 250));
      return;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 8)),
    );
  }
  fail('Missing result: $phase');
}
