import 'dart:convert';
import 'dart:io';

import 'package:ackwrap_desktop/ackwrap_api.dart';
import 'package:ackwrap_desktop/routing_api.dart';
import 'package:ackwrap_desktop/ui/routing_page.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/geo_rule_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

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

        await _tap(tester, _key('routing-edit:100'));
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
        await _wait(tester, find.text('规则草稿已更新，尚未生效。'), 'verified GEO edit');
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
}

Iterable<Map<String, String>> _tagRequests(GeoRuleFixture fixture) => fixture
    .calls
    .where((item) => item['path'] == '/api/v1/rules/geo/tags')
    .map((item) => item['query']! as Map<String, String>);

Future<void> _fixture(
  WidgetTester tester,
  int width,
  Future<void> Function(GeoRuleFixture) run,
) async {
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
        theme: ackwrapTheme(Brightness.dark),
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

Future<void> _open(WidgetTester tester) async {
  final editor = _key('routing-rule-editor-panel');
  await _until(
    tester,
    () => editor.evaluate().isEmpty,
    'previous editor closed',
  );
  final menu = find.byTooltip('展开规则操作');
  if (menu.evaluate().isNotEmpty) {
    await _tap(tester, menu);
    final geo = find.widgetWithText(MenuItemButton, 'GEO 规则');
    await _until(
      tester,
      () => tester.widget<MenuItemButton>(geo).onPressed != null,
      'GEO menu item enabled',
    );
    await _tap(tester, geo);
  } else {
    final geo = find.widgetWithText(AckwrapActionButton, 'GEO 规则');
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
  await _tap(tester, find.text(text).last);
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
