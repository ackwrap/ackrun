import 'dart:convert';
import 'dart:io';

import 'package:ackwrap_desktop/ackwrap_api.dart';
import 'package:ackwrap_desktop/routing_api.dart';
import 'package:ackwrap_desktop/ui/routing_page.dart';
import 'package:ackwrap_desktop/ui/source_group_widgets.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/geo_rule_fixture.dart';
import 'support/select_interaction.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  testWidgets('mobile rule preview starts collapsed on each open', (
    tester,
  ) async {
    await _fixture(tester, 390, (fixture) async {
      await _open(tester);
      final header = find.text('sing-box 规则预览');
      final output = find.descendant(
        of: _key('routing-draft-preview'),
        matching: find.byType(SelectableText),
      );
      expect(output, findsNothing);
      await _tap(tester, header);
      expect(output, findsOneWidget);
      await _tap(tester, header);
      expect(output, findsNothing);
      await _tap(tester, header);
      await _tap(tester, find.text('取消'));
      await _open(tester);
      expect(header, findsOneWidget);
      expect(output, findsNothing);
    }, density: AckwrapDensity.mobile);
  });

  for (final width in [1440, 390]) {
    testWidgets('ordinary rule actions and proxy binding at $width px', (
      tester,
    ) async {
      final mobile = width == 390;
      await _fixture(tester, width, (fixture) async {
        final values = _key('routing-rule-values');
        final save = _key('routing-rule-save');
        await _open(tester, label: '自定义规则');
        await _enter(tester, _key('routing-rule-name'), '合成后缀规则');
        await _enter(tester, values, 'example.org');
        await _choose(tester, 'routing-rule-action', '策略 proxy');
        if (mobile) await _tap(tester, find.text('sing-box 规则预览'));
        expect(_preview(tester), [
          {
            'domain_suffix': ['example.org'],
            'action': 'route',
            'outbound': 'proxy',
          },
        ]);
        await _tap(tester, save);
        await _wait(
          tester,
          _key('reference-strategy-group:7'),
          'strategy selection',
        );
        final enabled = tester.widget<SourceGroupChoice>(
          _key('reference-strategy-enabled'),
        );
        expect(enabled.checked, isTrue);
        expect(enabled.onChanged, isNull);
        expect(fixture.writes, isEmpty);
        await _tap(tester, _key('reference-strategy-group:7'));
        await _tap(tester, _key('reference-strategy-save'));
        await _wait(tester, _key('routing-rule:100'), 'saved proxy rule');
        final body = fixture.writes.single['body'] as Map<String, Object?>;
        expect(body['outbound'], 'proxy');
        expect(body['rule_type'], 'domain_suffix');
        expect(body['strategy'], containsPair('referenced_group_ids', [7]));

        await _editRule(tester, 100);
        await _choose(tester, 'routing-rule-type', '完整域名');
        await _enter(tester, values, 'www.example.org');
        await _tap(tester, save);
        await _wait(tester, find.text('规则已更新，将自动应用。'), 'edited proxy rule');
        expect(fixture.rules[100]!['outbound'], 'proxy');
        expect(fixture.rules[100]!['rule_type'], 'domain');
        expect(fixture.writes.last['body'], isNot(contains('strategy')));

        await _open(tester, label: '自定义规则');
        await _enter(tester, _key('routing-rule-name'), '合成绕过规则');
        await _choose(tester, 'routing-rule-type', '域名关键词');
        await _choose(tester, 'routing-rule-action', '内核绕过 bypass');
        await _choose(tester, 'routing-rule-type', 'IP CIDR');
        await _enter(tester, values, '192.0.2.0/24');
        if (mobile) await _tap(tester, find.text('sing-box 规则预览'));
        expect(_preview(tester), [
          {
            'ip_cidr': ['192.0.2.0/24'],
            'action': 'bypass',
          },
        ]);
        await _tap(tester, save);
        await _wait(tester, _key('routing-rule:101'), 'saved bypass rule');
        expect(fixture.rules[101]!['outbound'], 'bypass');
      }, density: mobile ? AckwrapDensity.mobile : AckwrapDensity.compact);
    });
  }

  for (final width in [1440, 420]) {
    testWidgets('GEO rule form search, create and edit at $width px', (
      tester,
    ) async {
      await _fixture(tester, width, (fixture) async {
        await _open(tester);
        expect(_input(tester, 'routing-rule-name'), 'GeoSite 规则');
        expect(find.text('策略 proxy'), findsOneWidget);
        expect(fixture.writes, isEmpty);
        expect(_tagRequests(fixture), isEmpty);

        final search = _key('routing-geo-tag-search');
        final add = _key('routing-geo-tag-add');
        final fields = tester.getRect(_key('routing-rule-name'));
        final preview = tester.getRect(_key('routing-draft-preview'));
        final searchRect = tester.getRect(search),
            addRect = tester.getRect(add);
        expect(
          width >= 1024
              ? preview.left > fields.right
              : preview.top > fields.bottom,
          isTrue,
        );
        expect(
          width >= 640
              ? addRect.left > searchRect.right
              : addRect.top > searchRect.bottom,
          isTrue,
        );

        await _search(
          tester,
          'geolocation',
          'routing-geo-tag:${GeoRuleFixture.siteTag}',
        );
        await _tap(tester, _key('routing-geo-tag:${GeoRuleFixture.siteTag}'));
        await _enter(tester, search, GeoRuleFixture.siteTag.toUpperCase());
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pump();
        expect(_input(tester, 'routing-rule-values'), GeoRuleFixture.siteTag);
        await _enter(tester, search, GeoRuleFixture.customTag);
        await _tap(tester, add);
        await _tap(tester, _key('routing-rule-invert'));
        expect(_preview(tester), [
          {
            'rule_set': [
              'geosite-${GeoRuleFixture.siteTag}',
              'geosite-${GeoRuleFixture.customTag}',
            ],
            'action': 'route',
            'outbound': 'proxy',
            'invert': true,
          },
        ]);
        final expectedValues =
            '${GeoRuleFixture.siteTag}\n${GeoRuleFixture.customTag}';
        expect(_input(tester, 'routing-rule-values'), expectedValues);

        final save = _key('routing-rule-save');
        await _tap(tester, save);
        await _wait(
          tester,
          find.text(GeoRuleFixture.groupName),
          'strategy options',
        );
        expect(fixture.writes, isEmpty);
        await _tap(
          tester,
          find.descendant(
            of: _key('reference-strategy-dialog'),
            matching: find.text('取消'),
          ),
        );
        expect(_input(tester, 'routing-rule-values'), expectedValues);
        expect(fixture.writes, isEmpty);
        await _tap(tester, save);
        await _wait(
          tester,
          find.text(GeoRuleFixture.groupName),
          'strategy options after cancel',
        );
        await _tap(tester, _key('reference-strategy-group:7'));
        await _tap(tester, _key('reference-strategy-save'));
        await _wait(tester, _key('routing-rule:100'), 'saved proxy GEO row');
        expect(fixture.writes.single['body'], {
          'name': 'GeoSite 规则',
          'enabled': true,
          'priority': 0,
          'rule_type': 'geosite',
          'values': [GeoRuleFixture.siteTag, GeoRuleFixture.customTag],
          'direct_domains': [],
          'outbound': 'proxy',
          'invert': true,
          'strategy': {
            'name': 'GeoSite 规则',
            'type': 'selector',
            'source_type': 'node_groups',
            'referenced_group_ids': [7],
            'route_rule_id': 0,
            'route_rule_ids': [0],
            'node_uids': [],
            'enabled': true,
            'tolerance': 100,
            'test_url': 'http://127.0.0.1:1/fixture-ignored',
            'test_interval': 300,
          },
        });

        await _editRule(tester, 100);
        expect(_input(tester, 'routing-rule-values'), expectedValues);
        expect(
          tester.widget<TextFormField>(_key('routing-rule-name')).enabled,
          isFalse,
        );
        final values = _key('routing-rule-values');
        await _enter(tester, values, 'unknown-fixture');
        await _tap(tester, save);
        await _wait(
          tester,
          find.textContaining('未能确认规则已保存'),
          'save failure feedback',
        );
        expect(_input(tester, 'routing-rule-values'), 'unknown-fixture');
        expect(fixture.rules[100]!['values'], [
          GeoRuleFixture.siteTag,
          GeoRuleFixture.customTag,
        ]);
        await _enter(tester, values, GeoRuleFixture.customTag);
        await _tap(tester, save);
        await _wait(tester, find.text('规则已更新，将自动应用。'), 'verified GEO edit');
        expect(fixture.rules[100]!['values'], [GeoRuleFixture.customTag]);
        expect(fixture.writes.last['body'], {
          'name': 'GeoSite 规则',
          'enabled': true,
          'priority': 10,
          'rule_type': 'geosite',
          'values': [GeoRuleFixture.customTag],
          'direct_domains': [],
          'outbound': 'proxy',
          'invert': true,
        });

        await _open(tester);
        await _enter(tester, _key('routing-rule-name'), 'GeoIP 合成规则');
        await _choose(tester, 'routing-rule-type', 'GeoIP');
        await _choose(tester, 'routing-rule-action', '阻断 block');
        await _search(tester, 'priv', 'routing-geo-tag:private');
        await _tap(tester, _key('routing-geo-tag:private'));
        await _enter(tester, search, 'cn');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pump();
        expect(_preview(tester), [
          {
            'rule_set': ['geoip-private', 'geoip-cn'],
            'action': 'reject',
          },
        ]);
        await _tap(tester, save);
        await _wait(tester, _key('routing-rule:101'), 'saved GeoIP row');
        expect(fixture.rules[101]!['values'], ['private', 'cn']);
        expect(fixture.writes.map((item) => item['status']), [
          200,
          400,
          200,
          200,
        ]);
        for (final call in fixture.writes.where(
          (item) => item['status'] == 200,
        )) {
          expect(
            fixture.calls.skip(fixture.calls.indexOf(call) + 1).first,
            containsPair('path', '/api/v1/rules'),
          );
          expect(
            fixture.calls[fixture.calls.indexOf(call) + 1]['method'],
            'GET',
          );
        }
        expect(
          _tagRequests(fixture),
          containsAll([
            {'type': 'geosite', 'limit': '100'},
            {'type': 'geosite', 'limit': '100', 'q': 'geolocation'},
            {'type': 'geoip', 'limit': '100', 'q': 'priv'},
          ]),
        );
        if (Platform.environment['ACKWRAP_GEO_RULE_EVIDENCE'] case final dir?) {
          await tester.runAsync(() async {
            await File('$dir/flutter-$width.json').writeAsString(
              const JsonEncoder.withIndent('  ').convert({
                'width': width,
                'height': 900,
                'searchInline': addRect.left > searchRect.right,
                'previewBesideForm': preview.left > fields.right,
                ...fixture.receipt,
              }),
            );
          });
        }
      });
    });
  }

  for (final width in [1440, 420]) {
    testWidgets('mixed conditions add, remove, preview and save at $width px', (
      tester,
    ) async {
      await _fixture(tester, width, (fixture) async {
        final type = _key('routing-mixed-type:0');
        final input = _key('routing-mixed-value:0');
        final add = _key('routing-mixed-add');
        final save = _key('routing-rule-save');
        final panel = _key('routing-rule-editor-panel');
        bool closed() => panel.evaluate().isEmpty;
        const first = 'first.example.invalid';
        const second = 'second.example.invalid';
        const name = '合成混合规则';

        await _open(tester, label: '自定义规则');
        await _enter(tester, _key('routing-rule-values'), first);
        await _choose(tester, 'routing-rule-type', '混合规则');
        expect(_input(tester, 'routing-mixed-value:0'), first);
        await _tap(tester, add);
        await _enter(
          tester,
          _key('routing-mixed-value:1'),
          'discard.example.invalid',
        );
        await _tap(tester, _key('routing-mixed-delete:1'));
        await _choose(tester, 'routing-rule-type', '域名后缀');
        expect(_input(tester, 'routing-rule-values'), first);
        await _tap(tester, find.text('取消'));
        await _until(tester, closed, 'mixed form cancellation');
        expect(fixture.writes, isEmpty);

        await _open(tester, label: '自定义规则');
        await _enter(tester, _key('routing-rule-name'), name);
        await _choose(tester, 'routing-rule-type', '混合规则');
        final dialogWidth = tester.getSize(panel).width;
        final typesInline =
            tester.getRect(input).left > tester.getRect(type).right;
        final previewBesideForm =
            tester.getRect(_key('routing-draft-preview')).left >
            tester.getRect(_key('routing-rule-name')).right;
        expect(typesInline, width >= 640);
        expect(previewBesideForm, width >= 1024);
        expect(
          tester.widget<FormField<ManualRouteType>>(type).initialValue,
          ManualRouteType.domainSuffix,
        );
        expect(_preview(tester), []);
        await _enter(tester, input, first);
        var index = 1;
        for (final (label, value) in [
          ('IP CIDR', '2001:db8::/32'),
          ('GeoSite', GeoRuleFixture.customTag),
          ('域名后缀', second),
          ('规则集', 'fixture-rule-set'),
        ]) {
          await _tap(tester, add);
          if (label != '域名后缀') {
            await _choose(tester, 'routing-mixed-type:$index', label);
          }
          await _enter(tester, _key('routing-mixed-value:$index'), value);
          if (label == 'GeoSite') {
            await tester.pump(const Duration(milliseconds: 220));
            await _until(
              tester,
              () =>
                  _tagRequests(fixture)
                      .any((query) => query['q'] == GeoRuleFixture.customTag),
              'inline GeoSite query',
            );
          }
          index++;
        }
        await _choose(tester, 'routing-rule-action', '策略 proxy');
        await _tap(tester, _key('routing-rule-invert'));
        final preview = _preview(tester);
        expect(preview, [
          {
            'domain_suffix': [first, second],
            'action': 'route',
            'outbound': 'proxy',
            'invert': true,
          },
          {
            'ip_cidr': ['2001:db8::/32'],
            'action': 'route',
            'outbound': 'proxy',
            'invert': true,
          },
          {
            'rule_set': [
              'geosite-${GeoRuleFixture.customTag}',
              'fixture-rule-set',
            ],
            'action': 'route',
            'outbound': 'proxy',
            'invert': true,
          },
        ]);
        await _tap(tester, save);
        await _wait(
          tester,
          find.text(GeoRuleFixture.groupName),
          'mixed strategy options',
        );
        expect(fixture.writes, isEmpty); // Opening the strategy is not a save.
        await _tap(tester, _key('reference-strategy-group:7'));
        await _tap(tester, _key('reference-strategy-save'));
        await _wait(tester, _key('routing-rule:100'), 'created mixed row');
        await _until(tester, closed, 'mixed editor after create');
        final createdValues = [
          'domain_suffix:$first',
          'ip_cidr:2001:db8::/32',
          'geosite:${GeoRuleFixture.customTag}',
          'domain_suffix:$second',
          'rule_set:fixture-rule-set',
        ];
        expect(fixture.rules[100]!['values'], createdValues);
        expect(_rowWith(100, createdValues.join(', ')), findsOneWidget);
        final binding = fixture.mixedBindings['100'];
        expect(binding, containsPair('referenced_group_ids', [7]));
        expect(fixture.writes.single['body'], {
          ..._mixedRuleBody(name, createdValues, 0),
          'strategy': binding,
        });

        await _editRule(tester, 100);
        expect(
          tester.widget<TextFormField>(_key('routing-rule-name')).enabled,
          isFalse,
        );
        expect(_input(tester, 'routing-mixed-value:1'), '2001:db8::/32');
        await _tap(tester, _key('routing-mixed-delete:1'));
        expect(
          _input(tester, 'routing-mixed-value:1'),
          GeoRuleFixture.customTag,
        );
        final geo = _key('routing-mixed-value:1');
        await _enter(tester, geo, 'unknown-fixture');
        await _tap(tester, save);
        await _wait(
          tester,
          find.textContaining('未能确认规则已保存'),
          'mixed save rejection',
        );
        expect(_input(tester, 'routing-mixed-value:1'), 'unknown-fixture');
        expect(fixture.rules[100]!['values'], createdValues);
        await _enter(tester, geo, GeoRuleFixture.siteTag);
        await _tap(tester, save);
        await _wait(tester, find.text('规则已更新，将自动应用。'), 'verified mixed edit');
        await _until(tester, closed, 'mixed editor after update');
        final updatedValues = [
          'domain_suffix:$first',
          'geosite:${GeoRuleFixture.siteTag}',
          'domain_suffix:$second',
          'rule_set:fixture-rule-set',
        ];
        expect(
          _rowWith(100, updatedValues.join(', ')),
          findsAtLeastNWidgets(1),
        );
        expect(fixture.rules[100]!['values'], updatedValues);
        expect(fixture.mixedBindings['100'], binding);
        expect(
          fixture.writes.last['body'],
          _mixedRuleBody(name, updatedValues, 10),
        );
        expect(fixture.writes.map((item) => item['status']), [200, 400, 200]);
        for (final saved in [fixture.writes.first, fixture.writes.last]) {
          expect(fixture.calls[fixture.calls.indexOf(saved) + 1], {
            'method': 'GET',
            'path': '/api/v1/rules',
            'status': 200,
          });
        }
        if (Platform.environment['ACKWRAP_MIXED_RULE_EVIDENCE']
            case final dir?) {
          await tester.runAsync(() async {
            await File('$dir/flutter-$width.json').writeAsString(
              const JsonEncoder.withIndent('  ').convert({
                'width': width,
                'height': 900,
                'dialogWidth': dialogWidth,
                'typesInline': typesInline,
                'previewBesideForm': previewBesideForm,
                'preview': preview,
                'cancelWrites': 0,
                ...fixture.receipt,
              }),
            );
          });
        }
      });
    });
  }

  testWidgets('stale and failed GEO search leaves selected draft untouched', (
    tester,
  ) async {
    await _fixture(tester, 1440, (fixture) async {
      await _open(tester);
      final search = _key('routing-geo-tag-search');
      await _enter(tester, search, 'slow');
      await tester.pump(const Duration(milliseconds: 220));
      await _until(
        tester,
        () => _tagRequests(fixture).any((item) => item['q'] == 'slow'),
        'slow query received',
      );
      await _search(
        tester,
        'fixture',
        'routing-geo-tag:${GeoRuleFixture.customTag}',
      );
      fixture.slowTagRelease.complete();
      await _until(
        tester,
        () => fixture.calls.any(
          (item) =>
              item['status'] == 200 && (item['query'] as Map?)?['q'] == 'slow',
        ),
        'out-of-order response',
      );
      expect(_key('routing-geo-tag:slow-result'), findsNothing);
      await _tap(tester, _key('routing-geo-tag:${GeoRuleFixture.customTag}'));

      await _enter(tester, search, 'search-failure');
      await tester.pump(const Duration(milliseconds: 220));
      await _wait(
        tester,
        find.text('标签加载失败，请重新搜索或手动添加。'),
        'sanitized search error',
      );
      expect(find.textContaining(GeoRuleFixture.privateError), findsNothing);
      expect(_input(tester, 'routing-rule-values'), GeoRuleFixture.customTag);

      await _choose(tester, 'routing-rule-type', 'GeoIP');
      await _enter(tester, search, 'missing-db');
      await tester.pump(const Duration(milliseconds: 220));
      await _wait(tester, find.text('GeoIP 数据库未就绪'), 'unavailable database');
      await _enter(tester, search, 'us');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(
        _input(tester, 'routing-rule-values'),
        '${GeoRuleFixture.customTag}\nus',
      );
      expect(fixture.writes, isEmpty);
    });
  });

  test('mixed legacy delimiter, validation, and outbound preview', () {
    expect(parseMixedRouteCondition(' ip_cidr = 2001:db8::/32 '), (
      type: ManualRouteType.ipCidr,
      value: '2001:db8::/32',
    ));
    for (final wire in [
      'source_ip_cidr:192.0.2.1',
      'mixed:domain:example.invalid',
      'domain_suffix:',
      'ip_cidr:192.0.2.0/33',
      'geoip:!cn',
    ]) {
      expect(
        RouteRuleDraft.validateValues(ManualRouteType.mixed, [wire]),
        isNotNull,
      );
    }
    expect(
      previewRouteRuleDraft(
        RouteRuleDraft(
          name: '合成绕过规则',
          type: ManualRouteType.mixed,
          values: ['process_name:fixture.exe', 'geoip:US', 'rule_set:fixture'],
          action: ManualRouteAction.bypass,
          enabled: true,
          invert: false,
        ),
      ),
      [
        {
          'process_name': ['fixture.exe'],
          'action': 'bypass',
        },
        {
          'rule_set': ['geoip-us', 'fixture'],
          'action': 'bypass',
        },
      ],
    );
  });
}

