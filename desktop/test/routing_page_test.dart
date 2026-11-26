import 'dart:async';

import 'package:ackwrap_desktop/ackwrap_api.dart' show ApiException;
import 'package:ackwrap_desktop/routing_api.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:ackwrap_desktop/ui/routing_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('creates, edits, toggles and confirms deletion of drafts', (
    tester,
  ) async {
    _setSize(tester, const Size(1040, 900));
    final backend = _TestBackend([_rule(1, 'Original rule')]);
    var configClicks = 0;
    await tester.pumpWidget(
      _host(backend.api, onOpenConfiguration: () => configClicks++),
    );
    await tester.pumpAndSettle();
    expect(find.text('草稿与生效'), findsOneWidget);
    final draftNotice = find.textContaining('规则修改只保存为草稿');
    expect(draftNotice, findsOneWidget);
    final notice = tester.widget<Text>(draftNotice).data!;
    expect(notice, contains('配置生成'));
    expect(notice, contains('重载配置'));
    await _tap(tester, find.text('前往配置生成'));
    expect(configClicks, 1);
    expect(backend.writes, isEmpty);

    await _tap(tester, find.text('自定义规则'));
    expect(find.text('添加路由规则'), findsOneWidget);
    await _tap(tester, find.text('保存规则草稿'));
    expect(find.text('请输入规则名称。'), findsOneWidget);
    expect(find.text('请输入至少一个匹配值。'), findsOneWidget);
    expect(backend.writes, isEmpty);

    await tester.enterText(_key('routing-rule-name'), '  Sample range  ');
    await _choose(tester, 'routing-rule-type', 'IP CIDR');
    await _choose(tester, 'routing-rule-action', '阻断 block');
    await tester.enterText(_key('routing-rule-values'), '192.0.2.0/99');
    await _tap(tester, find.text('保存规则草稿'));
    expect(find.textContaining('有效的 IPv4 / IPv6'), findsOneWidget);
    expect(backend.writes, isEmpty);

    await tester.enterText(
      _key('routing-rule-values'),
      ' 192.0.2.0/24 \n\n2001:db8::/32\n192.0.2.0/24',
    );
    await _tap(tester, _key('routing-rule-invert'));
    await _tap(tester, find.text('保存规则草稿'));
    expect(find.text('规则草稿已添加，尚未生效。'), findsOneWidget);
    expect(find.text('Sample range'), findsOneWidget);
    expect(backend.writes.single.body, {
      'name': 'Sample range',
      'priority': 0,
      'rule_type': 'ip_cidr',
      'values': ['192.0.2.0/24', '2001:db8::/32'],
      'outbound': 'block',
      'enabled': true,
      'invert': true,
    });

    await _tap(tester, _key('routing-edit:2'));
    expect(find.text('编辑路由规则'), findsOneWidget);
    expect(find.text('Sample range'), findsWidgets);
    final restored = tester.widget<AckwrapCheckbox>(
      _key('routing-rule-invert'),
    );
    expect(restored.value, isTrue);
    await tester.enterText(_key('routing-rule-name'), 'Renamed range');
    await _tap(tester, find.text('保存规则草稿'));
    expect(find.text('Renamed range'), findsOneWidget);
    expect(backend.writes.last.path, ['rules', '2']);
    expect(backend.writes.last.body?['priority'], 20);

    await _tap(tester, _key('routing-toggle:2'));
    final disabledRow = _key('routing-rule:2');
    expect(
      find.descendant(of: disabledRow, matching: find.text('已停用')),
      findsOneWidget,
    );
    expect(backend.writes.last.body?['enabled'], isFalse);
    expect(backend.writes.last.body?['values'], [
      '192.0.2.0/24',
      '2001:db8::/32',
    ]);

    await _tap(tester, _key('routing-delete:2'));
    expect(find.text('删除路由规则？'), findsOneWidget);
    expect(backend.writes.length, 3);
    await _tap(tester, find.text('取消'));
    expect(backend.writes.length, 3);
    await _tap(tester, _key('routing-delete:2'));
    await _tap(tester, find.text('删除草稿规则'));
    expect(find.text('规则已从草稿中删除，当前配置未改变。'), findsOneWidget);
    expect(find.text('Renamed range'), findsNothing);
    expect(backend.writes.map((write) => write.method), [
      'POST',
      'PUT',
      'PUT',
      'DELETE',
    ]);
    expect(
      backend.writes.every((write) => write.path.first == 'rules'),
      isTrue,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('filters and shows protected details in a narrow dark window', (
    tester,
  ) async {
    _setSize(tester, const Size(355, 560));
    final backend = _TestBackend([
      _rule(1, 'Domain suffix', values: ['test.example']),
      _rule(2, 'Domain keyword', type: 'domain_keyword', enabled: false),
      _rule(
        3,
        'Device policy',
        type: 'source_ip_cidr',
        values: ['192.0.2.5/32'],
        directDomains: ['allowed.example'],
      ),
      _rule(4, 'Unknown matcher', type: 'future_type', enabled: false),
      _rule(
        5,
        'Global default',
        type: 'fallback',
        systemKey: 'global_direct',
        values: [],
      ),
    ]);
    await tester.pumpWidget(_host(backend.api, dark: true, textScale: 1.35));
    await tester.pumpAndSettle();
    final scroller = find
        .descendant(
          of: _key('routing-scroll'),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(
      _key('routing-search'),
      120,
      scrollable: scroller,
    );
    await tester.enterText(_key('routing-search'), 'TEST.EXAMPLE');
    await tester.pumpAndSettle();
    expect(find.text('显示 1 / 5 条'), findsOneWidget);
    await tester.enterText(_key('routing-search'), '');
    await _choose(tester, 'routing-status-filter', '已停用');
    expect(find.text('显示 2 / 5 条'), findsOneWidget);
    await _choose(tester, 'routing-type-filter', '域名关键词');
    expect(find.text('显示 1 / 5 条'), findsOneWidget);
    await _choose(tester, 'routing-type-filter', '域名后缀');
    expect(find.text('没有符合当前筛选条件的规则'), findsOneWidget);

    await _choose(tester, 'routing-status-filter', '全部状态');
    await _choose(tester, 'routing-type-filter', '其他类型');
    expect(find.text('显示 3 / 5 条'), findsOneWidget);
    await tester.scrollUntilVisible(
      _key('routing-details:3'),
      120,
      scrollable: scroller,
    );
    expect(find.text('设备保护 · 只读'), findsOneWidget);
    expect(_key('routing-edit:3'), findsNothing);
    expect(_key('routing-delete:3'), findsNothing);
    expect(_key('routing-toggle:3'), findsNothing);
    await _tap(tester, _key('routing-details:3'));
    expect(find.text('规则详情'), findsOneWidget);
    expect(find.text('allowed.example'), findsOneWidget);
    await _tap(tester, find.text('关闭'));

    await tester.scrollUntilVisible(
      _key('routing-details:5'),
      120,
      scrollable: scroller,
    );
    expect(find.text('最终策略'), findsOneWidget);
    expect(_key('routing-edit:4'), findsNothing);
    expect(_key('routing-edit:5'), findsNothing);

    await tester.scrollUntilVisible(
      find.text('自定义规则'),
      -120,
      scrollable: scroller,
    );
    await _tap(tester, find.text('自定义规则'));
    expect(find.text('添加路由规则'), findsOneWidget);
    expect(_key('routing-rule-name'), findsOneWidget);
    await _tap(tester, find.text('取消'));
    expect(backend.writes, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('keeps failed edits and never renders raw service errors', (
    tester,
  ) async {
    _setSize(tester, const Size(920, 800));
    const raw = 'synthetic raw service detail';
    final backend = _TestBackend([_rule(1, 'Before edit')])
      ..writeError = const ApiException(raw, statusCode: 409);
    await tester.pumpWidget(_host(backend.api));
    await tester.pumpAndSettle();
    await _tap(tester, _key('routing-edit:1'));
    await tester.enterText(_key('routing-rule-name'), 'Kept edit');
    await _tap(tester, find.text('保存规则草稿'));
    expect(find.text('规则名称与已有规则或策略冲突，请换一个名称。'), findsOneWidget);
    expect(find.text('Kept edit'), findsOneWidget);
    expect(find.textContaining(raw), findsNothing);
    expect(find.text('编辑路由规则'), findsOneWidget);
    expect(backend.writes.length, 1);

    backend.writeError = null;
    await _tap(tester, find.text('保存规则草稿'));
    expect(find.text('Kept edit'), findsOneWidget);
    expect(find.text('编辑路由规则'), findsNothing);
    expect(find.text('规则草稿已更新，尚未生效。'), findsOneWidget);

    backend.readError = const ApiException(raw);
    await _tap(tester, find.text('刷新规则'));
    expect(find.textContaining('下方为上次结果，暂不可修改'), findsOneWidget);
    expect(find.text('Kept edit'), findsOneWidget);
    expect(find.textContaining(raw), findsNothing);
    expect(
      tester.widget<TextButton>(_key('routing-toggle:1')).onPressed,
      isNull,
    );
    backend.readError = null;
    await _tap(tester, find.text('刷新规则'));
    expect(
      tester.widget<TextButton>(_key('routing-toggle:1')).onPressed,
      isNotNull,
    );
  });

  testWidgets('blocks a duplicate write and coalesces refresh during it', (
    tester,
  ) async {
    _setSize(tester, const Size(920, 800));
    final pending = Completer<void>();
    final backend = _TestBackend([_rule(1, 'Before toggle')])
      ..writeBarrier = pending.future;
    await tester.pumpWidget(_host(backend.api));
    await tester.pumpAndSettle();
    final toggle = _key('routing-toggle:1');
    await tester.tap(toggle);
    await tester.tap(toggle);
    await tester.pump();
    expect(backend.writes.length, 1);
    expect(tester.widget<TextButton>(toggle).onPressed, isNull);
    expect(backend.reads, 2); // initial load and preflight

    await tester.pumpWidget(_host(backend.api, refreshRevision: 1));
    await tester.pump();
    expect(backend.reads, 2);
    pending.complete();
    await tester.pumpAndSettle();
    expect(backend.reads, 3);
    expect(find.text('已在草稿中停用规则，尚未生效。'), findsOneWidget);
  });

  testWidgets('dismisses an open draft when the connection is replaced', (
    tester,
  ) async {
    _setSize(tester, const Size(920, 800));
    final first = _TestBackend([_rule(1, 'First connection')]);
    final next = _TestBackend([_rule(1, 'Next connection')]);
    await tester.pumpWidget(_host(first.api));
    await tester.pumpAndSettle();
    await _tap(tester, _key('routing-edit:1'));
    await tester.enterText(_key('routing-rule-name'), 'Stale change');
    await tester.pumpWidget(_host(next.api));
    await tester.pumpAndSettle();
    expect(first.writes, isEmpty);
    expect(next.writes, isEmpty);
    expect(find.text('编辑路由规则'), findsNothing);
    expect(find.text('Stale change'), findsNothing);
    expect(find.text('Next connection'), findsOneWidget);
    expect(find.text('First connection'), findsNothing);
  });

  testWidgets(
    'only reads rule subscription metadata on explicit view or refresh',
    (tester) async {
      _setSize(tester, const Size(920, 800));
      const privateFixture = 'https://example.invalid/test?token=synthetic';
      const rawError = 'synthetic upstream failure';
      final backend = _TestBackend([]);
      backend.ruleSubscriptions.addAll([
        {
          'id': 1,
          'name': 'Sample providers',
          'url': privateFixture,
          'tag': 'sample',
          'format': 'source',
          'enabled': true,
          'sync_status': 'syncing',
          'sync_progress': 30,
        },
        {
          'id': 2,
          'name': privateFixture,
          'url': privateFixture,
          'tag': 'synthetic',
          'format': 'clash',
          'enabled': false,
          'sync_status': 'failed',
          'sync_progress': 0,
          'sync_error': rawError,
        },
      ]);
      await tester.pumpWidget(_host(backend.api));
      await tester.pumpAndSettle();
      expect(backend.subscriptionReads, 0);
      await _tap(tester, find.text('规则订阅'));
      expect(backend.subscriptionReads, 1);
      expect(find.text('服务端同步中 30%'), findsOneWidget);
      expect(find.text('同步失败'), findsOneWidget);
      expect(find.text('Sample providers'), findsOneWidget);
      expect(find.text('规则订阅 #2'), findsOneWidget);
      expect(find.textContaining(privateFixture), findsNothing);
      expect(find.textContaining(rawError), findsNothing);

      backend.ruleSubscriptions.first['sync_status'] = 'updated';
      await _tap(tester, find.text('刷新状态'));
      expect(backend.subscriptionReads, 2);
      expect(find.text('已更新'), findsOneWidget);
      expect(find.text('服务端同步中 30%'), findsNothing);

      backend.subscriptionError = const ApiException(rawError);
      await _tap(tester, find.text('刷新状态'));
      expect(backend.subscriptionReads, 3);
      expect(find.text('无法读取规则订阅，请刷新状态。'), findsOneWidget);
      expect(find.textContaining(rawError), findsNothing);
      expect(backend.writes, isEmpty);
    },
  );
}

typedef _Write = ({
  String method,
  List<String> path,
  Map<String, Object?>? body,
});

class _TestBackend {
  _TestBackend(this.rules);

  final List<Map<String, Object?>> rules;
  final ruleSubscriptions = <Map<String, Object?>>[];
  final writes = <_Write>[];
  late final RoutingApi api = RoutingApi(_request);
  Object? readError, writeError, subscriptionError;
  Future<void>? writeBarrier;
  int reads = 0, subscriptionReads = 0;

  Future<Object?> _request(
    String method,
    List<String> path, {
    Map<String, String>? query,
    Map<String, Object?>? body,
  }) async {
    expect(path.first, 'rules');
    expect(query, isNull);
    if (method == 'GET' && path.length == 1) {
      reads++;
      if (readError case final error?) throw error;
      return rules.map(Map<String, Object?>.of).toList();
    }
    if (method == 'GET' && path.length == 2 && path.last == 'subscriptions') {
      subscriptionReads++;
      if (subscriptionError case final error?) throw error;
      return ruleSubscriptions.map(Map<String, Object?>.of).toList();
    }
    writes.add((method: method, path: path, body: body));
    if (writeError case final error?) throw error;
    if (writeBarrier case final pending?) await pending;
    if (method == 'POST' && path.length == 1) {
      final id = rules.length + 1;
      final row = {...body!, 'id': id, 'priority': id * 10, 'is_system': false};
      rules.add(row);
      return row;
    }
    final id = int.parse(path.last);
    final index = rules.indexWhere((rule) => rule['id'] == id);
    if (method == 'PUT' && index >= 0) {
      return rules[index] = {...rules[index], ...body!};
    }
    if (method == 'DELETE' && index >= 0) {
      rules.removeAt(index);
      return {'success': true};
    }
    throw StateError('Unexpected test request');
  }
}

Map<String, Object?> _rule(
  int id,
  String name, {
  String type = 'domain_suffix',
  List<String> values = const ['sample.invalid'],
  bool enabled = true,
  String? systemKey,
  List<String>? directDomains,
}) => {
  'id': id,
  'name': name,
  'priority': id * 10,
  'rule_type': type,
  'values': values,
  'outbound': 'direct',
  'enabled': enabled,
  'invert': false,
  'is_system': systemKey != null,
  'system_key': ?systemKey,
  'direct_domains': ?directDomains,
};

Widget _host(
  RoutingApi api, {
  int refreshRevision = 0,
  VoidCallback? onOpenConfiguration,
  bool dark = false,
  double textScale = 1,
}) => MaterialApp(
  theme: ackwrapTheme(Brightness.light),
  darkTheme: ackwrapTheme(Brightness.dark),
  themeMode: dark ? ThemeMode.dark : ThemeMode.light,
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(
      context,
    ).copyWith(textScaler: TextScaler.linear(textScale)),
    child: AckwrapToastHost(child: child!),
  ),
  home: Scaffold(
    body: RoutingPage(
      api: api,
      refreshRevision: refreshRevision,
      onOpenConfiguration: onOpenConfiguration,
    ),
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

Future<void> _choose(WidgetTester tester, String key, String choice) async {
  await _tap(tester, _key(key));
  await _tap(tester, find.text(choice).last);
}
