import 'dart:async';

import 'package:ackwrap_desktop/ackwrap_api.dart' show ApiException;
import 'package:ackwrap_desktop/l10n/desktop_language.dart';
import 'package:ackwrap_desktop/routing_api.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:ackwrap_desktop/ui/routing_page.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/select_interaction.dart';

void main() {
  testWidgets('English labels preserve legacy system rules and custom names', (
    tester,
  ) async {
    initializeDesktopLanguage(const [Locale('en')]);
    addTearDown(() => initializeDesktopLanguage(const [Locale('zh')]));
    _setSize(tester, const Size(1440, 900));
    final backend = _TestBackend([
      _rule(1, '广告拦截'),
      _rule(2, '自定义样例'),
      {..._rule(3, '最终策略', values: []), 'is_system': true},
    ]);
    await tester.pumpWidget(_host(backend.api));
    await tester.pumpAndSettle();
    expect(find.text('Ad Blocking'), findsOneWidget);
    expect(find.text('Final strategy'), findsOneWidget);
    expect(find.text('Domain Suffix'), findsWidgets);
    expect(find.text('自定义样例'), findsOneWidget);
    expect(_key('routing-edit:1'), findsNothing);
    expect(_key('routing-edit:2'), findsOneWidget);
    expect(_key('routing-edit:3'), findsNothing);
    expect(RouteRuleDraft.validateName('广告拦截'), isNotNull);
    expect(RouteRuleDraft.validateName('Ad Blocking'), isNull);
    expect(tester.takeException(), isNull);
  });

  for (final narrow in [false, true]) {
    testWidgets('deletes a proxy rule after confirmation (narrow: $narrow)', (
      tester,
    ) async {
      _setSize(tester, narrow ? const Size(355, 650) : const Size(1500, 900));
      final backend = _TestBackend([
        {
          ..._rule(
            1,
            'Sample proxy',
            type: narrow ? 'source_ip_cidr' : 'geosite',
            directDomains: narrow ? ['allowed.example'] : null,
          ),
          'outbound': 'proxy',
        },
        _rule(2, 'Protected', systemKey: 'ad_block'),
      ]);
      await tester.pumpWidget(_host(backend.api));
      await tester.pumpAndSettle();
      if (narrow) await _tap(tester, find.text('Sample proxy'));
      expect(_key('routing-delete:2'), findsNothing);
      await _tap(tester, _key('routing-delete:1'));
      expect(find.textContaining('如有专属代理策略，也会一并删除'), findsOneWidget);
      await _tap(tester, find.text('取消'));
      expect(backend.writes, isEmpty);
      await _tap(tester, _key('routing-delete:1'));
      await _tap(tester, find.text('确认删除'));
      expect(backend.writes.single.method, 'DELETE');
      expect(backend.writes.single.path, ['rules', '1']);
      expect(find.text('Sample proxy'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('creates, edits, toggles and confirms deletion of drafts', (
    tester,
  ) async {
    _setSize(tester, const Size(1040, 900));
    final backend = _TestBackend([_rule(1, 'Original rule')]);
    await tester.pumpWidget(_host(backend.api));
    await tester.pumpAndSettle();
    expect(find.textContaining('不替代 OpenWrt'), findsNothing);
    expect(find.text('前往配置生成'), findsNothing);
    expect(backend.writes, isEmpty);

    await _tap(tester, find.text('自定义规则'));
    expect(find.text('添加路由规则'), findsOneWidget);
    await _tap(tester, find.text('保存规则'));
    expect(find.text('请输入规则名称。'), findsOneWidget);
    expect(find.text('请输入至少一个匹配值。'), findsOneWidget);
    expect(backend.writes, isEmpty);

    await tester.enterText(_key('routing-rule-name'), '  Sample range  ');
    await _choose(tester, 'routing-rule-type', 'IP CIDR');
    await _choose(tester, 'routing-rule-action', '阻断 block');
    await tester.enterText(_key('routing-rule-values'), '192.0.2.0/99');
    await _tap(tester, find.text('保存规则'));
    expect(find.textContaining('有效的 IPv4 / IPv6'), findsOneWidget);
    expect(backend.writes, isEmpty);

    await tester.enterText(
      _key('routing-rule-values'),
      ' 192.0.2.0/24 \n\n2001:db8::/32\n192.0.2.0/24',
    );
    await _tap(tester, find.text('反向匹配'));
    final preview = tester.widget<SelectableText>(
      find.descendant(
        of: _key('routing-draft-preview'),
        matching: find.byType(SelectableText),
      ),
    );
    expect(preview.data, contains('"action": "reject"'));
    expect(preview.data, contains('"ip_cidr"'));
    expect(preview.data, contains('"invert": true'));
    expect(RegExp('192.0.2.0/24').allMatches(preview.data!).length, 1);
    await _tap(tester, find.text('保存规则'));
    expect(find.text('规则已添加，将自动应用。'), findsOneWidget);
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
    await _tap(tester, find.text('保存规则'));
    expect(find.text('Renamed range'), findsOneWidget);
    expect(backend.writes.last.path, ['rules', '2']);
    expect(backend.writes.last.body?['priority'], 20);

    await _tap(tester, _key('routing-toggle:2'));
    final disabledRow = _key('routing-rule:2');
    expect(
      find.descendant(of: disabledRow, matching: find.text('停用')),
      findsOneWidget,
    );
    expect(backend.writes.last.body?['enabled'], isFalse);
    expect(backend.writes.last.body?['values'], [
      '192.0.2.0/24',
      '2001:db8::/32',
    ]);

    await _tap(tester, _key('routing-delete:2'));
    expect(find.text('删除规则'), findsOneWidget);
    expect(backend.writes.length, 3);
    await _tap(tester, find.text('取消'));
    expect(backend.writes.length, 3);
    await _tap(tester, _key('routing-delete:2'));
    await _tap(tester, find.text('确认删除'));
    expect(find.text('规则已删除，将自动应用。'), findsOneWidget);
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

  testWidgets('rule emoji picker selects flags and preserves the draft', (
    tester,
  ) async {
    _setSize(tester, const Size(440, 680));
    final backend = _TestBackend([_rule(1, 'Fixture rule')]);
    await tester.pumpWidget(_host(backend.api, dark: true, textScale: 1.2));
    await tester.pumpAndSettle();
    expect(find.byType(AckwrapMobileTable), findsWidgets);
    expect(find.byType(AckwrapTableCard), findsNothing);
    await _tap(tester, find.text('Fixture rule'));
    await _tap(tester, _key('routing-edit:1'));
    final chooser = find.byTooltip('选择名称图标');
    final panel = _key('routing-emoji-panel');
    await _tap(tester, chooser);
    expect(find.text('常用'), findsOneWidget);
    await _tap(tester, find.text('地区'));
    expect(_key('routing-emoji:🇯🇵'), findsOneWidget);
    await tester.enterText(_key('routing-emoji-search'), 'us');
    await tester.pumpAndSettle();
    await _tap(tester, _key('routing-emoji:🇺🇸'));
    expect(panel, findsNothing);
    expect(find.byType(AckwrapCountryFlag), findsOneWidget);
    expect(backend.writes, isEmpty);

    await _tap(tester, chooser);
    await _tap(tester, find.text('清除'));
    expect(find.byType(AckwrapCountryFlag), findsNothing);
    await _tap(tester, chooser);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    expect(_key('routing-rule-name'), findsOneWidget);
    await _tap(tester, chooser);
    await tester.enterText(_key('routing-emoji-custom'), 'not emoji');
    await tester.pumpAndSettle();
    expect(find.text('请输入一个 emoji'), findsOneWidget);
    await tester.enterText(_key('routing-emoji-custom'), '🇧🇪');
    await _tap(tester, find.text('使用'));
    expect(panel, findsNothing);
    expect(backend.writes, isEmpty);
    expect(
      tester.widget<TextFormField>(_key('routing-rule-name')).controller!.text,
      'Fixture rule',
    );
    await _tap(tester, find.text('保存规则'));
    expect(backend.writes.single.body?['name'], '🇧🇪 Fixture rule');
    expect(
      tester
          .widget<AckwrapCountryFlag>(find.byType(AckwrapCountryFlag))
          .countryCode,
      'BE',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'mobile rules align short actions and open a shared action sheet',
    (tester) async {
      _setSize(tester, const Size(390, 720));
      final backend = _TestBackend([
        {..._rule(1, 'Ad block', systemKey: 'ad_block'), 'outbound': 'block'},
        {
          ..._rule(2, 'Sample policy', type: 'geosite', values: ['example']),
          'outbound': 'proxy',
        },
        {..._rule(3, 'Skip'), 'outbound': 'bypass'},
        {..._rule(4, 'Stop'), 'outbound': 'reject'},
        for (var i = 5; i <= 18; i++) _rule(i, 'Sample $i'),
      ]);
      await tester.pumpWidget(
        _host(backend.api, dark: true, density: AckwrapDensity.mobile),
      );
      await tester.pumpAndSettle();
      Finder inTable(String text) =>
          find.descendant(of: _key('routing-table'), matching: find.text(text));
      for (final label in ['阻断', '策略', '绕过', '拒绝']) {
        expect(
          tester.getCenter(inTable(label)).dx,
          closeTo(tester.getCenter(inTable('动作')).dx, 1),
        );
      }
      expect(
        tester.getCenter(_key('routing-toggle:2')).dx,
        closeTo(tester.getCenter(inTable('状态')).dx, 1),
      );
      expect(inTable('直连'), findsWidgets);
      for (final label in ['#2', '系统默认', 'GeoSite', 'example', '策略 proxy']) {
        expect(inTable(label), findsNothing);
      }
      expect(_key('routing-order:2'), findsOneWidget);
      expect(_key('routing-order:1'), findsNothing);
      await _tap(tester, inTable('广告拦截'));
      expect(find.textContaining('系统默认'), findsOneWidget);
      expect(_key('routing-delete:1'), findsNothing);
      await _tap(tester, find.byType(CloseButton));

      final row = _key('routing-rule:2');
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      final before = tester.getRect(row);
      await tester.tap(inTable('Sample policy'));
      await tester.pumpAndSettle();
      expect(_key('routing-action-sheet'), findsOneWidget);
      expect(find.textContaining('#2 · GeoSite'), findsOneWidget);
      expect(find.text('example'), findsOneWidget);
      for (final action in ['edit', 'edit-strategy', 'delete', 'details']) {
        expect(_key('routing-$action:2'), findsOneWidget);
      }
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(tester.getRect(row), before);
      await _tap(
        tester,
        find.descendant(
          of: row,
          matching: find.byIcon(Icons.chevron_right_rounded),
        ),
      );
      await _tap(tester, _key('routing-delete:2'));
      expect(_key('routing-action-sheet'), findsNothing);
      expect(find.text('确认删除'), findsOneWidget);
      await _tap(tester, find.text('取消'));
      expect(backend.writes, isEmpty);
      await _tap(tester, _key('routing-toggle:2'));
      expect(backend.writes.single.path, ['rules', '2']);
      expect(_key('routing-action-sheet'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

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
    expect(find.text('排序'), findsNothing);
    expect(_key('routing-search'), findsNothing);
    await _tap(tester, find.byTooltip('展开规则操作'));
    await _tap(tester, find.text('筛选'));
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
    await tester.pumpAndSettle();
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
      _key('routing-rule:3'),
      120,
      scrollable: scroller,
    );
    expect(find.byTooltip('请在 WebUI 中编辑设备规则'), findsWidgets);
    await _tap(tester, find.text('Device policy'));
    expect(_key('routing-edit:3'), findsNothing);
    expect(_key('routing-delete:3'), findsOneWidget);
    expect(_key('routing-toggle:3'), findsNothing);
    await _tap(tester, _key('routing-details:3'));
    expect(find.text('规则详情：Device policy'), findsOneWidget);
    expect(find.text('allowed.example'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      _key('routing-rule:5'),
      120,
      scrollable: scroller,
    );
    expect(find.text('最终策略'), findsOneWidget);
    expect(_key('routing-edit:4'), findsNothing);
    expect(_key('routing-edit:5'), findsNothing);

    await _tap(tester, find.byTooltip('展开规则操作（筛选中）'));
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
    await _tap(tester, find.text('保存规则'));
    expect(find.text('规则名称与已有规则或策略冲突，请换一个名称。'), findsOneWidget);
    expect(find.text('Kept edit'), findsOneWidget);
    expect(find.textContaining(raw), findsNothing);
    expect(find.text('编辑路由规则'), findsOneWidget);
    expect(backend.writes.length, 1);

    backend.writeError = null;
    await _tap(tester, find.text('保存规则'));
    expect(find.text('Kept edit'), findsOneWidget);
    expect(find.text('编辑路由规则'), findsNothing);
    expect(find.text('规则已更新，将自动应用。'), findsOneWidget);

    backend.readError = const ApiException(raw);
    await _tap(tester, find.text('刷新'));
    expect(find.textContaining('下方为上次结果，暂不可修改'), findsOneWidget);
    expect(find.text('Kept edit'), findsOneWidget);
    expect(find.textContaining(raw), findsNothing);
    expect(
      tester.widget<AckwrapActionButton>(_key('routing-toggle:1')).onPressed,
      isNull,
    );
    backend.readError = null;
    await _tap(tester, find.text('刷新'));
    expect(
      tester.widget<AckwrapActionButton>(_key('routing-toggle:1')).onPressed,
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
    await tester.ensureVisible(toggle);
    await tester.pumpAndSettle();
    await tester.tap(toggle);
    await tester.tap(toggle);
    await tester.pump();
    expect(backend.writes.length, 1);
    expect(tester.widget<AckwrapActionButton>(toggle).onPressed, isNull);
    expect(backend.reads, 2); // initial load and preflight

    await tester.pumpWidget(_host(backend.api, refreshRevision: 1));
    await tester.pump();
    expect(backend.reads, 2);
    pending.complete();
    await tester.pumpAndSettle();
    expect(backend.reads, 3);
    expect(find.text('规则已停用，将自动应用。'), findsOneWidget);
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

  for (final width in [420.0, 1280.0]) {
    testWidgets('Geo category progress, failure and retry at $width', (
      tester,
    ) async {
      _setSize(tester, Size(width, 900));
      final backend = _TestBackend([
        _rule(
          1,
          'Category test',
          type: 'geosite',
          values: ['example'],
          enabled: false,
        ),
      ])..category = 'syncing';
      await tester.pumpWidget(_host(backend.api, dark: width < 640));
      await tester.pumpAndSettle();
      final usage = _key('routing-geo-usage');
      Finder inUsage(Finder item) => find.descendant(of: usage, matching: item);
      expect(usage, findsNothing);
      await _tap(tester, _key('routing-toggle:1'));
      expect(find.textContaining('geosite-example · 37%'), findsOneWidget);
      expect(inUsage(find.text('37%')), findsOneWidget);
      expect(inUsage(find.text('已就绪 0/1')), findsOneWidget);
      expect(inUsage(find.text('Category test')), findsOneWidget);
      final list = tester.getRect(_key('routing-list-section'));
      final panel = tester.getRect(usage);
      expect(panel.left, list.left);
      expect(panel.right, list.right);
      expect(panel.top, greaterThan(list.bottom));
      expect(
        panel.bottom,
        lessThan(tester.getRect(_key('routing-subscriptions-section')).top),
      );
      backend.category = 'failed';
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(inUsage(find.text('请求超时')), findsOneWidget);
      expect(find.textContaining('geosite-example · 请求超时'), findsOneWidget);
      await _tap(tester, inUsage(find.byTooltip('重试')));
      expect(backend.category, 'ready');
      expect(find.textContaining('Geo 已就绪'), findsOneWidget);
      expect(inUsage(find.text('已就绪 1/1')), findsOneWidget);
      backend.geoError = true;
      await tester.pumpWidget(
        _host(backend.api, dark: width < 640, refreshRevision: 1),
      );
      await tester.pumpAndSettle();
      expect(inUsage(find.text('无法读取 Geo 进度')), findsOneWidget);
      expect(inUsage(find.text('已就绪 1/1')), findsNothing);
      backend.geoError = false;
      await _tap(tester, inUsage(find.text('刷新状态')));
      expect(inUsage(find.text('已就绪 1/1')), findsOneWidget);
      await _tap(tester, _key('routing-geo-disclosure'));
      expect(find.text('数据说明'), findsNothing);
      expect(find.text('geosite-example'), findsOneWidget);
      expect(inUsage(find.text('geosite-example')), findsOneWidget);
      await _tap(tester, _key('routing-toggle:1'));
      expect(usage, findsNothing);
      expect(tester.takeException(), isNull);
    });
    testWidgets('Geo progress preserves card layout at $width', (tester) async {
      _setSize(tester, Size(width, 900));
      final backend = _TestBackend([]);
      await tester.pumpWidget(_host(backend.api));
      await tester.pumpAndSettle();
      final header = _key('routing-geo-disclosure');
      void checkArrow(IconData icon) {
        final arrow = find.descendant(of: header, matching: find.byIcon(icon));
        expect(
          tester.getRect(arrow).right,
          closeTo(tester.getRect(header).right, 1),
        );
      }

      checkArrow(Icons.keyboard_arrow_down);
      await _tap(tester, header);
      checkArrow(Icons.keyboard_arrow_up);
      final card = _key('geo-asset:1');
      final before = tester.getRect(card);
      final below = _key('routing-list-section');
      final top = tester.getTopLeft(below);
      backend.syncing = true;
      await tester.pumpWidget(_host(backend.api, refreshRevision: 1));
      await tester.pump();
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(tester.getRect(card), before);
      expect(tester.getTopLeft(below), top);
      backend.syncing = false;
      await tester.pumpWidget(_host(backend.api, refreshRevision: 2));
      await tester.pumpAndSettle();
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(tester.getRect(card), before);
      expect(tester.getTopLeft(below), top);
    });
  }

  testWidgets(
    'shows only local rule and geo metadata; refresh never fetches a source',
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
      expect(backend.subscriptionReads, 1);
      expect(backend.geoReads, 1);
      expect(find.text('1 / 2 可用'), findsOneWidget);
      await _tap(tester, _key('routing-geo-disclosure'));
      expect(find.text('GeoSite'), findsWidgets);
      expect(backend.geoReads, 1);
      await _tap(tester, _key('routing-geo-disclosure'));
      expect(find.text('同步中 30%'), findsOneWidget);
      expect(find.text('同步失败'), findsOneWidget);
      expect(find.text('Sample providers'), findsOneWidget);
      expect(find.text('规则订阅 #2'), findsOneWidget);
      expect(find.textContaining(privateFixture), findsNothing);
      expect(find.textContaining(rawError), findsNothing);

      backend.ruleSubscriptions.first['sync_status'] = 'updated';
      await _tap(tester, find.text('刷新'));
      expect(backend.subscriptionReads, 2);
      expect(find.text('已更新'), findsOneWidget);
      expect(find.text('同步中 30%'), findsNothing);

      backend.subscriptionError = const ApiException(rawError);
      await _tap(tester, find.text('刷新'));
      expect(backend.subscriptionReads, 3);
      expect(find.text('无法读取规则订阅，请刷新状态。'), findsOneWidget);
      expect(find.textContaining(rawError), findsNothing);
      expect(backend.writes, isEmpty);
    },
  );

  for (final (width, height, editorWidth, menu) in [
    (1440.0, 860.0, 1120.0, false),
    (637.0, 790.0, 605.0, true),
  ]) {
    testWidgets('rule modal geometry and keyboard focus at ${width.round()}', (
      tester,
    ) async {
      _setSize(tester, Size(width, height));
      final backend = _TestBackend([_rule(1, 'Synthetic rule')]);
      await tester.pumpWidget(_host(backend.api, dark: menu));
      await tester.pumpAndSettle();

      Future<void> open() async {
        if (menu) {
          final anchor = find.byTooltip('展开规则操作');
          final anchorRight = tester.getTopRight(anchor).dx;
          await _tap(tester, anchor);
          final item = find.widgetWithText(MenuItemButton, '自定义规则');
          expect(tester.getTopRight(item).dx, lessThan(anchorRight));
        }
        await _tap(tester, find.text('自定义规则'));
      }

      Future<void> press(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
      }

      final editor = _key('routing-rule-editor-panel');
      final field = _key('routing-rule-values');
      final preview = _key('routing-draft-preview');
      await open();
      expect(tester.getSize(editor).width, closeTo(editorWidth, 0.1));
      final name = tester.widget<EditableText>(
        find.descendant(
          of: _key('routing-rule-name'),
          matching: find.byType(EditableText),
        ),
      );
      expect(name.focusNode.hasFocus, isFalse);
      await press(LogicalKeyboardKey.tab);
      expect(name.focusNode.hasFocus, isFalse);
      await press(LogicalKeyboardKey.tab);
      expect(name.focusNode.hasFocus, isTrue);
      expect(tester.getSize(field).height, 210);
      if (menu) {
        expect(
          tester.getTopLeft(preview).dy,
          greaterThan(tester.getBottomLeft(field).dy),
        );
      } else {
        expect(
          tester.getTopLeft(preview).dx,
          greaterThan(tester.getTopRight(field).dx),
        );
      }

      await press(LogicalKeyboardKey.escape);
      expect(editor, findsNothing);
      await press(LogicalKeyboardKey.enter);
      if (menu) {
        expect(find.text('自定义规则'), findsOneWidget);
        await _tap(tester, find.text('自定义规则'));
      }
      expect(editor, findsOneWidget);
      await press(LogicalKeyboardKey.escape);
      expect(backend.writes, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }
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
  bool syncing = false;
  bool geoError = false;
  String? category;
  int reads = 0, subscriptionReads = 0, geoReads = 0;

  Future<Object?> _request(
    String method,
    List<String> path, {
    Map<String, String>? query,
    Map<String, Object?>? body,
  }) async {
    expect(path.first, 'rules');
    if (method == 'POST' && path.join('/') == 'rules/geo/2/sync') {
      expect(query, {'tag': 'geosite-example'});
      category = 'ready';
      return {'success': true};
    }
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
    if (method == 'GET' && path.length == 2 && path.last == 'geo') {
      geoReads++;
      if (geoError) throw StateError('fixture failure');
      return [
        for (final (id, name, type, available) in [
          (1, 'GeoIP', 'geoip', true),
          (2, 'GeoSite', 'geosite', false),
        ])
          {
            'id': id,
            'name': name,
            'type': type,
            'available': available,
            'sync_status': syncing && id == 1 ? 'syncing' : 'idle',
            if (id == 2 && category != null && rules.first['enabled'] == true)
              'rule_sets': [
                {
                  'tag': 'geosite-example',
                  'rule_ids': [1],
                  'references': 1,
                  'status': category,
                  'progress': 37,
                  'error': category == 'failed' ? 'timeout' : '',
                },
              ],
          },
      ];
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
  bool dark = false,
  double textScale = 1,
  AckwrapDensity density = AckwrapDensity.compact,
}) => MaterialApp(
  theme: ackwrapTheme(Brightness.light, density: density),
  darkTheme: ackwrapTheme(Brightness.dark, density: density),
  themeMode: dark ? ThemeMode.dark : ThemeMode.light,
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context)
        .copyWith(textScaler: TextScaler.linear(textScale)),
    child: AckwrapToastHost(child: child!),
  ),
  home: Scaffold(
    body: RoutingPage(api: api, refreshRevision: refreshRevision),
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
  await tapMenuChoice(tester, choice);
  await tester.pumpAndSettle();
}