Finder _rowWith(int id, String values) =>
    find.descendant(of: _key('routing-rule:$id'), matching: find.text(values));

Map<String, Object?> _mixedRuleBody(
  String name,
  List<String> values,
  int priority,
) => {
  'name': name,
  'enabled': true,
  'priority': priority,
  'rule_type': 'mixed',
  'values': values,
  'direct_domains': [],
  'outbound': 'proxy',
  'invert': true,
};

Iterable<Map<String, String>> _tagRequests(GeoRuleFixture fixture) => fixture
    .calls
    .where((item) => item['path'] == '/api/v1/rules/geo/tags')
    .map((item) => item['query']! as Map<String, String>);

Future<void> _fixture(
  WidgetTester tester,
  int width,
  Future<void> Function(GeoRuleFixture) run, {
  AckwrapDensity density = AckwrapDensity.compact,
}) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = Size(width.toDouble(), 900);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final fixture = (await tester.runAsync(GeoRuleFixture.start))!;
  final client = AckwrapApi(baseUri: fixture.base, token: GeoRuleFixture.token);
  try {
    await tester.pumpWidget(
      MaterialApp(
        theme: ackwrapTheme(Brightness.dark, density: density),
        builder: (_, child) => AckwrapToastHost(child: child!),
        home: Scaffold(
          body: RoutingPage(api: RoutingApi(client.workspaceRequest)),
        ),
      ),
    );
    await _wait(tester, find.text('暂无路由规则'), 'initial rule list');
    await run(fixture);
    expect(fixture.unexpected, isEmpty);
    expect(tester.takeException(), isNull);
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    client.close();
    await tester.runAsync(fixture.close);
  }
}

