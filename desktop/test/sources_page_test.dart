import 'dart:async';

import 'package:ackwrap_desktop/l10n/desktop_language.dart';
import 'package:ackwrap_desktop/library_options_api.dart';
import 'package:ackwrap_desktop/management_api.dart';
import 'package:ackwrap_desktop/ui/source_nodes.dart';
import 'package:ackwrap_desktop/ui/sources_page.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/select_interaction.dart';

const _remote = DesktopSubscription(id: 1, name: 'Fixture subscription');
const _manual = DesktopSubscription(
  id: 2,
  name: '手动导入',
  isManual: true,
  nodeCount: 1,
);
const _fakeUrl = 'http://127.0.0.1:18084/path?token=fixture-only';
const _fakeContent = 'socks://127.0.0.1:1080\nsocks://127.0.0.1:1081';
const _fakeNodeHost = '127.0.0.23';
const _fakeNodeAddress = '$_fakeNodeHost:1080';
const _probe = '节点测速（由本机后端执行）';

void main() {
  testWidgets('subscription read distinguishes loading, failure, and empty', (
    tester,
  ) async {
    final firstRead = Completer<List<DesktopSubscription>>();
    final api = _LibraryFake()..readSubscriptions = () => firstRead.future;

    await tester.pumpWidget(_workspace(api));
    expect(find.text('正在读取订阅…'), findsOneWidget);
    expect(find.text('暂无订阅'), findsNothing);
    expect(api.nodeReads, isEmpty);

    firstRead.completeError(StateError(_fakeUrl));
    await tester.pumpAndSettle();
    expect(find.text('无法读取订阅。'), findsOneWidget);
    expect(find.textContaining(_fakeUrl), findsNothing);
    expect(find.text('暂无订阅'), findsNothing);

    api.readSubscriptions = null;
    await _tap(tester, find.text('重试'));
    expect(find.text('暂无订阅'), findsOneWidget);
  });

  testWidgets(
    'subscription table matches the WebUI geometry and disabled row actions',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1440, 800);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final api = _LibraryFake()
        ..subscriptions = [
          _remote,
          const DesktopSubscription(
            id: 3,
            name: 'Syncing subscription',
            syncStatus: 'syncing',
            syncProgress: 35,
          ),
        ];
      await tester.pumpWidget(_workspace(api, dark: true));
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byTooltip('添加订阅')), const Size(43, 32));
      final syncAll = find.widgetWithText(OutlinedButton, '同步所有订阅');
      expect(tester.getSize(syncAll), const Size(125, 32));
      expect(tester.widget<OutlinedButton>(syncAll).onPressed, isNull);
      final row = find.byKey(const ValueKey('subscription-3'));
      for (final label in ['编辑订阅', '同步订阅', '删除订阅']) {
        final action = find.descendant(
          of: row,
          matching: find.byWidgetPredicate(
            (w) => w is IconButton && w.tooltip == label,
          ),
        );
        expect(tester.getSize(action), const Size(36, 32));
        expect(tester.widget<IconButton>(action).onPressed, isNull);
      }
      final table = find.byType(AckwrapTable);
      expect(tester.widget<AckwrapTable>(table).columns, hasLength(9));
      final header = find
          .ancestor(of: find.text('节点数'), matching: find.byType(Row))
          .first;
      expect(tester.getSize(header).height + 20, closeTo(36, 1));

      tester.view.physicalSize = const Size(1055, 683);
      await tester.pumpAndSettle();
      final horizontal = find.descendant(
        of: table,
        matching: find.byWidgetPredicate(
          (w) =>
              w is SingleChildScrollView &&
              w.scrollDirection == Axis.horizontal,
        ),
      );
      final scroll = tester.widget<SingleChildScrollView>(horizontal);
      expect((scroll.child! as SizedBox).width, 1100);
      expect(scroll.controller!.position.maxScrollExtent, greaterThan(0));
      await tester.ensureVisible(find.byTooltip('编辑订阅').first);
      expect(scroll.controller!.offset, greaterThan(0));

      tester.view.physicalSize = const Size(637, 600);
      await tester.pumpAndSettle();
      expect(horizontal, findsNothing);
      expect(find.byType(AckwrapMobileTable), findsOneWidget);
      expect(find.byType(AckwrapTableCard), findsNothing);
      expect(find.text('节点数'), findsOneWidget);
      await _tap(tester, find.byIcon(Icons.keyboard_arrow_down_rounded).first);
      expect(find.text('订阅链接'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'add subscription focuses close, skips disabled fields and restores the opener',
    (tester) async {
      final api = _LibraryFake();
      final options = LibraryOptionsApi((_, path, {query, body}) async => []);
      await tester.pumpWidget(_workspace(api, optionsApi: options));
      await tester.pumpAndSettle();
      final add = find.byWidgetPredicate(
        (w) => w is IconButton && w.tooltip == '添加订阅',
      );
      final opener = tester.widget<IconButton>(add).focusNode!;
      await _tap(tester, add);
      expect(
        Focus.of(tester.element(find.byIcon(Icons.close_rounded))).hasFocus,
        isTrue,
      );

      Future<void> tab() async {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
      }

      FocusNode field(String id) =>
          _editable(tester, find.byKey(ValueKey('subscription-$id'))).focusNode;
      await tab();
      expect(field('name').hasFocus, isTrue);
      await tab();
      expect(field('url').hasFocus, isTrue);
      await tab(); // user agent
      await tab(); // schedule
      await tab(); // skip disabled time and weekday
      expect(field('sync-timeout').hasFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(AckwrapDialog), findsNothing);
      expect(opener.hasFocus, isTrue);
      expect(api.saves, isEmpty);
    },
  );

  testWidgets(
    'save hides links, keeps the original on rename and confirms delete',
    (tester) async {
      final api = _LibraryFake()..subscriptions = [_remote, _manual];
      await tester.pumpWidget(_workspace(api));
      await tester.pumpAndSettle();

      final manual = find.byKey(const ValueKey('subscription-2'));
      expect(manual, findsOneWidget);
      expect(find.text('本地节点源'), findsOneWidget);
      expect(find.byTooltip('1 个订阅来源 · 1 个手动节点'), findsOneWidget);

      final urlField = find.byKey(const ValueKey('subscription-url'));
      final nameField = find.byKey(const ValueKey('subscription-name'));
      await _tap(tester, find.byTooltip('编辑订阅'));
      final url = tester.widget<EditableText>(
        find.descendant(of: urlField, matching: find.byType(EditableText)),
      );
      expect(url.obscureText, isTrue);
      expect(url.controller.text, isEmpty);
      await tester.enterText(nameField, ' Renamed ');
      await _tap(tester, find.text('保存'));
      expect(api.saves, [(id: 1, name: 'Renamed', url: null)]);
      expect(find.text('Renamed'), findsOneWidget);

      await _tap(tester, find.byTooltip('编辑订阅'));
      await tester.enterText(urlField, _fakeUrl);
      await _tap(tester, find.text('保存'));
      expect(api.saves.last, (id: 1, name: 'Renamed', url: _fakeUrl));
      expect(find.textContaining(_fakeUrl), findsNothing);

      await _tap(tester, find.byTooltip('添加订阅'));
      await tester.enterText(nameField, 'Another subscription');
      await _tap(tester, find.text('保存'));
      expect(find.text('请输入订阅链接。'), findsOneWidget);
      expect(api.saves, hasLength(2));
      await tester.enterText(urlField, _fakeUrl);
      await _tap(tester, find.text('保存'));
      expect(api.saves.last, (
        id: null,
        name: 'Another subscription',
        url: _fakeUrl,
      ));
      expect(api.syncs, isEmpty);

      final delete = find.descendant(
        of: find.byKey(const ValueKey('subscription-1')),
        matching: find.byTooltip('删除订阅'),
      );
      await _tap(tester, delete);
      expect(api.deletes, isEmpty);
      await _tap(tester, find.text('取消'));
      expect(api.deletes, isEmpty);
      await _tap(tester, delete);
      await _tap(tester, find.text('确认删除'));
      expect(api.deletes, [1]);
      expect(find.text('Renamed'), findsNothing);
      expect(manual, findsOneWidget);
      expect(find.byTooltip('1 个订阅来源 · 1 个手动节点'), findsOneWidget);
    },
  );

  testWidgets('subscription form reads and saves real scheduling options', (
    tester,
  ) async {
    final api = _LibraryFake();
    Map<String, Object?> subscription = {
      'id': 1,
      'name': 'Fixture subscription',
      'url': _fakeUrl,
      'user_agent': 'Fixture custom client/1.0',
      'sync_mode': 'weekly',
      'sync_time': '03:04:05',
      'sync_weekday': 3,
      'sync_timeout_seconds': 90,
      'sync_interval_minutes': 25,
      'sync_status': 'updated',
      'sync_progress': 100,
      'node_count': 3,
      'last_sync_at': 0,
      'traffic_used_bytes': 1073741824,
      'traffic_total_bytes': 2147483648,
      'expire_at': 1790000000000,
    };
    final writes = <Map<String, Object?>>[];
    final nodeQueries = <Map<String, String>?>[];
    final optionsApi = LibraryOptionsApi((method, path, {query, body}) async {
      if (method == 'GET' && path.join('/') == 'subscriptions') {
        return [subscription];
      }
      if (method == 'GET' && path.join('/') == 'subscriptions/user-agents') {
        return [
          {'value': 'fixture-client/2.0', 'label': 'Fixture preset'},
        ];
      }
      if (method == 'PUT' && path.join('/') == 'subscriptions/1') {
        writes.add(body!);
        return subscription = {...subscription, ...body};
      }
      if (method == 'GET' && path.join('/') == 'settings/node-filters') {
        return [];
      }
      if (method == 'GET' && path.join('/') == 'nodes/facets') {
        return {
          'total': 3,
          'types': [],
          'subscriptions': [
            {'value': '1', 'label': 'Fixture subscription', 'count': 3},
          ],
        };
      }
      if (method == 'GET' && path.join('/') == 'nodes') {
        nodeQueries.add(query);
        return {'items': [], 'total': 0};
      }
      throw StateError('Unexpected fixture request');
    });
    await tester.pumpWidget(_workspace(api, optionsApi: optionsApi));
    await tester.pumpAndSettle();
    expect(find.text('每周周三 03:04:05'), findsOneWidget);
    expect(find.text('1.0 GB / 2.0 GB'), findsOneWidget);

    final url = find.byKey(const ValueKey('subscription-url'));
    final agent = find.byKey(const ValueKey('subscription-custom-agent'));
    final time = find.byKey(const ValueKey('subscription-sync-time'));
    final timeout = find.byKey(const ValueKey('subscription-sync-timeout'));
    await _tap(tester, find.byTooltip('编辑订阅'));
    expect(_editable(tester, url).controller.text, isEmpty);
    expect(_editable(tester, url).obscureText, isTrue);
    expect(
      _editable(tester, agent).controller.text,
      'Fixture custom client/1.0',
    );
    expect(_editable(tester, agent).obscureText, isTrue);
    expect(_editable(tester, time).controller.text, '03:04:05');
    expect(_editable(tester, timeout).controller.text, '90');

    await _choose(
      tester,
      'subscription-user-agent',
      'Fixture preset - fixture-client/2.0',
    );
    await _choose(tester, 'subscription-sync-mode', '每月');
    await _choose(tester, 'subscription-sync-day', '3 号');
    await tester.enterText(time, '24:10:00');
    await tester.enterText(timeout, '301');
    await _tap(tester, find.text('保存'));
    expect(writes, isEmpty);
    expect(find.text('请输入有效的 24 小时时间，例如 03:30:00。'), findsOneWidget);
    expect(find.text('同步超时须介于 5 和 300 秒之间。'), findsOneWidget);

    await tester.enterText(time, '18:09:07');
    await tester.enterText(timeout, '115');
    await _tap(tester, find.text('保存'));
    expect(writes.single, {
      'url': _fakeUrl,
      'name': 'Fixture subscription',
      'user_agent': 'fixture-client/2.0',
      'sync_mode': 'monthly',
      'sync_time': '18:09:07',
      'sync_weekday': 3,
      'sync_timeout_seconds': 115,
      'sync_interval_minutes': 25,
      'expire_at': 1790000000000,
    });
    expect(api.saves, isEmpty);
    expect(api.syncs, isEmpty);
    expect(find.text('每月3号 18:09:07'), findsOneWidget);
    expect(find.textContaining(_fakeUrl), findsNothing);
    await _tap(tester, find.byTooltip('查看此订阅的节点'));
    expect(nodeQueries.single, containsPair('subscription_id', '1'));
    expect(find.byKey(const ValueKey('node-search')), findsOneWidget);
  });

  testWidgets('sync stays single across panes and reflects backend progress', (
    tester,
  ) async {
    final pending = Completer<void>();
    final api = _LibraryFake()
      ..subscriptions = [_remote, _manual]
      ..syncGate = pending.future;
    await tester.pumpWidget(_workspace(api));
    await tester.pumpAndSettle();

    await _tap(tester, find.byTooltip('同步订阅'));
    expect(api.syncs, [1]);
    await _tap(tester, find.widgetWithText(TextButton, '节点'));
    await _tap(tester, find.widgetWithText(TextButton, '订阅'));
    final syncButton = find.byWidgetPredicate(
      (widget) => widget is IconButton && widget.tooltip == '同步订阅',
    );
    expect(tester.widget<IconButton>(syncButton).onPressed, isNull);
    expect(
      tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '同步所有订阅'))
          .onPressed,
      isNull,
    );
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.text('已提交'), findsOneWidget);
    expect(find.text('已更新'), findsNothing);

    api.subscriptions = [
      const DesktopSubscription(
        id: 1,
        name: 'Fixture subscription',
        syncStatus: 'syncing',
        syncProgress: 35,
      ),
      _manual,
    ];
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.text('同步中 35%'), findsOneWidget);

    api.subscriptions = [
      DesktopSubscription(
        id: 1,
        name: 'Fixture subscription',
        syncStatus: 'updated',
        nodeCount: 15,
        lastSync: DateTime.utc(2026, 4, 5),
      ),
      _manual,
    ];
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.text('已更新'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('subscription-1')),
        matching: find.text('15'),
      ),
      findsOneWidget,
    );
    await _tap(tester, find.text('同步所有订阅'));
    expect(api.syncs, [1, null]);

    await tester.pumpWidget(const SizedBox.shrink());
    final reads = api.subscriptionReads;
    await tester.pump(const Duration(seconds: 12));
    expect(api.subscriptionReads, reads);
  });

  testWidgets(
    'search discards obsolete reads and pagination adapts to totals',
    (tester) async {
      final api = _LibraryFake()
        ..nodes = [
          _node('fixture-a', 'Fixture A'),
          _node('fixture-a', _fakeNodeAddress),
          for (var i = 2; i < 52; i++) _node('fixture-$i', 'Fixture $i'),
        ];
      await tester.pumpWidget(_workspace(api));
      await tester.pumpAndSettle();
      await _tap(tester, find.text('节点'));
      expect(api.nodeReads.single, (keyword: '', offset: 0, limit: 50));
      expect(find.text('vless'), findsWidgets);
      expect(find.text('Fixture source'), findsWidgets);
      expect(find.text('未命名节点'), findsOneWidget);
      expect(find.textContaining(_fakeNodeAddress), findsNothing);

      await _tap(tester, _byTooltip('下一页'));
      expect(api.nodeReads.last.offset, 50);
      expect(find.text('第 2 / 2 页'), findsOneWidget);
      expect(find.text('Fixture 51'), findsOneWidget);

      api.nodes = api.nodes.take(2).toList();
      await _tap(tester, find.byTooltip('刷新节点'));
      expect(api.nodeReads.skip(2).map((read) => read.offset), [50, 0]);
      expect(find.text('第 1 / 1 页'), findsOneWidget);

      final delayed = Completer<DesktopNodePage>();
      api.readNodes = (query) {
        if (query == 'old query') return delayed.future;
        return Future.value(const DesktopNodePage(items: [], total: 0));
      };
      final search = find.byKey(const ValueKey('node-search'));
      await tester.enterText(search, ' old query ');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();
      expect(find.text('正在读取节点…'), findsOneWidget);
      await tester.enterText(search, 'new query');
      await tester.pump(const Duration(milliseconds: 250));
      delayed.complete(
        DesktopNodePage(items: [_node('stale', 'Stale row')], total: 1),
      );
      await tester.pumpAndSettle();
      expect(api.nodeReads.last, (keyword: 'new query', offset: 0, limit: 50));
      expect(find.text('未找到匹配的节点。'), findsOneWidget);
      expect(find.text('Stale row'), findsNothing);

      final previousNodeReads = api.nodeReads.length;
      final previousSubscriptionReads = api.subscriptionReads;
      await tester.pumpWidget(_workspace(api, refreshRevision: 1));
      await tester.pumpAndSettle();
      expect(api.nodeReads, hasLength(previousNodeReads + 1));
      expect(api.subscriptionReads, previousSubscriptionReads);
      expect(api.nodeReads.last.keyword, 'new query');
    },
  );

  testWidgets('node filters use global facets with server pagination', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(350, 470);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final api = _LibraryFake();
    final queries = <Map<String, String>>[];
    var facetReads = 0;
    final optionsApi = LibraryOptionsApi((method, path, {query, body}) async {
      if (method == 'GET' && path.join('/') == 'nodes/facets') {
        facetReads++;
        expect(query, isNull);
        if (facetReads == 1) throw StateError(_fakeUrl);
        return {
          'total': 92,
          'types': [
            {'value': 'vless', 'label': 'vless', 'count': 60},
            {'value': 'socks', 'label': 'socks', 'count': 32},
          ],
          'subscriptions': [
            {'value': '8', 'label': 'Fixture group', 'count': 80},
            {'value': '9', 'label': _fakeUrl, 'count': 12},
          ],
        };
      }
      if (method == 'GET' && path.join('/') == 'nodes') {
        final filters = query!;
        queries.add(filters);
        final filtered = filters.containsKey('status');
        final empty = filters['status'] == 'unavailable';
        return {
          'total': empty ? 0 : (filtered ? 1 : 64),
          'items': [
            if (!empty)
              {
                'uid': 'fixture-node',
                'name': 'Fixture node',
                'type': 'vless',
                'subscription_name': 'Fixture group',
                'server': _fakeUrl,
                'enabled': false,
                'preferred': true,
                'latency_ms': filtered ? 23 : 0,
                'status': filtered ? 'available' : 'unknown',
              },
          ],
        };
      }
      throw StateError('Unexpected fixture request');
    });
    await tester.pumpWidget(
      _workspace(api, optionsApi: optionsApi, showNodesFirst: true, dark: true),
    );
    await tester.pumpAndSettle();
    expect(find.text('Fixture node'), findsOneWidget);
    expect(find.text('无法读取最新筛选统计。'), findsOneWidget);
    expect(find.textContaining(_fakeUrl), findsNothing);
    await _tap(tester, find.text('重试统计'));
    expect(find.text('无法读取最新筛选统计。'), findsNothing);
    expect(find.text('全部 (92)'), findsNWidgets(2));
    expect(find.text('全部订阅'), findsOneWidget);
    expect(find.text('全部协议'), findsOneWidget);
    expect(find.text('本地订阅导入'), findsNothing);

    await _tap(tester, _byTooltip('下一页'));
    expect(queries.last['offset'], '50');
    await _choose(tester, 'node-filter-subscription', 'Fixture group');
    expect(queries.last, {
      'subscription_id': '8',
      'offset': '0',
      'limit': '50',
    });
    await _choose(tester, 'node-filter-protocol', 'vless');
    await _choose(tester, 'node-filter-status', '可用');
    await _choose(tester, 'node-filter-enabled', '已禁用');
    await _choose(tester, 'node-filter-preferred', '首选');
    expect(queries.last, {
      'subscription_id': '8',
      'type': 'vless',
      'status': 'available',
      'enabled': 'false',
      'preferred': 'true',
      'offset': '0',
      'limit': '50',
    });
    expect(find.text('第 1 / 1 页'), findsOneWidget);
    expect(find.text('节点列表 (1)'), findsOneWidget);
    expect(find.text('全部 (92)'), findsNWidgets(2));
    expect(find.text('23 ms'), findsOneWidget);
    expect(find.textContaining(_fakeUrl), findsNothing);
    expect(facetReads, 2);
    expect(api.nodeReads, isEmpty);

    await _choose(tester, 'node-page-size', '25');
    expect(queries.last['offset'], '0');
    expect(queries.last['limit'], '25');
    expect(queries.last['subscription_id'], '8');

    await _choose(tester, 'node-filter-status', '不可用');
    expect(find.text('未找到匹配的节点。'), findsOneWidget);
    expect(find.text('全部 (92)'), findsNWidgets(2));
  });

  testWidgets('desktop node flags follow names across table and narrow rows', (
    tester,
  ) async {
    _setNodeViewport(tester, const Size(1780, 900));
    const names = [
      'hk-hy2',
      'TW-AnyTLS',
      '美国-测试',
      '自建-日本',
      '🇸🇬 SG',
      'hk-hy2',
    ];
    final requests = <Object?>[];
    final options = LibraryOptionsApi((method, path, {query, body}) async {
      switch ((method, path.join('/'))) {
        case ('GET', 'nodes/facets'):
          return {'total': names.length, 'types': [], 'subscriptions': []};
        case ('GET', 'nodes'):
          return {
            'total': names.length,
            'items': [
              for (final (index, name) in names.indexed)
                {
                  'id': index + 1,
                  'uid': '${index + 1}'.padLeft(16, '0'),
                  'name': name,
                  'type': 'vless',
                  'subscription_name': '手动导入',
                  'latency_ms': 0,
                  'enabled': true,
                  'preferred': false,
                  'status': 'unknown',
                },
            ],
          };
        case ('POST', 'nodes/flags'):
          requests.add(body);
          return {
            'items': [
              {'key': '3', 'flag': '🇯🇵'},
              {'key': '2', 'flag': '🇺🇸'},
              {'key': '1', 'flag': '🇹🇼'},
              {'key': '0', 'flag': '🇭🇰'},
            ],
          };
        default:
          throw StateError('Unexpected fixture request');
      }
    });
    await tester.pumpWidget(_nodeParityHost(options));
    for (final width in [1780.0, 420.0]) {
      tester.view.physicalSize = Size(width, 900);
      await tester.pumpAndSettle();
      expect(find.text('hk-hy2'), findsNWidgets(2));
      expect(
        tester
            .widgetList<AckwrapCountryFlag>(find.byType(AckwrapCountryFlag))
            .map((flag) => flag.countryCode),
        ['HK', 'TW', 'US', 'JP', 'SG', 'HK'],
      );
      expect(find.bySemanticsLabel('选择 TW-AnyTLS'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
    expect(requests, [
      {
        'items': [
          for (final (i, name) in names.take(4).indexed)
            {'key': '$i', 'name': name},
        ],
      },
    ]);
  });

  testWidgets('English node actions fit the pinned column', (tester) async {
    initializeDesktopLanguage(const [Locale('en')]);
    addTearDown(() => initializeDesktopLanguage(const [Locale('zh')]));
    _setNodeViewport(tester, const Size(1280, 900));
    await tester.pumpWidget(
      _nodeParityHost(
        _nodeParityApi((_, _, _) => throw StateError('Unexpected write')),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Node List (63)'), findsOneWidget);
    expect(find.text('All subscriptions'), findsWidgets);
    final table = tester.widget<AckwrapTable>(find.byType(AckwrapTable));
    expect(
      table.columns.map((column) => column.$1),
      containsAll([
        'Protocol',
        'Subscription',
        'Latency',
        'Enabled',
        'Updated',
      ]),
    );
    expect(table.minimumWidth, table.columns.fold<int>(0, (s, c) => s + c.$2));
    final buttons = [
      for (final label in ['Traceroute', 'Exit IP', 'Details', 'Delete'])
        find.widgetWithText(OutlinedButton, label).first,
    ];
    for (final button in buttons) {
      expect(button.hitTestable(), findsOneWidget);
      expect(tester.getTopLeft(button).dy, tester.getTopLeft(buttons.first).dy);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'ten node columns keep actions visible during horizontal scrolling',
    (tester) async {
      _setNodeViewport(tester, const Size(1440, 860));
      final requests = <String>[];
      await tester.pumpWidget(
        _nodeParityHost(
          _nodeParityApi((method, path, body) {
            if (method == 'GET' && path.last == 'geoip-providers') {
              return {'items': []};
            }
            requests.add('$method ${path.join('/')}');
            throw StateError('Unexpected fixture write');
          }),
        ),
      );
      await tester.pumpAndSettle();

      final table = find.byType(AckwrapTable);
      final tableWidget = tester.widget<AckwrapTable>(table);
      expect(tableWidget.columns, hasLength(10));
      expect(tableWidget.minimumWidth, 1344);
      for (final label in ['UID', '首选', '普通']) {
        expect(
          find.descendant(of: table, matching: find.text(label)),
          findsNothing,
        );
      }
      expect(find.text(_fakeNodeAddress), findsOneWidget);
      expect(find.text('[2001:db8::1]:1080'), findsOneWidget);
      expect(
        tester.getRect(find.byKey(const ValueKey('node-list-card'))).topLeft,
        const Offset(252, 138),
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('node-facets'))).height,
        closeTo(142, 2),
      );
      final search = find.byKey(const ValueKey('node-search'));
      final subscription = find.byKey(
        const ValueKey('node-filter-subscription'),
      );
      expect(tester.getSize(search).width, closeTo(364.66, 1));
      expect(tester.getSize(search).height, 34);
      expect(tester.getTopLeft(subscription).dy, tester.getTopLeft(search).dy);
      expect(tester.getSize(find.byTooltip('展开节点操作')), const Size(32, 32));
      for (final label in ['启用状态', '首选状态']) {
        final text = tester.renderObject<RenderParagraph>(find.text(label));
        expect(
          text.didExceedMaxLines,
          isFalse,
          reason:
              '$label needs ${text.getMaxIntrinsicWidth(double.infinity)}'
              ' and has ${text.size.width}',
        );
      }

      final horizontal = find.descendant(
        of: table,
        matching: find.byWidgetPredicate(
          (w) =>
              w is SingleChildScrollView &&
              w.scrollDirection == Axis.horizontal,
        ),
      );
      final controller = tester
          .widget<SingleChildScrollView>(horizontal)
          .controller!;
      final detail = find.widgetWithText(OutlinedButton, '详情').first;
      final detailsOrigin = tester.getTopLeft(detail);
      final nodeName = find.text('演示直连节点');
      final nameOrigin = tester.getTopLeft(nodeName);
      expect(detail.hitTestable(), findsOneWidget);
      expect(tester.getSize(detail), const Size(59, 28));
      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(detail), detailsOrigin);
      expect(tester.getTopLeft(nodeName).dx, lessThan(nameOrigin.dx));
      expect(detail.hitTestable(), findsOneWidget);

      await tester.tap(detail);
      await tester.pumpAndSettle();
      final dialog = find.byKey(const ValueKey('node-detail-dialog'));
      expect(tester.getSize(dialog).width, 760);
      expect(tester.getSize(dialog).height, closeTo(310, 5));
      expect(find.text('地址：$_fakeNodeAddress'), findsOneWidget);
      expect(find.text('UID：0000000000000001'), findsOneWidget);
      expect(find.textContaining('top-secret-fixture'), findsNothing);
      final close = find.byIcon(Icons.close_rounded);
      expect(Focus.of(tester.element(close)).hasFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(
        Focus.of(tester.element(find.byIcon(Icons.star_border_rounded)))
            .hasFocus,
        isTrue,
      ); // disabled share is skipped
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(dialog, findsNothing);
      expect(tester.widget<OutlinedButton>(detail).focusNode!.hasFocus, isTrue);

      await tester.tap(find.widgetWithText(OutlinedButton, '路由追踪').first);
      await tester.pumpAndSettle();
      final trace = find.byKey(const ValueKey('node-trace-dialog'));
      expect(trace, findsOneWidget);
      expect(tester.getSize(trace).width, 1408);
      expect(
        tester
            .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '开始追踪'))
            .onPressed,
        isNull,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      tester.view.physicalSize = const Size(1055, 850);
      await tester.pumpAndSettle();
      expect(tester.getSize(search).width, closeTo(353, 1));
      expect(tester.getTopLeft(subscription).dy, tester.getTopLeft(search).dy);
      expect(
        tester
            .getTopLeft(find.byKey(const ValueKey('node-filter-protocol')))
            .dy,
        greaterThan(tester.getTopLeft(search).dy),
      );
      expect(detail.hitTestable(), findsOneWidget);

      tester.view.physicalSize = const Size(637, 790);
      await tester.pumpAndSettle();
      expect(horizontal, findsNothing);
      expect(find.byType(AckwrapTableCard), findsNothing);
      expect(
        tester.getTopLeft(find.byKey(const ValueKey('node-list-card'))),
        const Offset(16, 134),
      );
      expect(tester.getSize(search), const Size(548, 34));
      expect(
        tester.getTopLeft(subscription).dy - tester.getTopLeft(search).dy,
        closeTo(46, 1),
      );
      expect(find.bySemanticsLabel('选择当前页'), findsOneWidget);
      await _tap(tester, find.text('演示直连节点'));
      final exit = find.widgetWithText(OutlinedButton, '出口 IP').first;
      await _tap(tester, exit);
      expect(find.byKey(const ValueKey('node-exit-dialog')), findsOneWidget);
      expect(
        find.widgetWithText(OutlinedButton, '开始检测').hitTestable(),
        findsOneWidget,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(requests, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('node selection enables rename; Escape and cancel do not write', (
    tester,
  ) async {
    _setNodeViewport(tester, const Size(1055, 850));
    final commands = <(String, Map<String, Object?>?)>[];
    await tester.pumpWidget(
      _nodeParityHost(
        _nodeParityApi((method, path, body) {
          expect(method, 'POST');
          commands.add((path.last, body));
          return {'success': 1, 'failed': 0};
        }),
      ),
    );
    await tester.pumpAndSettle();
    final open = find.byTooltip('展开节点操作');
    await _tap(tester, open);
    PopupMenuItem<Object?> menuItem(String label) =>
        tester.widget<PopupMenuItem<Object?>>(
          find.ancestor(
            of: find.text(label),
            matching: find.byWidgetPredicate((w) => w is PopupMenuItem),
          ),
        );
    expect(menuItem('修改名称').enabled, isFalse);
    expect(menuItem('批量删除').enabled, isFalse);
    expect(menuItem('同步外部订阅').enabled, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('修改名称'), findsNothing);
    await _tap(tester, find.bySemanticsLabel('选择 演示直连节点'));
    await _tap(tester, open);
    expect(menuItem('修改名称').enabled, isTrue);
    expect(menuItem('批量分享').enabled, isFalse);
    await _tap(tester, find.text('修改名称'));
    expect(
      Focus.of(tester.element(find.byIcon(Icons.close_rounded))).hasFocus,
      isTrue,
    );
    expect(
      tester.getSize(find.byKey(const ValueKey('node-rename-dialog'))),
      const Size(520, 244),
    );
    final input = find.byKey(const ValueKey('node-rename-text'));
    await _tap(tester, find.text('保存'));
    expect(find.text('请输入修改内容。'), findsOneWidget);
    await tester.enterText(input, '测试 ');
    await _tap(tester, find.text('保存'));
    expect(commands.single.$1, 'batch-rename');
    expect(commands.single.$2, {
      'uids': ['0000000000000001'],
      'mode': 'prefix',
      'prefix': '测试 ',
    });

    await _tap(tester, open);
    await _tap(tester, find.text('批量删除'));
    await _tap(tester, find.text('取消'));
    expect(commands, hasLength(1));
    await _tap(tester, open);
    await _tap(tester, find.text('批量删除'));
    await _tap(tester, find.widgetWithText(FilledButton, '删除'));
    expect(commands.last.$1, 'batch-delete');
    expect(commands.last.$2, {
      'uids': ['0000000000000001'],
    });
    expect(tester.takeException(), isNull);
  });

  for (final width in [1440.0, 420.0]) {
    testWidgets('row delete targets only the clicked ID at $width', (
      tester,
    ) async {
      _setNodeViewport(tester, Size(width, 900));
      final writes = <Map<String, Object?>?>[];
      await tester.pumpWidget(
        _nodeParityHost(
          _nodeParityApi((method, path, body) {
            expect(path.last, 'batch-delete');
            writes.add(body);
            return {'success': 1, 'failed': 0};
          }, duplicateUid: true),
        ),
      );
      await tester.pumpAndSettle();
      await _tap(tester, find.bySemanticsLabel('选择 演示直连节点'));
      if (width < 640) await _tap(tester, find.text('演示备用节点'));
      final remove = find.widgetWithText(OutlinedButton, '删除').last;
      await _tap(tester, remove);
      expect(find.text('确定删除「演示备用节点」？'), findsOneWidget);
      await _tap(tester, find.widgetWithText(OutlinedButton, '取消'));
      expect(writes, isEmpty);
      await _tap(tester, remove);
      await _tap(tester, find.widgetWithText(FilledButton, '删除'));
      expect(writes.single, {
        'ids': [2],
      });
    });
  }

  testWidgets('deleting a duplicate UID submits only the checked row', (
    tester,
  ) async {
    _setNodeViewport(tester, const Size(1055, 850));
    final writes = <Map<String, Object?>?>[];
    await tester.pumpWidget(
      _nodeParityHost(
        _nodeParityApi((method, path, body) {
          expect(path.last, 'batch-delete');
          writes.add(body);
          return {'success': 1, 'failed': 0};
        }, duplicateUid: true),
      ),
    );
    await tester.pumpAndSettle();
    await _tap(tester, find.bySemanticsLabel('选择 演示备用节点'));
    await _tap(tester, find.byTooltip('展开节点操作'));
    await _tap(tester, find.text('批量删除'));
    await _tap(tester, find.widgetWithText(FilledButton, '删除'));
    expect(writes.single, {
      'ids': [2],
    });
  });

  testWidgets('replacing the library stops unsent batch writes', (
    tester,
  ) async {
    _setNodeViewport(tester, const Size(1920, 1014));
    final inFlight = Completer<void>();
    final previous = _LibraryFake()..enableGate = inFlight.future;
    final next = _LibraryFake();
    final options = _nodeParityApi(
      (_, _, _) => throw StateError('Unexpected fixture write'),
    );
    await tester.pumpWidget(_nodeParityHost(options, api: previous));
    await tester.pumpAndSettle();
    expect(find.byTooltip('展开节点操作'), findsNothing);
    await _tap(tester, find.bySemanticsLabel('选择当前页'));
    await _tap(tester, find.widgetWithText(OutlinedButton, '批量禁用'));
    expect(previous.enabled, [('0000000000000001', false)]);

    await tester.pumpWidget(_nodeParityHost(options, api: next));
    await tester.pumpAndSettle();
    inFlight.complete();
    await tester.pumpAndSettle();

    expect(previous.enabled, hasLength(1));
    expect(next.enabled, isEmpty);
    expect(find.textContaining('批量禁用：'), findsNothing);
    expect(
      tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '批量禁用'))
          .onPressed,
      isNull,
    );
  });

  testWidgets(
    'node changes are serialized; TCP probes only on explicit click',
    (tester) async {
      final enabled = Completer<void>();
      final api = _LibraryFake()
        ..nodes = [_node('fixture-a', 'Fixture A')]
        ..enableGate = enabled.future;
      await tester.pumpWidget(_workspace(api));
      await tester.pumpAndSettle();
      await _tap(tester, find.text('节点'));
      expect(api.probes, isEmpty);
      expect(find.text('管理订阅解析后的节点，控制是否参与后续配置生成。'), findsOneWidget);
      await _tap(tester, find.byTooltip('停用节点'));
      expect(api.enabled, [('fixture-a', false)]);

      await _tap(tester, find.widgetWithText(TextButton, '订阅'));
      await _tap(tester, find.text('节点'));
      expect(
        tester
            .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '启用'))
            .onPressed,
        isNull,
      );
      expect(api.enabled, hasLength(1));
      enabled.complete();
      await tester.pumpAndSettle();
      expect(find.widgetWithText(OutlinedButton, '禁用'), findsOneWidget);
      await _tap(tester, find.widgetWithText(OutlinedButton, '详情'));
      await _tap(tester, find.byTooltip('设为首选'));
      expect(api.preferred, [('fixture-a', true)]);
      await _tap(tester, find.widgetWithText(OutlinedButton, '详情'));
      expect(find.byTooltip('取消首选'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(api.probes, isEmpty);

      await _tap(tester, find.byTooltip(_probe));
      expect(api.probes, ['fixture-a']);
      expect(find.text('23 ms'), findsOneWidget);
      expect(find.text('节点测速完成：1 / 1 个节点可达。'), findsOneWidget);
    },
  );

  for (final width in [1440.0, 420.0]) {
    testWidgets('local import parses, retries and reads back at $width', (
      tester,
    ) async {
      _setNodeViewport(tester, Size(width, 770));
      var clipboard = _fakeContent;
      _mockClipboard(tester, () => clipboard);
      final committing = Completer<NodeImportResult>();
      final api = _LibraryFake()
        ..preview = const NodeImportPreview(
          items: [
            (name: 'Fixture node', protocol: 'ss'),
            (name: _fakeNodeAddress, protocol: 'vless'),
          ],
        )
        ..importGate = committing.future
        ..importedTotal = 11;
      await tester.pumpWidget(_workspace(api, dark: true));
      await tester.pumpAndSettle();
      expect(find.text('暂无订阅'), findsOneWidget);
      await _tap(tester, find.text('本地订阅导入'));
      expect(find.text('粘贴后自动解析'), findsOneWidget);
      final panel = _importKey('panel');
      expect(tester.getSize(panel).width, width >= 768 ? 1120 : 388);
      final editor = tester.getRect(_importKey('content'));
      final preview = tester.getRect(_importKey('preview'));
      expect(
        width >= 768
            ? preview.left > editor.right
            : preview.top > editor.bottom,
        isTrue,
      );
      final input = _importKey('input');
      await _tap(tester, input);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(api.previews, isEmpty);
      expect(api.imports, isEmpty);
      expect(_editable(tester, input).controller.text, _fakeContent);
      expect(_editable(tester, input).readOnly, isFalse);
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pumpAndSettle();
      expect(api.previews, [_fakeContent]);
      expect(find.text('已识别 2 个节点'), findsOneWidget);
      expect(find.text('Fixture node'), findsOneWidget);
      expect(find.text('ss'), findsOneWidget);
      expect(find.textContaining(_fakeNodeAddress), findsNothing);
      expect(api.imports, isEmpty);

      expect(_editable(tester, input).controller.text, _fakeContent);
      await tester.enterText(input, 'edited draft');
      await tester.pump();
      expect(find.text('Fixture node'), findsNothing);
      await _tap(tester, _importKey('clear'));
      expect(_editable(tester, input).controller.text, isEmpty);
      expect(find.text('粘贴后自动解析'), findsOneWidget);
      expect(api.imports, isEmpty);
      clipboard = 'fixture replacement content';
      await _tap(tester, _importKey('paste'));
      expect(
        tester.widget<AckwrapActionButton>(_importKey('submit')).onPressed,
        isNull,
      );
      await _tap(tester, _importKey('preview-action'));
      expect(api.previews.last, clipboard);
      api.importError = StateError(_fakeUrl);
      await _tap(tester, _importKey('submit'));
      expect(find.textContaining('无法确认导入结果'), findsOneWidget);
      expect(find.textContaining(_fakeUrl), findsNothing);
      expect(find.text('Fixture node'), findsOneWidget);
      expect(_editable(tester, input).controller.text, clipboard);
      expect(_editable(tester, input).readOnly, isFalse);
      api.importError = null;
      await tester.tap(_importKey('submit'));
      // Repeated taps before the busy state paints must not duplicate writes.
      await tester.tap(_importKey('submit'));
      await tester.pump();
      expect(api.imports, [clipboard, clipboard]);
      final readsBefore = api.subscriptionReads;
      expect(find.text('本地节点源'), findsNothing);
      committing.complete((imported: 2, subscriptionId: 2, hasWarning: false));
      await tester.pumpAndSettle();
      expect(find.byType(AckwrapDialog), findsNothing);
      expect(api.subscriptionReads, readsBefore + 1);
      expect(find.text('已导入 2 个节点到手动节点库。'), findsOneWidget);
      final local = find.byKey(const ValueKey('subscription-2'));
      expect(
        find.descendant(of: local, matching: find.text('本地节点源')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: local, matching: find.text('本地导入')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: local, matching: find.text('11')),
        findsOneWidget,
      );
      expect(find.text('暂无订阅'), findsNothing);
      expect(api.syncs, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('an obsolete preview cannot restore a cleared draft', (
    tester,
  ) async {
    _mockClipboard(tester, () => _fakeContent);
    final delayed = Completer<NodeImportPreview>();
    final api = _LibraryFake()..previewGate = delayed.future;
    await tester.pumpWidget(_workspace(api));
    await tester.pumpAndSettle();
    await _tap(tester, find.text('本地订阅导入'));
    await _tap(tester, _importKey('paste'));
    await _tap(tester, _importKey('preview-action'));
    expect(api.previews, [_fakeContent]);
    await _tap(tester, _importKey('clear'));
    delayed.complete(api.preview);
    await tester.pumpAndSettle();
    expect(find.text('粘贴后自动解析'), findsOneWidget);
    expect(find.text('Fixture node'), findsNothing);
    await _tap(tester, _importKey('close'));
    expect(api.imports, isEmpty);
  });

  testWidgets('local row filters nodes and only clears after confirmation', (
    tester,
  ) async {
    final api = _LibraryFake()..subscriptions = [_manual];
    final queries = <Map<String, String>?>[];
    final options = LibraryOptionsApi((method, path, {query, body}) async {
      switch (path.join('/')) {
        case 'subscriptions':
          return [
            for (final source in api.subscriptions)
              {
                'id': source.id,
                'name': source.name,
                'url': 'manual://local',
                'user_agent': 'manual',
                'sync_mode': 'manual',
                'sync_time': '',
                'sync_weekday': 0,
                'sync_timeout_seconds': 0,
                'sync_status': 'updated',
                'sync_progress': 100,
                'node_count': source.nodeCount,
                'last_sync_at': 0,
                'traffic_used_bytes': 0,
                'traffic_total_bytes': 0,
                'expire_at': 0,
              },
          ];
        case 'nodes':
          queries.add(query);
          return {'items': [], 'total': 0};
        case 'nodes/facets':
          return {'total': 0, 'types': [], 'subscriptions': []};
        default:
          return [];
      }
    });
    await tester.pumpWidget(_workspace(api, optionsApi: options));
    await tester.pumpAndSettle();
    Finder icon(String tooltip) => find.byWidgetPredicate(
      (widget) => widget is IconButton && widget.tooltip == tooltip,
    );
    for (final tooltip in ['本地节点源不可编辑', '本地节点源无需同步']) {
      expect(tester.widget<IconButton>(icon(tooltip)).onPressed, isNull);
    }
    await _tap(tester, find.byTooltip('查看本地节点'));
    expect(queries.single, containsPair('subscription_id', '2'));
    await _tap(tester, find.widgetWithText(TextButton, '订阅'));
    await _tap(tester, icon('清空本地节点'));
    expect(api.clears, isEmpty);
    await _tap(tester, find.text('取消'));
    expect(api.clears, isEmpty);
    await _tap(tester, icon('清空本地节点'));
    await _tap(tester, find.text('确认清空'));
    expect(api.clears, [2]);
    expect(api.deletes, isEmpty);
    expect(find.text('本地节点源'), findsOneWidget);
    expect(find.text('本地节点已清空。'), findsOneWidget);
    expect(tester.widget<IconButton>(icon('清空本地节点')).onPressed, isNull);
  });

  testWidgets(
    'local import shows missing readback without retrying the write',
    (tester) async {
      final api = _LibraryFake()..readSubscriptions = () async => [];
      _mockClipboard(tester, () => _fakeContent);
      await tester.pumpWidget(_workspace(api));
      await tester.pumpAndSettle();
      await _tap(tester, find.text('本地订阅导入'));
      await _tap(tester, _importKey('paste'));
      await _tap(tester, _importKey('preview-action'));
      await _tap(tester, _importKey('submit'));
      expect(api.imports, [_fakeContent]);
      expect(find.byType(AckwrapDialog), findsNothing);
      expect(find.textContaining('未能读回本地节点源'), findsOneWidget);
      expect(find.text('本地节点源'), findsNothing);
    },
  );

  testWidgets(
    'connection replacement removes the dialog and ignores late work',
    (tester) async {
      _mockClipboard(tester, () => _fakeContent);
      final delayed = Completer<NodeImportPreview>();
      final old = _LibraryFake()..previewGate = delayed.future;
      final fresh = _LibraryFake()..subscriptions = [_remote];
      await tester.pumpWidget(_workspace(old));
      await tester.pumpAndSettle();
      await _tap(tester, find.text('本地订阅导入'));
      await _tap(tester, _importKey('paste'));
      await tester.tap(_importKey('preview-action'));
      await tester.pump();
      expect(old.previews, [_fakeContent]);

      await tester.pumpWidget(_workspace(fresh));
      await tester.pumpAndSettle();
      delayed.completeError(StateError(_fakeUrl));
      await tester.pumpAndSettle();
      expect(find.byType(AckwrapDialog), findsNothing);
      expect(find.text('Fixture subscription'), findsOneWidget);
      expect(find.textContaining(_fakeUrl), findsNothing);
      expect(old.imports, isEmpty);
      expect(fresh.imports, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('narrow dark pane retains usable actions', (tester) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(350, 470);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final api = _LibraryFake()
      ..subscriptions = [_remote, _manual]
      ..nodes = [_node('fixture-a', 'Fixture A')];
    await tester.pumpWidget(_workspace(api, dark: true));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('mobile-tab-0')), findsNothing);
    await _tap(tester, find.byType(AckwrapMobileChevron).first);
    await _tap(tester, find.text('编辑'));
    expect(tester.testTextInput.isVisible, isFalse);
    expect(find.byKey(const ValueKey('subscription-url')), findsOneWidget);
    await _tap(tester, find.text('取消'));
    await _tap(tester, find.text('本地订阅导入'));
    expect(_importKey('paste'), findsOneWidget);
    await _tap(tester, _importKey('close'));
    await _tap(tester, find.text('节点'));
    expect(find.text('Fixture A'), findsOneWidget);
    expect(find.text('本地订阅导入'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

void _setNodeViewport(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}

Finder _importKey(String field) => find.byKey(ValueKey('local-import-$field'));

Widget _nodeParityHost(LibraryOptionsApi options, {LibraryApi? api}) {
  final library = api ?? _LibraryFake();
  return MaterialApp(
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
                      active: true,
                      refreshRevision: 0,
                      api: library,
                      optionsApi: options,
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
}

LibraryOptionsApi _nodeParityApi(
  Object? Function(String, List<String>, Map<String, Object?>?) other, {
  bool duplicateUid = false,
}) => LibraryOptionsApi((method, path, {query, body}) async {
  switch ((method, path.join('/'))) {
    case ('POST', 'nodes/flags'):
      return {'items': []};
    case ('GET', 'nodes/facets'):
      return {
        'total': 63,
        'types': [
          {'value': 'ss', 'label': 'ss', 'count': 32},
          {'value': 'vless', 'label': 'vless', 'count': 31},
        ],
        'subscriptions': [
          {'value': '1', 'label': '演示订阅', 'count': 63},
        ],
      };
    case ('GET', 'nodes'):
      return {
        'total': 63,
        'items': [
          for (final id in [1, 2])
            {
              if (duplicateUid) 'id': id,
              if (duplicateUid) 'subscription_id': id,
              'uid': duplicateUid ? '0000000000000001' : '$id'.padLeft(16, '0'),
              'name': id == 1 ? '演示直连节点' : '演示备用节点',
              'type': 'ss',
              'enabled': true,
              'preferred': false,
              'latency_ms': 32,
              'status': 'available',
              'server': id == 1 ? _fakeNodeHost : '2001:db8::1',
              'server_port': 1080,
              'subscription_name': '演示订阅',
              'raw_json': '{"password":"top-secret-fixture"}',
              'updated_at': 1795521600000,
            },
        ],
      };
    default:
      return other(method, path, body);
  }
});

Widget _workspace(
  _LibraryFake api, {
  int refreshRevision = 0,
  bool dark = false,
  bool showNodesFirst = false,
  LibraryOptionsApi? optionsApi,
}) => MaterialApp(
  theme: ackwrapTheme(dark ? Brightness.dark : Brightness.light),
  builder: (_, child) => AckwrapToastHost(child: child!),
  home: Scaffold(
    body: _SourceTestHost(
      api: api,
      refreshRevision: refreshRevision,
      optionsApi: optionsApi,
      showNodesFirst: showNodesFirst,
    ),
  ),
);

class _SourceTestHost extends StatefulWidget {
  const _SourceTestHost({
    required this.api,
    required this.refreshRevision,
    required this.optionsApi,
    required this.showNodesFirst,
  });

  final LibraryApi api;
  final int refreshRevision;
  final LibraryOptionsApi? optionsApi;
  final bool showNodesFirst;

  @override
  State<_SourceTestHost> createState() => _SourceTestHostState();
}

class _SourceTestHostState extends State<_SourceTestHost> {
  late bool _showNodes = widget.showNodesFirst;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Row(
        children: [
          TextButton(
            onPressed: () => setState(() => _showNodes = false),
            child: const Text('订阅'),
          ),
          TextButton(
            onPressed: () => setState(() => _showNodes = true),
            child: const Text('节点'),
          ),
        ],
      ),
      Expanded(
        child: SourcesPage(
          key: ObjectKey(widget.api),
          api: widget.api,
          optionsApi: widget.optionsApi,
          refreshRevision: widget.refreshRevision,
          showNodes: _showNodes,
          onOpenNodes: () => setState(() => _showNodes = true),
        ),
      ),
      const SizedBox(height: 34),
    ],
  );
}

Finder _byTooltip(String message) => find.byWidgetPredicate(
  (widget) =>
      (widget is Tooltip &&
          (widget.message ?? widget.richMessage?.toPlainText()) == message) ||
      (widget is RawTooltip && widget.semanticsTooltip == message),
);

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

EditableText _editable(WidgetTester tester, Finder field) =>
    tester.widget<EditableText>(
      find.descendant(of: field, matching: find.byType(EditableText)),
    );

Future<void> _choose(WidgetTester tester, String key, String option) async {
  final dropdown = find.byKey(ValueKey(key));
  await tester.ensureVisible(dropdown);
  await _tap(tester, dropdown);
  await tapMenuChoice(tester, option);
  await tester.pumpAndSettle();
}

void _mockClipboard(WidgetTester tester, String Function() contents) {
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.getData') return {'text': contents()};
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
}

DesktopNode _node(String uid, String name) => DesktopNode(
  uid: uid,
  name: name,
  protocol: 'vless',
  source: 'Fixture source',
);

class _LibraryFake implements LibraryApi {
  List<DesktopSubscription> subscriptions = [];
  List<DesktopNode> nodes = [];
  NodeImportPreview preview = const NodeImportPreview(
    items: [(name: 'Fixture node', protocol: 'ss')],
  );
  Future<List<DesktopSubscription>> Function()? readSubscriptions;
  Future<DesktopNodePage> Function(String)? readNodes;
  Future<void>? syncGate;
  Future<void>? enableGate;
  Future<NodeImportPreview>? previewGate;
  Future<NodeImportResult>? importGate;
  Object? importError;
  int? importedTotal;

  int subscriptionReads = 0;
  final nodeReads = <({String keyword, int offset, int limit})>[];
  final saves = <({int? id, String name, String? url})>[];
  final syncs = <int?>[];
  final deletes = <int>[];
  final clears = <int>[];
  final enabled = <(String, bool)>[];
  final preferred = <(String, bool)>[];
  final probes = <String>[];
  final previews = <String>[];
  final imports = <String>[];

  @override
  Future<List<DesktopSubscription>> listSubscriptions() async {
    subscriptionReads++;
    return readSubscriptions == null
        ? subscriptions
        : await readSubscriptions!();
  }

  @override
  Future<void> saveSubscription({
    DesktopSubscription? existing,
    required String name,
    String? url,
  }) async {
    saves.add((id: existing?.id, name: name, url: url));
    subscriptions = [
      ...subscriptions.where((item) => item.id != existing?.id),
      DesktopSubscription(id: existing?.id ?? 3, name: name),
    ];
  }

  @override
  Future<void> syncSubscriptions({int? id}) async {
    syncs.add(id);
    await syncGate;
  }

  @override
  Future<void> deleteSubscription(int id) async {
    deletes.add(id);
    subscriptions = subscriptions.where((item) => item.id != id).toList();
  }

  @override
  Future<void> clearLocalSubscription(int id) async {
    clears.add(id);
    subscriptions = [
      for (final source in subscriptions)
        if (source.id == id && source.isManual)
          DesktopSubscription(id: id, name: source.name, isManual: true)
        else
          source,
    ];
  }

  @override
  Future<DesktopNodePage> listNodes({
    String keyword = '',
    int offset = 0,
    int limit = 50,
  }) async {
    nodeReads.add((keyword: keyword, offset: offset, limit: limit));
    if (readNodes case final override?) return override(keyword);
    return DesktopNodePage(
      items: nodes.skip(offset).take(limit).toList(),
      total: nodes.length,
    );
  }

  void _updateNode(
    String uid, {
    bool? isEnabled,
    bool? isPreferred,
    int? latency,
  }) {
    nodes = [
      for (final node in nodes)
        if (node.uid == uid)
          DesktopNode(
            uid: uid,
            name: node.name,
            protocol: node.protocol,
            source: node.source,
            enabled: isEnabled ?? node.enabled,
            preferred: isPreferred ?? node.preferred,
            latencyMs: latency ?? node.latencyMs,
          )
        else
          node,
    ];
  }

  @override
  Future<void> setNodeEnabled(String uid, bool value, {int? id}) async {
    enabled.add((uid, value));
    await enableGate;
    _updateNode(uid, isEnabled: value);
  }

  @override
  Future<void> setNodePreferred(String uid, bool value, {int? id}) async {
    preferred.add((uid, value));
    _updateNode(uid, isPreferred: value);
  }

  @override
  Future<int?> testNode(String uid) async {
    probes.add(uid);
    _updateNode(uid, latency: 23);
    return 23;
  }

  @override
  Future<NodeImportPreview> previewNodeImport(String content) async {
    previews.add(content);
    return await previewGate ?? preview;
  }

  @override
  Future<NodeImportResult> importNodes(String content) async {
    imports.add(content);
    if (importError case final error?) throw error;
    final result =
        await importGate ?? (imported: 1, subscriptionId: 2, hasWarning: false);
    subscriptions = [
      ...subscriptions.where((source) => source.id != result.subscriptionId),
      DesktopSubscription(
        id: result.subscriptionId,
        name: '手动导入',
        isManual: true,
        nodeCount: importedTotal ?? result.imported,
      ),
    ];
    return result;
  }
}
