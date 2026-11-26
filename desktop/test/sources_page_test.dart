import 'dart:async';

import 'package:ackwrap_desktop/management_api.dart';
import 'package:ackwrap_desktop/ui/sources_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _remote = DesktopSubscription(id: 1, name: 'Fixture subscription');
const _manual = DesktopSubscription(
  id: 2,
  name: '手动导入',
  isManual: true,
  nodeCount: 1,
);
const _fakeUrl = 'https://subscription.invalid/path?token=fixture-only';
const _fakeContent =
    'socks://fixture.invalid:1080\nsocks://fixture.invalid:1081';
const _probe = 'TCP 探测（仅检查端口可达，不经代理）';

void main() {
  testWidgets('subscription read distinguishes loading, failure, and empty', (
    tester,
  ) async {
    final firstRead = Completer<List<DesktopSubscription>>();
    final api = _LibraryFake()..readSubscriptions = () => firstRead.future;

    await tester.pumpWidget(_workspace(api));
    expect(find.text('正在读取订阅…'), findsOneWidget);
    expect(find.textContaining('还没有订阅'), findsNothing);
    expect(api.nodeReads, isEmpty);

    firstRead.completeError(StateError(_fakeUrl));
    await tester.pumpAndSettle();
    expect(find.text('无法读取订阅。'), findsOneWidget);
    expect(find.textContaining(_fakeUrl), findsNothing);
    expect(find.textContaining('还没有订阅'), findsNothing);

    api.readSubscriptions = null;
    await _tap(tester, find.text('重试'));
    expect(find.textContaining('还没有订阅'), findsOneWidget);
  });

  testWidgets(
    'save hides links, keeps the original on rename and confirms delete',
    (tester) async {
      final api = _LibraryFake()..subscriptions = [_remote, _manual];
      await tester.pumpWidget(_workspace(api));
      await tester.pumpAndSettle();

      final manual = find.byKey(const ValueKey('subscription-2'));
      expect(
        find.descendant(of: manual, matching: find.byType(IconButton)),
        findsNothing,
      );
      expect(find.text('本地分组'), findsOneWidget);
      expect(find.text('1 个节点'), findsOneWidget);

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

      await _tap(tester, find.text('添加订阅'));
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
      expect(find.text('手动导入'), findsOneWidget);
    },
  );

  testWidgets('sync stays single across tabs and reflects backend progress', (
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
    await _tap(tester, find.text('节点'));
    await _tap(tester, find.text('订阅'));
    final syncButton = find.byWidgetPredicate(
      (widget) => widget is IconButton && widget.tooltip == '同步订阅',
    );
    expect(tester.widget<IconButton>(syncButton).onPressed, isNull);
    expect(
      tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '同步全部'))
          .onPressed,
      isNull,
    );
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.text('已提交'), findsOneWidget);
    expect(find.text('已同步'), findsNothing);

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
    expect(find.text('已同步'), findsOneWidget);
    expect(find.textContaining('15 个节点'), findsOneWidget);
    await _tap(tester, find.text('同步全部'));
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
          _node('fixture-a', 'node.internal.invalid:1080'),
          for (var i = 2; i < 52; i++) _node('fixture-$i', 'Fixture $i'),
        ];
      await tester.pumpWidget(_workspace(api));
      await tester.pumpAndSettle();
      await _tap(tester, find.text('节点'));
      expect(api.nodeReads.single, (keyword: '', offset: 0, limit: 50));
      expect(find.text('VLESS · Fixture source'), findsWidgets);
      expect(find.text('未命名节点'), findsOneWidget);
      expect(find.textContaining('node.internal.invalid'), findsNothing);

      await _tap(tester, find.byTooltip('下一页'));
      expect(api.nodeReads.last.offset, 50);
      expect(find.text('第 2 页 · 共 52 个节点'), findsOneWidget);
      expect(find.text('Fixture 51'), findsOneWidget);

      api.nodes = api.nodes.take(2).toList();
      await _tap(tester, find.byTooltip('刷新节点'));
      expect(api.nodeReads.skip(2).map((read) => read.offset), [50, 0]);
      expect(find.text('第 1 页 · 共 2 个节点'), findsOneWidget);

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
      await _tap(tester, find.byTooltip('提交搜索'));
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
      expect(find.text('TCP 探测只检查端口是否可达，不经代理。'), findsOneWidget);
      await _tap(tester, find.byType(Switch));
      expect(api.enabled, [('fixture-a', false)]);

      await _tap(tester, find.text('订阅'));
      await _tap(tester, find.text('节点'));
      expect(tester.widget<Switch>(find.byType(Switch)).onChanged, isNull);
      expect(api.enabled, hasLength(1));
      enabled.complete();
      await tester.pumpAndSettle();
      expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
      await _tap(tester, find.byTooltip('设为优先'));
      expect(api.preferred, [('fixture-a', true)]);
      expect(find.byTooltip('取消优先'), findsOneWidget);
      expect(api.probes, isEmpty);

      await _tap(tester, find.byTooltip(_probe));
      expect(api.probes, ['fixture-a']);
      expect(find.text('23 ms'), findsOneWidget);
      expect(find.textContaining('非代理测速'), findsOneWidget);
    },
  );

  testWidgets(
    'clipboard import hides content and requires the current preview',
    (tester) async {
      var clipboard = _fakeContent;
      _mockClipboard(tester, () => clipboard);
      final committing = Completer<int>();
      final api = _LibraryFake()
        ..preview = const NodeImportPreview(
          count: 2,
          names: ['Fixture node', 'node.internal.invalid:1080'],
        )
        ..importGate = committing.future;
      await tester.pumpWidget(_workspace(api));
      await tester.pumpAndSettle();
      await _tap(tester, find.text('节点'));
      await _tap(tester, find.text('导入节点'));
      await _tap(tester, find.text('从剪贴板粘贴'));
      expect(api.previews, isEmpty);
      expect(api.imports, isEmpty);
      expect(find.textContaining('fixture.invalid'), findsNothing);

      await _tap(tester, find.text('预览节点'));
      expect(api.previews, [_fakeContent]);
      expect(find.text('可导入 2 个节点'), findsOneWidget);
      expect(find.text('Fixture node'), findsOneWidget);
      expect(find.textContaining('node.internal.invalid'), findsNothing);
      expect(api.imports, isEmpty);

      clipboard = 'fixture replacement content';
      await _tap(tester, find.text('重新粘贴'));
      expect(find.text('确认导入'), findsNothing);
      await _tap(tester, find.text('预览节点'));
      expect(api.previews.last, clipboard);
      await tester.tap(find.text('确认导入'));
      // Repeated taps before the busy state paints must not duplicate writes.
      await tester.tap(find.text('确认导入'));
      await tester.pump();
      expect(api.imports, [clipboard]);
      committing.complete(2);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('已导入 2 个节点到手动节点库。'), findsOneWidget);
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
      await _tap(tester, find.text('节点'));
      await _tap(tester, find.text('导入节点'));
      await _tap(tester, find.text('从剪贴板粘贴'));
      await tester.tap(find.text('预览节点'));
      await tester.pump();
      expect(old.previews, [_fakeContent]);

      await tester.pumpWidget(_workspace(fresh));
      await tester.pumpAndSettle();
      delayed.completeError(StateError(_fakeUrl));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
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
    await _tap(tester, find.byTooltip('编辑订阅'));
    expect(find.byKey(const ValueKey('subscription-url')), findsOneWidget);
    await _tap(tester, find.text('取消'));
    await _tap(tester, find.text('节点'));
    expect(find.text('Fixture A'), findsOneWidget);
    await _tap(tester, find.text('导入节点'));
    expect(find.text('从剪贴板粘贴'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

Widget _workspace(
  _LibraryFake api, {
  int refreshRevision = 0,
  bool dark = false,
}) => MaterialApp(
  theme: dark
      ? ThemeData.dark(useMaterial3: true)
      : ThemeData.light(useMaterial3: true),
  home: Scaffold(
    body: Column(
      children: [
        const SizedBox(height: 56),
        Expanded(
          child: SourcesPage(
            key: ObjectKey(api),
            api: api,
            refreshRevision: refreshRevision,
          ),
        ),
        const SizedBox(height: 34),
      ],
    ),
  ),
);

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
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
    count: 1,
    names: ['Fixture node'],
  );
  Future<List<DesktopSubscription>> Function()? readSubscriptions;
  Future<DesktopNodePage> Function(String)? readNodes;
  Future<void>? syncGate;
  Future<void>? enableGate;
  Future<NodeImportPreview>? previewGate;
  Future<int>? importGate;

  int subscriptionReads = 0;
  final nodeReads = <({String keyword, int offset, int limit})>[];
  final saves = <({int? id, String name, String? url})>[];
  final syncs = <int?>[];
  final deletes = <int>[];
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
  Future<void> setNodeEnabled(String uid, bool value) async {
    enabled.add((uid, value));
    await enableGate;
    _updateNode(uid, isEnabled: value);
  }

  @override
  Future<void> setNodePreferred(String uid, bool value) async {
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
  Future<int> importNodes(String content) async {
    imports.add(content);
    return await importGate ?? 1;
  }
}