Finder _key(String name) => find.byKey(ValueKey(name));

String _input(WidgetTester tester, String key) =>
    tester.widget<TextFormField>(_key(key)).controller!.text;

Object? _preview(WidgetTester tester) {
  final output = find.descendant(
    of: _key('routing-draft-preview'),
    matching: find.byType(SelectableText),
  );
  return jsonDecode(tester.widget<SelectableText>(output).data!);
}

Future<void> _editRule(WidgetTester tester, int id) async {
  final edit = _key('routing-edit:$id');
  if (edit.evaluate().isEmpty) {
    final row = _key('routing-rule:$id');
    final expand = find.descendant(
      of: row,
      matching: find.byType(AckwrapMobileChevron),
    );
    await _tap(tester, expand.evaluate().isEmpty ? row : expand);
    await _wait(tester, edit, 'edit action');
  }
  await _tap(tester, edit);
}

Future<void> _open(WidgetTester tester, {String label = 'GEO 规则'}) async {
  final editor = _key('routing-rule-editor-panel');
  await _until(
    tester,
    () => editor.evaluate().isEmpty,
    'previous editor closed',
  );
  final menu = find.byTooltip('展开规则操作');
  if (menu.evaluate().isNotEmpty) {
    await _tap(tester, menu);
    final geo = find.widgetWithText(MenuItemButton, label);
    await _until(
      tester,
      () => tester.widget<MenuItemButton>(geo).onPressed != null,
      'GEO menu item enabled',
    );
    await _tap(tester, geo);
  } else {
    final geo = find.widgetWithText(AckwrapActionButton, label);
    await _until(
      tester,
      () => tester.widget<AckwrapActionButton>(geo).onPressed != null,
      'GEO button enabled',
    );
    await _tap(tester, geo);
  }
  await _wait(tester, editor, 'GEO editor');
}

