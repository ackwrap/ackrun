import 'dart:convert';

import 'package:ackwrap_desktop/ackwrap_api.dart';
import 'package:ackwrap_desktop/library_options_api.dart';
import 'package:ackwrap_desktop/ui/source_nodes.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _uid = '0000000000000001';

void main() {
  testWidgets('group list matches wide, horizontal and card breakpoints', (
    tester,
  ) async {
    final fixture = _Fixture();
    _viewport(tester, const Size(1920, 1014));
    await tester.pumpWidget(_host(fixture));
    await _tap(tester, _button('节点分组'));
    final groupPanel = find.byKey(const ValueKey('node-groups-panel'));
    final groupTable = find.byKey(const ValueKey('node-groups-table'));
    final table = tester.widget<AckwrapTable>(groupTable);
    expect(table.columns, hasLength(10));
    expect(table.minimumWidth, 1120);
    expect(tester.getTopLeft(groupPanel), const Offset(252, 138));
    expect(tester.getSize(groupTable).width, 1640);
    expect(find.text('固定内置组'), findsOneWidget);
    expect(find.text('演示订阅、备用订阅'), findsOneWidget);
    final fixed = find.bySemanticsLabel('全球直连为固定内置组，不能删除');
    expect(fixed, findsOneWidget);
    expect(
      tester
          .widget<Checkbox>(
            find.byWidgetPredicate(
              (w) => w is Checkbox && w.semanticLabel == '全球直连为固定内置组，不能删除',
            ),
          )
          .onChanged,
      isNull,
    );

    tester.view.physicalSize = const Size(1440, 860);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(groupTable), const Offset(252, 186));
    expect(tester.getSize(groupTable), const Size(1160, 219));
    expect(tester.getSize(_button('智能快速配置')), const Size(124, 32));
    expect(tester.getSize(_button('新增节点组')), const Size(111, 32));
    final detail = _button('详情').first;
    expect(tester.getSize(detail), const Size(64, 32));
    expect(detail.hitTestable(), findsOneWidget);

    tester.view.physicalSize = const Size(1055, 850);
    await tester.pumpAndSettle();
    final horizontal = find.descendant(
      of: groupTable,
      matching: find.byWidgetPredicate(
        (w) =>
            w is SingleChildScrollView && w.scrollDirection == Axis.horizontal,
      ),
    );
    final scroll = tester.widget<SingleChildScrollView>(horizontal).controller!;
    expect(tester.getSize(groupTable).width, 775);
    expect(scroll.position.maxScrollExtent, 347);
    expect(detail.hitTestable(), findsNothing);
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(detail.hitTestable(), findsOneWidget);
    await _tap(tester, detail);
    expect(find.textContaining('当前匹配 2 个节点'), findsOneWidget);
    expect(fixture.previewQuery, containsPair('filter_include', '香港|HK'));
    await _escape(tester);
    expect(tester.widget<OutlinedButton>(detail).focusNode?.hasFocus, isTrue);

    tester.view.physicalSize = const Size(637, 790);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(groupPanel), const Offset(16, 134));
    expect(tester.getSize(groupTable).width, 590);
    expect(find.byType(AckwrapMobileTable), findsOneWidget);
    expect(find.byType(AckwrapTableCard), findsNothing);
    expect(find.bySemanticsLabel('选择当前页'), findsOneWidget);
    expect(horizontal, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'create and nested picker use Tab/Escape, preserve draft and retry a save',
    (tester) async {
      final fixture = _Fixture()..failSave = true;
      _viewport(tester, const Size(1440, 860));
      await tester.pumpWidget(_host(fixture));
      await _tap(tester, _button('节点分组'));
      final open = _button('新增节点组');
      await _tap(tester, open);
      final editor = find.byKey(const ValueKey('node-group-editor'));
      final name = find.byKey(const ValueKey('node-group-name'));
      expect(tester.getSize(editor).width, 760);
      expect(
        Focus.of(tester.element(find.byIcon(Icons.close_rounded))).hasFocus,
        isTrue,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      final input = find.descendant(
        of: name,
        matching: find.byType(EditableText),
      );
      expect(tester.widget<EditableText>(input).focusNode.hasFocus, isTrue);
      await _escape(tester);
      expect(editor, findsNothing);
      expect(tester.widget<OutlinedButton>(open).focusNode?.hasFocus, isTrue);
      expect(fixture.writes, isEmpty);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      await tester.enterText(name, '合成新分组');
      final selection = _button('手动选择节点（已选择 0 个）');
      await _tap(tester, selection);
      expect(
        tester.getSize(find.byKey(const ValueKey('node-group-picker'))).width,
        1120,
      );
      expect(fixture.pickerQuery, containsPair('enabled', 'true'));
      expect(find.text('停用的合成节点'), findsNothing);
      await _tap(tester, find.bySemanticsLabel('选择 合成香港节点'));
      await _escape(tester);
      final selected = _button('手动选择节点（已选择 1 个）');
      expect(selected, findsOneWidget);
      expect(
        tester.widget<OutlinedButton>(selected).focusNode?.hasFocus,
        isTrue,
      );

      await _tap(tester, _button('保存'));
      expect(editor, findsOneWidget);
      expect(find.text('节点组名称已存在。'), findsOneWidget);
      expect(tester.widget<EditableText>(input).controller.text, '合成新分组');
      fixture.failSave = false;
      await _tap(tester, _button('保存'));
      expect(editor, findsNothing);
      expect(fixture.writes.last.$3, containsPair('node_uids', [_uid]));
      expect(fixture.writes.last.$3, containsPair('filter_include', '.*'));
      expect(find.text('合成新分组'), findsOneWidget);
    },
  );

  testWidgets(
    'auto tolerance, quick configuration and delete stay explicit on a narrow window',
    (tester) async {
      final fixture = _Fixture();
      _viewport(tester, const Size(637, 790));
      await tester.pumpWidget(_host(fixture));
      await _tap(tester, _button('节点分组'));
      await _tap(tester, find.byTooltip('编辑').at(1));
      final editor = find.byKey(const ValueKey('node-group-editor'));
      expect(tester.getSize(editor).width, 605);
      final tolerance = find.byKey(const ValueKey('node-group-tolerance'));
      await tester.ensureVisible(tolerance);
      await tester.enterText(tolerance, '180');
      await _tap(tester, _button('保存'));
      expect(fixture.writes.last.$1, 'PUT');
      expect(fixture.writes.last.$3, containsPair('tolerance', 180));
      expect(fixture.writes.last.$3, containsPair('test_interval', 600));
      expect(fixture.writes.last.$3, containsPair('priority', 20));

      await _tap(tester, _button('智能快速配置'));
      final quick = find.byKey(const ValueKey('node-group-quick'));
      expect(tester.getSize(quick).width, 520);
      await _tap(tester, _button('演示订阅'));
      await _tap(tester, _button('ss'));
      await _tap(tester, _button('开始配置'));
      expect(fixture.writes.last.$2, 'node-groups/quick-setup');
      expect(fixture.writes.last.$3, {
        'filter_subscriptions': '1',
        'filter_protocols': 'ss',
      });
      await _tap(tester, find.bySemanticsLabel('选择当前页'));
      await _tap(tester, _button('批量删除'));
      expect(find.text('确定删除选中的 3 个节点组吗？'), findsOneWidget);
      await _tap(tester, _button('取消'));
      expect(fixture.writes, hasLength(2));
      await _tap(tester, _button('批量删除'));
      await _tap(
        tester,
        find.descendant(
          of: find.byKey(const ValueKey('node-group-delete')),
          matching: _button('删除'),
        ),
      );
      expect(fixture.writes.last.$3, {
        'ids': [1, 2, 3],
      });
      expect(find.textContaining('共 0 条'), findsOneWidget);
      expect(find.text('全球直连'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}

Finder _button(String label) => find.ancestor(
  of: find.text(label),
  matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
);

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _escape(WidgetTester tester) async {
  await tester.sendKeyEvent(LogicalKeyboardKey.escape);
  await tester.pumpAndSettle();
}

void _viewport(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Widget _host(_Fixture fixture) => MaterialApp(
  theme: ackwrapTheme(Brightness.dark),
  builder: (_, child) => AckwrapToastHost(child: child!),
  home: Scaffold(
    body: Builder(
      builder: (context) => Row(
        children: [
          if (MediaQuery.sizeOf(context).width >= 1024)
            const SizedBox(width: 224),
          Expanded(
            child: Column(
              children: [
                const SizedBox(height: 62),
                Expanded(
                  child: SourceNodes(
                    api: fixture.legacy,
                    optionsApi: fixture.options,
                    active: true,
                    refreshRevision: 0,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  ),
);

class _Fixture {
  final legacy = AckwrapApi(baseUri: Uri.parse('http://127.0.0.1:1'));
  late final options = LibraryOptionsApi(_request);
  final writes = <(String, String, Map<String, Object?>?)>[];
  Map<String, String>? previewQuery, pickerQuery;
  bool failSave = false;
  final groups = [for (var i = 1; i <= 3; i++) _group(i)];

  static Map<String, Object?> _group(int id) => {
    'id': id,
    'name': ['香港演示组', '自动选择', '备用演示组'][id - 1],
    'type': id == 2 ? 'urltest' : 'selector',
    'filter_protocols': id == 1
        ? 'ss,vless'
        : id == 2
        ? ''
        : 'trojan',
    'filter_subscriptions': id == 1
        ? '1,2'
        : id == 2
        ? ''
        : '3',
    'filter_include': id == 1 ? '香港|HK' : '.*',
    'filter_exclude': '过期|流量',
    'node_uids': '[]',
    'enabled': id != 3,
    'matched_node_count': 2,
    'test_url': 'http://127.0.0.1:1/fixture',
    'test_interval': 600,
    'tolerance': 100,
    'priority': id * 10,
  };

  Future<Object?> _request(
    String method,
    List<String> path, {
    Map<String, String>? query,
    Map<String, Object?>? body,
  }) async {
    final key = path.join('/');
    if (method == 'POST' && key == 'nodes/flags') return {'items': []};
    if (method != 'GET') writes.add((method, key, body));
    switch ((method, key)) {
      case ('GET', 'node-groups'):
        return [...groups];
      case ('GET', 'nodes/facets'):
        return {
          'total': 63,
          'types': [
            for (final (value, count) in [
              ('ss', 32),
              ('vless', 23),
              ('trojan', 8),
            ])
              {'value': value, 'label': value, 'count': count},
          ],
          'subscriptions': [
            for (final (id, label, count) in [
              ('1', '演示订阅', 30),
              ('2', '备用订阅', 23),
              ('3', '本地节点', 10),
            ])
              {'value': id, 'label': label, 'count': count},
          ],
        };
      case ('GET', 'node-groups/preview'):
        previewQuery = query;
        return [_node(1), _node(2)];
      case ('GET', 'nodes'):
        if (query?['enabled'] == 'true') pickerQuery = query;
        return {
          'total': 3,
          'items': [_node(1), _node(2), _node(3)],
        };
      case ('POST', 'node-groups'):
        if (failSave) throw const ApiException('fixture-only', statusCode: 409);
        final created = {
          ..._group(1),
          ...body!,
          'id': 4,
          'node_uids': jsonEncode(body['node_uids']),
        };
        groups.add(created);
        return created;
      case ('PUT', 'node-groups/2'):
        groups[1] = {
          ...groups[1],
          ...body!,
          'node_uids': jsonEncode(body['node_uids']),
        };
        return {'success': true};
      case ('POST', 'node-groups/quick-setup'):
        return {'success': true};
      case ('POST', 'node-groups/batch-delete'):
        groups.removeWhere(
          (item) => (body!['ids'] as List<int>).contains(item['id']),
        );
        return {'success': true};
      default:
        throw StateError('unexpected fixture request');
    }
  }

  static Map<String, Object?> _node(int id) => {
    'id': id,
    'uid': '$id'.padLeft(16, '0'),
    'name': ['合成香港节点', '合成备用节点', '停用的合成节点'][id - 1],
    'type': 'ss',
    'enabled': id < 3,
    'preferred': false,
    'latency_ms': 32,
    'subscription_id': 1,
    'subscription_name': '演示订阅',
    'status': 'available',
  };
}