Future<void> _choose(WidgetTester tester, String field, String text) async {
  await _tap(tester, _key(field));
  await tapMenuChoice(tester, text);
  await tester.pump(const Duration(milliseconds: 250));
  await tester.pump();
}

Future<void> _search(WidgetTester tester, String query, String result) async {
  await _enter(tester, _key('routing-geo-tag-search'), query);
  await tester.pump(const Duration(milliseconds: 220));
  await _wait(tester, _key(result), 'classification result');
}

Future<void> _enter(WidgetTester tester, Finder finder, String text) async {
  await Scrollable.ensureVisible(tester.element(finder), alignment: .45);
  await tester.pump();
  await tester.enterText(finder, text);
  await tester.pump();
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  for (var attempt = 0; attempt < 2; attempt++) {
    await Scrollable.ensureVisible(tester.element(finder), alignment: .5);
    await tester.pump(const Duration(milliseconds: 250));
  }
  await tester.tap(finder);
  await tester.pump(const Duration(milliseconds: 250));
  await tester.pump();
}

Future<void> _wait(WidgetTester tester, Finder finder, String phase) =>
    _until(tester, () => finder.evaluate().isNotEmpty, phase);

Future<void> _until(
  WidgetTester tester,
  bool Function() ready,
  String phase,
) async {
  for (var attempt = 0; attempt < 150; attempt++) {
    await tester.pump(const Duration(milliseconds: 16));
    if (ready()) {
      await tester.pump(const Duration(milliseconds: 250));
      return;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 8)),
    );
  }
  fail('Missing result: $phase');
}
