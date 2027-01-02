import 'dart:async';
import 'dart:io';
import 'dart:ui' show ImageByteFormat, PointerDeviceKind;

import 'package:ackwrap_desktop/ackwrap_api.dart';
import 'package:ackwrap_desktop/dashboard_probe_api.dart';
import 'package:ackwrap_desktop/desktop_app.dart';
import 'package:ackwrap_desktop/desktop_preferences.dart';
import 'package:ackwrap_desktop/l10n/desktop_language.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:ackwrap_desktop/management_api.dart';
import 'package:ackwrap_desktop/workspace_request.dart';
import 'package:ackwrap_desktop/ui/desktop_refresh_action.dart';
import 'package:ackwrap_desktop/ui/desktop_session.dart';
import 'package:ackwrap_desktop/ui/proxy_groups_page.dart';
import 'package:ackwrap_desktop/ui/workspace_page_insets.dart';
import 'package:ackwrap_desktop/ui/workspace_runtime_bar.dart';
import 'package:ackwrap_desktop/ui/traffic_panel.dart';
import 'package:ackwrap_desktop/ui/window_title_bar.dart';
import 'package:flutter/gestures.dart' show kSecondaryMouseButton;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('display settings preserve both choices and ignore malformed data', () async {
    final dir = await Directory.systemTemp.createTemp('ack-display-');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/display');
    final prefs = DesktopDisplayPreference(file);
    await Future.wait([
      prefs.save(percent: 125),
      prefs.save(density: AckwrapDensity.comfortable),
    ]);
    final restored = DesktopDisplayPreference(file);
    await restored.load();
    expect(restored.scale, 1.25);
    expect(restored.density, AckwrapDensity.comfortable);
    await file.writeAsString('1200 compact');
    await restored.load();
    expect(restored.scale, 1.25);
  });

  testWidgets('desktop DPI, zoom, menu positions and density follow the window', (tester) async {
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    tester.view
      ..physicalSize = const Size(2560, 1440)
      ..devicePixelRatio = 1.25;
    final display = DesktopDisplayPreference(null);
    final api = _DashboardFakeApi()..runtime = _runtime('running');
    await tester.pumpWidget(_app(api, display: display));
    await tester.pumpAndSettle();
    final header = find.byType(WorkspaceRuntimeBar);
    expect(MediaQuery.sizeOf(tester.element(header)).width, 2048);
    await tester.tap(find.byKey(const ValueKey('desktop-nav-settings')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('desktop-scale-125')));
    await tester.pumpAndSettle();
    expect(display.scale, 1.25);
    await tester.tap(find.byKey(const ValueKey('desktop-density-comfortable')));
    await tester.pumpAndSettle();
    expect(AckwrapTokens.of(tester.element(header)).fieldHeight, 42);
    await _pickTheme(tester, 'dark');
    await tester.tap(find.byKey(const ValueKey('desktop-nav-overview')));
    await tester.pumpAndSettle();
    final connections = api.streams.length;
    expect(connections, greaterThan(0));
    for (final (width, height, dpr) in [
      (3840.0, 2160.0, 1.0),
      (3840.0, 2160.0, 1.5),
      (3840.0, 2160.0, 2.0),
      (1280.0, 800.0, 1.5),
    ]) {
      tester.view
        ..physicalSize = Size(width, height)
        ..devicePixelRatio = dpr;
      await tester.pumpAndSettle();
      expect(MediaQuery.sizeOf(tester.element(header)).width, closeTo(width / dpr / 1.25, .01));
      expect(tester.getSize(find.byKey(const ValueKey('dashboard-core'))).width, lessThanOrEqualTo(2400));
      expect(tester.takeException(), isNull);
    }
    expect(api.streams, hasLength(connections));
  });

  testWidgets(
    'node policy tab shares live selections and stops reading when hidden',
    (tester) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(1280, 820);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final api = _PolicyLibraryApi()
        ..runtime = _runtime('running')
        ..groups = [
          ProxyGroup(
            name: 'Pool',
            type: 'Selector',
            members: ['Alpha', 'Beta'],
            selected: 'Alpha',
          ),
        ];
      await tester.pumpWidget(_app(api));
      await tester.pumpAndSettle();
      await _navigate(tester, '节点管理');
      expect(api.groupReads, 0);
      await tester.tap(find.text('策略面板'));
      await tester.pumpAndSettle();
      expect(find.byType(ProxyGroupsWorkbench), findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
      expect(api.groupReads, 1);
      await tester.tap(find.text('Pool'));
      await tester.pumpAndSettle();
      Future<void> selectWithoutShift(String member) async {
        final tile = find.byKey(ValueKey(('Pool', member)));
        final before = tester.getRect(tile);
        final pending = Completer<void>();
        api.selection = pending;
        await tester.tap(tile);
        await tester.pump();
        expect(api.proxyWrites.last.member, member);
        expect(find.byType(LinearProgressIndicator), findsNothing);
        expect(tester.getRect(tile), before);
        pending.complete();
        await tester.pumpAndSettle();
        expect(tester.getRect(tile), before);
      }

      await selectWithoutShift('Beta');
      expect(api.proxyWrites, [(group: 'Pool', member: 'Beta')]);
      expect(api.coreWrites, isEmpty);
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await selectWithoutShift('Alpha');
      await tester.tap(find.text('测速').first);
      await tester.pumpAndSettle();
      expect(api.groupDelayTests, ['Pool']);
      await tester.tap(find.text('节点列表'));
      await tester.pumpAndSettle();
      final reads = api.groupReads;
      api.emit(const RealtimeEvent(type: 'config.status'));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(api.groupReads, reads);
      expect(find.byType(ProxyGroupsWorkbench), findsNothing);
      await tester.tap(find.text('策略面板'));
      await tester.pumpAndSettle();
      expect(api.groupReads, greaterThan(reads));
      expect(find.text('Alpha'), findsWidgets);
    },
  );

  testWidgets('policy member cards stay aligned during probes and selection', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(1280, 900);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    const pool = ProxyGroup(
      name: 'Pool',
      type: 'Selector',
      members: ['Group', 'Node', 'DIRECT', 'Other'],
      selected: 'Group',
      memberDetails: {
        'Group': ProxyMemberDetail(
          name: 'Group',
          type: 'Selector',
          isGroup: true,
          resolvedName: '🇯🇵 A long resolved name that needs ellipsis',
          delayMs: 57,
        ),
        'Node': ProxyMemberDetail(name: 'Node', type: 'AnyTLS', udp: true),
        'Other': ProxyMemberDetail(name: 'Other', type: 'VLESS', delayMs: 123),
      },
    );
    final pending = Completer<int>();
    final api = _PolicyLibraryApi()
      ..runtime = _runtime('running')
      ..groups = [pool]
      ..readProxyDelay = (_) => pending.future;
    await tester.pumpWidget(_app(api));
    await tester.pumpAndSettle();
    await _navigate(tester, '节点管理');
    await tester.tap(find.text('策略面板'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pool'));
    await tester.pumpAndSettle();

    Finder tile(String name) => find.byKey(ValueKey((pool.name, name)));
    final size = tester.getSize(tile('Group'));
    void checkSizes() {
      for (final name in pool.members) {
        expect(tester.getSize(tile(name)), size, reason: name);
      }
      expect(tester.takeException(), isNull);
    }

    checkSizes();
    final node = tile('Node');
    await tester.tap(
      find.descendant(of: node, matching: find.byIcon(Icons.bolt_rounded)),
    );
    await tester.pump();
    expect(api.proxyDelayTests, ['Node']);
    checkSizes();
    api.groups = [
      pool.copyWith(
        memberDetails: {
          ...pool.memberDetails,
          'Node': pool.memberDetails['Node']!.copyWith(delayMs: 88),
        },
      ),
    ];
    pending.complete(88);
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: node, matching: find.text('88')),
      findsOneWidget,
    );
    checkSizes();
    await tester.tap(node);
    await tester.pumpAndSettle();
    expect(api.proxyWrites, [(group: 'Pool', member: 'Node')]);
    checkSizes();
  });

  testWidgets('node policy panel handles stopped core and failed refresh', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final api = _PolicyLibraryApi();
    await tester.pumpWidget(_app(api));
    await tester.pumpAndSettle();
    await _navigate(tester, '节点管理');
    await tester.tap(find.text('策略面板'));
    await tester.pumpAndSettle();
    expect(find.text('启动核心后可查看和切换策略组。'), findsOneWidget);
    expect(api.groupReads, 0);
    api.runtime = _runtime('running');
    api.failGroups = true;
    await tester.tap(find.byTooltip('刷新').hitTestable().first);
    await tester.pumpAndSettle();
    expect(find.text('读取策略组失败，请刷新重试。'), findsOneWidget);
    api.failGroups = false;
    await tester.tap(find.byTooltip('刷新').hitTestable().first);
    await tester.pumpAndSettle();
    expect(find.text('全部测速'), findsOneWidget);
    expect(api.coreWrites, isEmpty);
  });

  testWidgets('one restart reports success only once', (tester) async {
    final api = _ReviewApi()
      ..runtime = _runtime('running')
      ..remote = {
        'status': 'confirmation_required',
        'revision': 'restart',
        'changes': {'restart': true},
      };
    await tester.pumpWidget(_app(api));
    await tester.pumpAndSettle();
    expect(find.text('配置需重启核心，等待确认'), findsOneWidget);
    api.writeCore = (action) async {
      expect(action, CoreAction.restart);
      api.remote = {'status': 'succeeded', 'applied': 'restart'};
      api.emit(
        RealtimeEvent(
          type: 'config.reconcile',
          reconcile: {...api.remote!, 'reason': 'core.restart'},
        ),
      );
      await Future<void>.delayed(Duration.zero);
    };
    await _chooseCoreAction(tester, '重启核心');
    await tester.pumpAndSettle();
    expect(find.text('查看变更'), findsNothing);
    expect(find.text('重启核心成功。'), findsOneWidget);
    expect(find.text('配置已生效，核心已重启'), findsNothing);
  });

  testWidgets('pending edits share one approval and reloads do not stack', (
    tester,
  ) async {
    final api = _ReviewApi();
    await tester.pumpWidget(_app(api));
    await tester.pumpAndSettle();
    for (final revision in ['log', 'log-and-ntp']) {
      api.emit(
        RealtimeEvent(
          type: 'config.reconcile',
          reconcile: {
            'status': 'confirmation_required',
            'revision': revision,
            'changes': {'restart': true},
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('查看变更'), findsOneWidget);
    }
    await tester.tap(find.text('查看变更'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认并重启核心'));
    await tester.pumpAndSettle();
    expect(api.approvals, ['log-and-ntp']);
    expect(find.text('查看变更'), findsNothing);
    for (final reason in ['rules', 'dns']) {
      for (final status in ['started', 'succeeded']) {
        api.emit(
          RealtimeEvent(
            type: 'config.reconcile',
            reconcile: {
              'status': status,
              'reason': reason,
              if (status == 'succeeded') 'applied': 'hot',
            },
          ),
        );
        await tester.pumpAndSettle();
      }
      expect(find.text('配置已生效，核心未重启'), findsOneWidget);
    }
  });

  testWidgets('Restart-only review omits unrelated device counts', (
    tester,
  ) async {
    final api = _ReviewApi()
      ..remote = {
        'status': 'confirmation_required',
        'revision': 'restart',
        'changes': {'restart': true, 'added': 0, 'removed': 0},
      };
    await tester.pumpWidget(_app(api));
    await tester.pumpAndSettle();
    await tester.tap(find.text('查看变更'));
    await tester.pumpAndSettle();
    expect(find.textContaining('现有连接会中断'), findsOneWidget);
    expect(find.textContaining('设备来源新增'), findsNothing);
    expect(find.textContaining('移除的来源'), findsNothing);
  });

  testWidgets(
    'HTTP fallback finds pending review and refreshes on a stale approval',
    (tester) async {
      final api = _ReviewApi();
      await tester.pumpWidget(_app(api));
      await tester.pumpAndSettle();
      expect(api.reads, greaterThan(0));
      api.remote = {
        'status': 'confirmation_required',
        'revision': 'old',
        'changes': {'order': true},
      };
      await tester.pump(const Duration(seconds: 11));
      await tester.pumpAndSettle();
      await tester.tap(find.text('查看变更'));
      await tester.pumpAndSettle();
      expect(find.textContaining('优先级将改变'), findsOneWidget);
      api.conflict = true;
      api.remote = {
        'status': 'confirmation_required',
        'revision': 'new',
        'changes': {'exits': 4, 'restart': true},
      };
      await tester.tap(find.text('应用'));
      await tester.pumpAndSettle();
      expect(api.approvals, ['old']);
      await tester.tap(find.text('查看变更'));
      await tester.pumpAndSettle();
      expect(find.textContaining('更换固定出口 4'), findsOneWidget);
      expect(find.text('确认并重启核心'), findsOneWidget);
      expect(find.textContaining('现有连接会中断'), findsOneWidget);
    },
  );

  testWidgets(
    'device changes require review and cannot apply after cancellation',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final api = _ReviewApi();
      await tester.pumpWidget(_app(api));
      await tester.pumpAndSettle();
      api.emit(
        const RealtimeEvent(
          type: 'config.reconcile',
          reconcile: {
            'status': 'confirmation_required',
            'revision': 'review-1',
            'changes': {'exits': 2, 'removed': 1},
          },
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('查看变更'));
      await tester.pumpAndSettle();
      expect(find.textContaining('更换固定出口 2'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(api.approvals, isEmpty);
      await tester.tap(find.text('查看变更'));
      await tester.pumpAndSettle();
      api.emit(
        RealtimeEvent(
          type: 'config.reconcile',
          reconcile: {
            'status': 'confirmation_required',
            'revision': 'review-1',
            'changes': {'exits': 2, 'removed': 1},
          },
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('应用'));
      await tester.pumpAndSettle();
      expect(api.approvals, ['review-1']);
      api.emit(
        const RealtimeEvent(
          type: 'config.reconcile',
          reconcile: {'status': 'started'},
        ),
      );
      await tester.pump();
      api.emit(
        const RealtimeEvent(
          type: 'config.reconcile',
          reconcile: {'status': 'succeeded', 'applied': 'hot'},
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('配置已生效，核心未重启'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      expect(find.text('查看变更'), findsNothing);
    },
  );

  testWidgets('glass follows the system without replacing the workspace', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 820);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final platform = tester.binding.platformDispatcher;
    addTearDown(platform.clearPlatformBrightnessTestValue);
    platform.platformBrightnessTestValue = Brightness.light;
    await tester.pumpWidget(_app(_DashboardFakeApi()));
    await tester.pumpAndSettle();
    final workspace = tester.state(find.byType(AckwrapWorkspace));
    AckwrapTokens tokens() =>
        AckwrapTokens.of(tester.element(find.byType(WorkspaceRuntimeBar)));
    await _pickTheme(tester, 'glass');
    expect(tokens().glass, isTrue);
    expect(tokens().dark, isFalse);
    expect(find.byType(BackdropFilter), findsWidgets);
    platform.platformBrightnessTestValue = Brightness.dark;
    await tester.pumpAndSettle();
    expect(tokens().glass, isTrue);
    expect(tokens().dark, isTrue);
    await _pickTheme(tester, 'light');
    expect(tokens().glass, isFalse);
    expect(tokens().dark, isFalse);
    expect(tester.state(find.byType(AckwrapWorkspace)), same(workspace));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Linux keeps the themed caption above the workspace', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(1280, 820);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final commands = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(ackwrapWindowChannel, (call) async {
      commands.add(call.method);
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(ackwrapWindowChannel, null),
    );
    await tester.pumpWidget(
      AckwrapDesktopApp(
        initialEndpoint: 'http://127.0.0.1:8080',
        apiFactory: (_, _) => _DashboardFakeApi(),
        probe: _offlineProbe,
        useLinuxWindowFrame: true,
      ),
    );
    final header = find.byType(WorkspaceRuntimeBar);
    for (final width in [1280.0, 430.0]) {
      tester.view.physicalSize = Size(width, 820);
      await tester.pumpAndSettle();
      for (final theme in ['dark', 'glass', 'light']) {
        await _pickTheme(tester, theme);
        final tokens = AckwrapTokens.of(tester.element(header));
        final caption = tester.widget<Material>(
          find
              .ancestor(
                of: find.bySemanticsLabel(strings.closeWindow),
                matching: find.byType(Material),
              )
              .first,
        );
        expect(caption.color, tokens.glass ? null : tokens.base);
        expect(tester.getTopLeft(header).dy, 34);
        for (final (label, inset) in [
          (strings.minimize, 66.0),
          (strings.maximizeRestore, 42.0),
          (strings.closeWindow, 18.0),
        ]) {
          expect(
            tester.getCenter(find.bySemanticsLabel(label)),
            Offset(width - inset, 17),
          );
        }
        expect(tester.takeException(), isNull);
      }
    }
    expect(commands, isEmpty);
    const point = Offset(100, 17);
    await tester.dragFrom(point, const Offset(70, 10));
    await tester.pumpAndSettle();
    await tester.tapAt(point);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tapAt(point);
    await tester.pumpAndSettle();
    await tester.tapAt(point, buttons: kSecondaryMouseButton);
    expect(commands, ['startDrag', 'toggleMaximize', 'showWindowMenu']);
    commands.clear();
    unawaited(
      showDialog<void>(
        context: tester.element(header),
        builder: (_) => const AlertDialog(content: Text('Fixture')),
      ),
    );
    await tester.pumpAndSettle();
    for (final label in [
      strings.minimize,
      strings.maximizeRestore,
      strings.closeWindow,
    ]) {
      await tester.tap(find.bySemanticsLabel(label));
      await tester.pump();
    }
    expect(commands, ['minimize', 'toggleMaximize', 'close']);
    expect(find.text('Fixture'), findsOneWidget);
  });

  testWidgets('glass spans the Windows caption and workspace once', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(1158, 758);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      ackwrapWindowChannel,
      (call) async => call.method == 'enableCustomCaption',
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(ackwrapWindowChannel, null),
    );
    final platform = tester.platformDispatcher;
    addTearDown(platform.clearPlatformBrightnessTestValue);
    addTearDown(() {
      platform.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures();
    });
    await tester.pumpWidget(
      AckwrapDesktopApp(
        initialEndpoint: 'http://127.0.0.1:8080',
        apiFactory: (_, _) => _DashboardFakeApi(),
        probe: _offlineProbe,
        requestCustomCaption: true,
      ),
    );
    await tester.pumpAndSettle();
    final tide = find.byWidgetPredicate(
      (widget) => widget is CustomPaint && widget.painter is AckwrapTide,
    );
    Material caption() => tester.widget<Material>(
      find
          .ancestor(
            of: find.bySemanticsLabel(strings.closeWindow),
            matching: find.byType(Material),
          )
          .first,
    );
    expect(tide, findsNothing);
    expect(caption().type, MaterialType.canvas);
    await _pickTheme(tester, 'glass');
    for (final brightness in Brightness.values) {
      platform.platformBrightnessTestValue = brightness;
      await tester.pumpAndSettle();
      expect(tide, findsOneWidget);
      expect(
        tester.getRect(tide),
        tester.getRect(find.byType(DesktopFramedContent)),
      );
      expect(caption().type, MaterialType.transparency);
      expect(
        tester.getTopLeft(find.byType(AckwrapWorkspace)).dy,
        desktopCaptionHeight,
      );
    }
    platform.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
      highContrast: true,
      disableAnimations: true,
    );
    await tester.pumpAndSettle();
    expect(tide, findsNothing);
    expect(caption().type, MaterialType.canvas);
  });

  test(
    'theme file accepts old values, ignores invalid data and saves in order',
    () async {
      final dir = await Directory.systemTemp.createTemp('ackwrap-theme-');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/theme');
      final prefs = DesktopThemePreference(file);
      await prefs.load();
      expect(prefs.value, isNull);
      await file.writeAsString('obsolete');
      await prefs.load();
      expect(prefs.value, isNull);
      await file.writeAsString('dark');
      await prefs.load();
      expect(prefs.value, AckwrapAppearance.dark);
      await Future.wait([
        prefs.save(AckwrapAppearance.light),
        prefs.save(AckwrapAppearance.glass),
      ]);
      final reopened = DesktopThemePreference(file);
      await reopened.load();
      expect(reopened.value, AckwrapAppearance.glass);
    },
  );

  testWidgets('desktop changes language in place and persists the preference', (
    tester,
  ) async {
    final directory = Directory.systemTemp.createTempSync('ackwrap-language-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final file = File('${directory.path}/language');
    final preference = DesktopLanguagePreference(file);
    final dispatcher = tester.binding.platformDispatcher;
    dispatcher.localesTestValue = const [Locale('en', 'GB')];
    addTearDown(dispatcher.clearLocalesTestValue);
    initializeDesktopLanguage(const [Locale('en', 'GB')]);
    addTearDown(() => initializeDesktopLanguage(const [Locale('zh')]));
    final windowCalls = <MethodCall>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(ackwrapWindowChannel, (call) async {
      windowCalls.add(call);
      return call.method == 'enableCustomCaption' ? false : null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(ackwrapWindowChannel, null),
    );
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(1280, 900);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final api = _DashboardFakeApi();
    var connections = 0;
    await tester.pumpWidget(
      AckwrapDesktopApp(
        initialEndpoint: 'http://127.0.0.1:18080',
        apiFactory: (_, _) {
          connections++;
          return api;
        },
        languagePreference: preference,
        requestCustomCaption: true,
        useNativeTray: true,
        probe: (_) async => (address: null, details: null, milliseconds: null),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Dashboard'), findsWidgets);
    expect(find.text('Stopped'), findsWidgets);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('desktop-nav-aiWorkbench')),
        matching: find.text('AI Tools'),
      ),
      findsOneWidget,
    );
    expect(
      windowCalls.first,
      isMethodCall(
        'setDesktopLanguage',
        arguments: {
          'locale': 'en',
          'open': 'Open Ackwrap',
          'stop': 'Stop Core',
          'quit': 'Exit Ackwrap Desktop',
        },
      ),
    );
    await tester.tap(find.byKey(const ValueKey('desktop-nav-configuration')));
    await tester.pumpAndSettle();
    final title = find.descendant(
      of: find.byType(WorkspaceRuntimeBar),
      matching: find.text('Configuration'),
    );
    for (final width in [1280.0, 430.0]) {
      tester.view.physicalSize = Size(width, 900);
      await tester.pumpAndSettle();
      expect(
        tester.renderObject<RenderParagraph>(title).didExceedMaxLines,
        isFalse,
      );
    }
    tester.view.physicalSize = const Size(1280, 900);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('desktop-nav-settings')));
    await tester.pumpAndSettle();
    expect(find.text('Display language'), findsOneWidget);
    final language = find.byKey(const ValueKey('desktop-language'));
    Future<void> selectLanguage(
      String label,
      Locale? expected,
      String expectedHeading,
    ) async {
      await tester.ensureVisible(language);
      await tester.tap(language);
      await tester.pumpAndSettle();
      await tester.tap(find.text(label).hitTestable().last);
      for (
        var attempt = 0;
        attempt < 50 && find.text(expectedHeading).evaluate().isEmpty;
        attempt++
      ) {
        await tester.pump(const Duration(milliseconds: 16));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        final reloaded = DesktopLanguagePreference(file);
        await reloaded.load();
        expect(reloaded.preferred, expected);
      });
    }

    await selectLanguage('简体中文', const Locale('zh'), '显示语言');
    expect(find.text('显示语言'), findsOneWidget);
    expect(find.text('控制面板'), findsOneWidget);
    expect(find.text('Display language'), findsNothing);
    expect(
      windowCalls.last,
      isMethodCall(
        'setDesktopLanguage',
        arguments: {
          'locale': 'zh',
          'open': '打开 Ackwrap',
          'stop': '停止核心',
          'quit': '退出桌面端',
        },
      ),
    );
    await selectLanguage('跟随系统', null, 'Display language');
    expect(find.text('Display language'), findsOneWidget);
    expect((windowCalls.last.arguments as Map)['locale'], 'en');
    dispatcher.localesTestValue = const [Locale('zh', 'CN')];
    await tester.pumpAndSettle();
    expect(find.text('显示语言'), findsOneWidget);
    expect((windowCalls.last.arguments as Map)['locale'], 'zh');
    expect(connections, 1);
    expect(api.eventAttempts, 1);
    expect(api.closed, isFalse);
    api.runtime = _runtime('running');
    api.emit(const RealtimeEvent(type: 'core.status', runtimeStatus: 'running'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 300));
    await messenger.handlePlatformMessage(
      ackwrapWindowChannel.name,
      const StandardMethodCodec().encodeMethodCall(const MethodCall('stopCore')),
      (_) {},
    );
    await tester.pumpAndSettle();
    expect(api.coreWrites, [CoreAction.stop]);
    tester.view.physicalSize = const Size(430, 820);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('offline language setting keeps the old choice if save fails', (
    tester,
  ) async {
    initializeDesktopLanguage(const [Locale('en')]);
    addTearDown(() => initializeDesktopLanguage(const [Locale('zh')]));
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(1280, 900);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final api = _FakeApi()
      ..readRuntime = () async => throw const ApiException('fixture offline');
    await tester.pumpWidget(
      AckwrapDesktopApp(
        initialEndpoint: 'http://127.0.0.1:18080',
        apiFactory: (_, _) => api,
        languagePreference: DesktopLanguagePreference(null),
        probe: _offlineProbe,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('desktop-nav-settings')));
    await tester.pumpAndSettle();
    final language = find.byKey(const ValueKey('desktop-language'));
    await tester.tap(language);
    await tester.pumpAndSettle();
    await tester.tap(find.text('简体中文').hitTestable().last);
    await tester.pumpAndSettle();
    expect(find.text('Could not save the display language.'), findsOneWidget);
    expect(tester.state<FormFieldState<String>>(language).value, '');
    expect(find.text('Display language'), findsOneWidget);
    expect(find.text('显示语言'), findsNothing);
  });

  test(
    'desktop locale uses preference, system match, then English fallback',
    () {
      addTearDown(() => initializeDesktopLanguage(const [Locale('zh')]));
      initializeDesktopLanguage(const [Locale('zh', 'CN')]);
      expect(desktopLocale, const Locale('zh'));
      expect(strings.languageSetting, '显示语言');
      initializeDesktopLanguage(const [Locale('fr')]);
      expect(desktopLocale, const Locale('en'));
      initializeDesktopLanguage(const [
        Locale('en'),
      ], preferred: const Locale('zh'));
      expect(strings.languageSetting, '显示语言');
      expect(desktopLocaleForTag('invalid'), isNull);
    },
  );

  for (final width in [390.0, 1280.0]) {
    testWidgets('start refreshes config review without events at $width', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final api = _ReviewApi()..runtime = _runtime('stopped');
      api.writeCore = (_) async {
        api.remote = {
          'status': 'confirmation_required',
          'revision': 'saved',
          'changes': {'exits': 1},
        };
        throw const ApiException(
          'conflict',
          statusCode: 409,
          code: 'CONFIG_CONFIRMATION_REQUIRED',
        );
      };
      await tester.pumpWidget(_app(api));
      await tester.pumpAndSettle();
      await _chooseCoreAction(tester, '启动核心');
      await tester.pumpAndSettle();
      expect(find.text('查看变更'), findsOneWidget);
      expect(api.approvals, isEmpty);
      api.writeCore = (_) async {
        api.runtime = _runtime('running');
        api.remote = {'status': 'succeeded'};
      };
      await _chooseCoreAction(tester, '启动核心');
      await tester.pumpAndSettle();
      expect(find.text('查看变更'), findsNothing);
      expect(api.coreWrites, [CoreAction.start, CoreAction.start]);
    });
  }

  testWidgets('loads overview and serializes core commands through readback', (
    tester,
  ) async {
    final initialRuntime = Completer<RuntimeInfo>();
    final boot = Completer<void>();
    final api = _FakeApi()..writeCore = (_) => boot.future;
    api.readRuntime = () => initialRuntime.future;

    await tester.pumpWidget(_app(api));
    expect(find.text('连接中'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('dashboard-core-progress')),
      findsOneWidget,
    );
    expect(api.configReads, 0);

    api.readRuntime = null;
    initialRuntime.complete(_runtime('stopped'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.check_rounded), findsNothing);
    expect(find.byTooltip('连接设置'), findsNothing);
    expect(find.text('连接设置'), findsNothing);
    expect(find.text('已停止'), findsOneWidget);
    expect(find.text('test-core-1'), findsOneWidget);
    expect(find.text('7890'), findsWidgets);
    expect(api.logReads, isEmpty);

    await _chooseCoreAction(tester, '启动核心');
    expect(find.text('正在启动核心…'), findsOneWidget);
    expect(
      tester
          .widget<PopupMenuButton<int>>(find.byType(PopupMenuButton<int>))
          .enabled,
      isFalse,
    );
    expect(api.coreWrites, [CoreAction.start]);

    final readback = Completer<RuntimeInfo>();
    api
      ..runtime = _runtime('running')
      ..writeCore = (action) async {
        if (action == CoreAction.stop) api.runtime = _runtime('stopped');
      };
    api.readRuntime = () => readback.future;
    boot.complete();
    await tester.pump();
    expect(find.text('正在启动核心…'), findsOneWidget);
    api.readRuntime = null;
    readback.complete(api.runtime);
    await tester.pumpAndSettle();
    expect(find.text('运行中'), findsOneWidget);
    final toast = find.text('启动核心成功。');
    expect(toast, findsOneWidget);
    expect(tester.getTopLeft(toast).dy, lessThan(145));

    await _chooseCoreAction(tester, '重载配置');
    await tester.pumpAndSettle();
    expect(find.text('重载配置成功。'), findsOneWidget);
    expect(find.text('重启核心').hitTestable(), findsOneWidget);
    expect(find.text('停止核心'), findsNothing);
    await _chooseCoreAction(tester, '重启核心');
    await tester.pumpAndSettle();
    expect(find.text('重启核心成功。'), findsOneWidget);
    await _chooseCoreAction(tester, '停止核心');
    await tester.pumpAndSettle();
    expect(find.text('已停止'), findsOneWidget);
    await _chooseCoreAction(tester, '重载配置');
    await tester.pumpAndSettle();
    expect(find.text('已停止'), findsOneWidget);
    expect(api.coreWrites, [
      CoreAction.start,
      CoreAction.reload,
      CoreAction.restart,
      CoreAction.stop,
      CoreAction.reload,
    ]);
  });

  testWidgets('dashboard usage polls once a minute while visible', (
    tester,
  ) async {
    final api = _DashboardFakeApi()..runtime = _runtime('running');
    await tester.pumpWidget(_app(api));
    await tester.pumpAndSettle();
    expect(api.usageReads, 1);

    api.emit(const RealtimeEvent(type: 'subscription.sync'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(api.usageReads, 2);
    api.disconnect();
    await tester.pump();

    final runtimeReads = api.runtimeReads;
    final activityReads = api.activityReads;
    await tester.pump(const Duration(seconds: 45));
    expect(api.usageReads, 2);
    expect(api.runtimeReads, greaterThan(runtimeReads));
    expect(api.activityReads, greaterThan(activityReads));
    await tester.pump(const Duration(seconds: 15));
    expect(api.usageReads, 3);

    final binding = tester.binding;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump(const Duration(minutes: 2));
    expect(api.usageReads, 3);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(api.usageReads, 4);

    await tester.tap(find.byTooltip('刷新控制面板'));
    await tester.pumpAndSettle();
    expect(api.usageReads, 5);
  });

  testWidgets('tray suspends traffic and fallback reads without a frame', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(1280, 900);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final api = _DashboardFakeApi()..runtime = _runtime('running');
    await tester.pumpWidget(_app(api));
    await tester.pumpAndSettle();
    final binding = tester.binding;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pumpAndSettle();
    expect(api.streams.single.hasListener, isTrue);
    final activityReads = api.activityReads;
    final runtimeReads = api.runtimeReads;

    // No frame is guaranteed between hiding the window and restoring it.
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    expect(api.canceled, 1);
    await tester.pump(const Duration(seconds: 31));
    expect(api.runtimeReads, greaterThan(runtimeReads));
    expect(api.activityReads, activityReads);
    expect(api.streams, hasLength(1));

    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(api.activityReads, activityReads + 1);
    expect(api.streams, hasLength(2));
    api.streams.last.add(const TrafficSample(up: 250, down: 2048));
    await tester.pumpAndSettle();
    expect(find.text('250 B/s'), findsOneWidget);

    api.streams.last.addError(const ApiException('synthetic error'));
    await tester.pumpAndSettle();
    expect(api.canceled, 2);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump(const Duration(seconds: 6));
    expect(api.streams, hasLength(2));
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(api.streams, hasLength(3));
    expect(api.streams.last.hasListener, isTrue);
  });

  testWidgets('restoring the tray respects a core stopped while hidden', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(540, 760);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final api = _DashboardFakeApi()..runtime = _runtime('running');
    await tester.pumpWidget(_app(api));
    await tester.pumpAndSettle();
    final binding = tester.binding;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pumpAndSettle();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    final reads = api.activityReads;
    api.runtime = _runtime('stopped');
    api.emit(const RealtimeEvent(type: 'core.status'));
    await tester.pump(const Duration(milliseconds: 500));
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('已停止'), findsOneWidget);
    expect(api.activityReads, reads);
    expect(api.streams, hasLength(1));
    expect(api.streams.single.hasListener, isFalse);

    api.runtime = _runtime('running');
    api.emit(const RealtimeEvent(type: 'core.status'));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(api.streams, hasLength(2));
    expect(api.streams.last.hasListener, isTrue);
    expect(api.activityReads, greaterThan(reads));
  });

  testWidgets('sidebar rabbit moves with one selection highlight', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(1280, 850);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    tester.binding.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures();
    await tester.pumpWidget(_app(_DashboardFakeApi()));
    await tester.pump();
    await tester.pump();
    final highlight = find.byType(AckwrapNavigationHighlight);
    final rabbit = find.byWidgetPredicate(
      (widget) =>
          widget is AckwrapCreamSticker &&
          widget.sticker == CreamSticker.rabbit,
    );
    final overview = find.byKey(const ValueKey('desktop-nav-overview'));
    final settings = find.byKey(const ValueKey('desktop-nav-settings'));
    final ai = find.byKey(const ValueKey('desktop-nav-aiWorkbench'));
    final badge = find.descendant(of: ai, matching: find.text('Beta'));
    expect(badge, findsOneWidget);
    expect(tester.getRect(ai).contains(tester.getCenter(badge)), isTrue);
    expect(highlight, findsOneWidget);
    expect(rabbit, findsOneWidget);
    final initial = tester.getRect(highlight);
    final rabbitOffset = tester.getTopLeft(rabbit) - initial.topLeft;
    expect(initial, tester.getRect(overview));
    // Both eyes are within the first 26 pixels of the sticker.
    expect(rabbitOffset.dy, lessThanOrEqualTo(-26));

    await tester.tap(settings);
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    final middle = tester.getRect(highlight);
    expect(middle.top, greaterThan(initial.top));
    expect(middle.top, lessThan(tester.getTopLeft(settings).dy));
    expect(tester.getTopLeft(rabbit), middle.topLeft + rabbitOffset);
    await tester.pump(const Duration(milliseconds: 220));
    expect(tester.getRect(highlight), tester.getRect(settings));
    expect(
      tester.getTopLeft(rabbit),
      tester.getTopLeft(settings) + rabbitOffset,
    );
    await tester.tap(overview);
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 65));
    expect(
      tester.getTopLeft(rabbit),
      isNot(tester.getTopLeft(highlight) + rabbitOffset),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.getRect(highlight), initial);
    expect(tester.getTopLeft(rabbit), initial.topLeft + rabbitOffset);
    expect(tester.takeException(), isNull);
  });

  testWidgets('sidebar hover leaves the rabbit visible and clickable through', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(1280, 850);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final focusManager = FocusManager.instance;
    final previousStrategy = focusManager.highlightStrategy;
    focusManager.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
    addTearDown(() => focusManager.highlightStrategy = previousStrategy);
    const captureKey = ValueKey('sidebar-hover-capture');
    await tester.pumpWidget(
      RepaintBoundary(key: captureKey, child: _app(_FakeApi())),
    );
    await tester.pumpAndSettle();
    final nodes = find.byKey(const ValueKey('desktop-nav-nodes'));
    final previous = find.byKey(const ValueKey('desktop-nav-subscriptions'));
    await tester.tap(nodes);
    await tester.pumpAndSettle();

    final rabbit = find.byWidgetPredicate(
      (widget) =>
          widget is AckwrapCreamSticker &&
          widget.sticker == CreamSticker.rabbit,
    );
    final context = tester.element(rabbit);
    await tester.runAsync(
      () => precacheImage(
        const AssetImage('assets/cream/stickers.webp', package: 'ackwrap_ui'),
        context,
      ),
    );
    await tester.pump();
    // Sample an opaque point inside the right ear where it overlaps the
    // previous button, below that button's rounded corners.
    final ear = tester.getTopLeft(rabbit) + const Offset(23.5, 7.5);
    expect(tester.getRect(previous).contains(ear), isTrue);
    final tokens = AckwrapTokens.of(context);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(captureKey),
    );
    Future<int> earPixel() async => (await tester.runAsync(() async {
      final image = await boundary.toImage();
      try {
        final rgba = (await image.toByteData(format: ImageByteFormat.rawRgba))!;
        return rgba.getUint32(
          (ear.dy.floor() * image.width + ear.dx.floor()) * 4,
        );
      } finally {
        image.dispose();
      }
    }))!;

    final before = await earPixel();
    expect(before >> 8, isNot(tokens.sidebar.toARGB32() & 0xffffff));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(previous));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: previous,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is DecoratedBox &&
              widget.decoration is BoxDecoration &&
              (widget.decoration as BoxDecoration).color == tokens.sidebarHover,
        ),
      ),
      findsOneWidget,
    );
    expect(await earPixel(), before);
    await tester.tapAt(ear);
    await tester.pumpAndSettle();
    expect(tester.widget<AckwrapNavigationItem>(previous).selected, isTrue);
  });

  testWidgets('puppy follows the butterfly and both respect reduced motion', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(540, 760);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final boot = Completer<void>();
    final api = _DashboardFakeApi()..writeCore = (_) => boot.future;
    await tester.pumpWidget(_app(api));
    await tester.pump();
    await tester.pump();

    final puppy = find.byKey(const ValueKey('dashboard-chase-puppy'));
    final butterfly = find.byKey(const ValueKey('dashboard-chase-butterfly'));
    final progress = find.byKey(const ValueKey('dashboard-core-progress'));

    ({Rect bounds, bool leftward, double pose}) frame(Finder sprite) {
      final transforms = find.descendant(
        of: sprite,
        matching: find.byType(Transform),
      );
      final position = tester.widget<Transform>(transforms.first).transform;
      final translation = position.getTranslation();
      final facing = tester.widget<Transform>(transforms.at(1)).transform;
      final strip = tester.widget<Transform>(transforms.last).transform;
      return (
        bounds: Offset(translation.x, translation.y) & tester.getSize(sprite),
        leftward: facing.entry(0, 0) < 0,
        pose: strip.getTranslation().x,
      );
    }

    String puppyArtwork() {
      final sprite = find.descendant(of: puppy, matching: find.byType(Image));
      return (tester.widget<Image>(sprite).image as AssetImage).assetName;
    }

    expect(puppyArtwork(), endsWith('resting-puppy.webp'));
    expect(progress, findsNothing);
    await tester.tap(find.byTooltip(strings.moreCoreActions));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text(strings.startCore).hitTestable());
    await tester.pump();
    expect(progress, findsOneWidget);
    expect(puppyArtwork(), endsWith('running-puppy.webp'));

    final start = frame(puppy);
    final initialFlight = frame(butterfly);
    expect(initialFlight.bounds.center.dx, greaterThan(start.bounds.center.dx));
    await tester.pump(const Duration(milliseconds: 130));
    final outbound = frame(puppy);
    expect(outbound.bounds.left, greaterThan(start.bounds.left));
    expect(outbound.leftward, isFalse);
    final poses = {start.pose, outbound.pose};
    final wingPoses = {initialFlight.pose, frame(butterfly).pose};
    var butterflyTurnedFirst = false;
    var turn = outbound;
    for (var i = 0; i < 30 && !turn.leftward; i++) {
      await tester.pump(const Duration(milliseconds: 130));
      turn = frame(puppy);
      final flight = frame(butterfly);
      poses.add(turn.pose);
      wingPoses.add(flight.pose);
      butterflyTurnedFirst |= flight.leftward && !turn.leftward;
      expect(flight.bounds.overlaps(turn.bounds), isFalse);
    }
    expect(poses.length, greaterThan(1));
    expect(wingPoses.length, greaterThan(1));
    expect(butterflyTurnedFirst, isTrue);
    expect(turn.bounds.left, greaterThan(outbound.bounds.left));
    expect(turn.leftward, isTrue);
    await tester.pump(const Duration(milliseconds: 130));
    final returning = frame(puppy);
    final leading = frame(butterfly);
    expect(returning.bounds.left, lessThan(turn.bounds.left));
    expect(returning.leftward, isTrue);
    expect(leading.bounds.center.dx, lessThan(returning.bounds.center.dx));

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    final unfocused = (frame(puppy), frame(butterfly));
    await tester.pump(const Duration(milliseconds: 500));
    expect((frame(puppy), frame(butterfly)), unfocused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 130));
    expect(frame(puppy), isNot(unfocused.$1));

    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    await tester.pump();
    final paused = (frame(puppy), frame(butterfly));
    await tester.pump(const Duration(seconds: 2));
    expect((frame(puppy), frame(butterfly)), paused);

    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures();
    api.runtime = _runtime('running');
    boot.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(progress, findsNothing);
    expect(puppyArtwork(), endsWith('resting-puppy.webp'));
    final settled = (frame(puppy), frame(butterfly));
    await tester.pump(const Duration(seconds: 1));
    expect((frame(puppy), frame(butterfly)), settled);
  });

  testWidgets('core button lifts and rebounds without changing its hit area', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(1920, 860);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures();
    await tester.pumpWidget(_app(_DashboardFakeApi()));
    Future<void> finishButtonMotion() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 190));
    }

    await finishButtonMotion();
    final start = find.widgetWithText(OutlinedButton, strings.startCore);
    final transform = find
        .ancestor(of: start, matching: find.byType(Transform))
        .first;
    Matrix4 matrix() => tester.widget<Transform>(transform).transform;

    final original = tester.getCenter(start);
    final pointer = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await pointer.addPointer(location: Offset.zero);
    addTearDown(pointer.removePointer);
    await pointer.moveTo(original);
    await finishButtonMotion();
    expect(matrix().getTranslation().y, closeTo(-2, .01));
    expect(tester.widget<Transform>(transform).transformHitTests, isFalse);

    await pointer.down(original);
    await finishButtonMotion();
    expect(matrix().entry(0, 0), closeTo(.96, .01));
    await pointer.cancel();
    await finishButtonMotion();
    expect(matrix().entry(0, 0), closeTo(1, .01));

    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    await tester.pumpAndSettle();
    expect(matrix().getTranslation().y, 0);
  });

  testWidgets(
    'puppy track runs inside the core card without covering the controls',
    (tester) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(1055, 780);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final api = _DashboardFakeApi()..runtime = _runtime('running');
      await tester.pumpWidget(_app(api));
      await tester.pumpAndSettle();
      final top = find.byType(WorkspaceRuntimeBar);
      final core = find.byKey(const ValueKey('dashboard-core'));
      final puppy = find.byKey(const ValueKey('dashboard-running-puppy'));
      final divider = find
          .descendant(of: core, matching: find.byType(Divider))
          .first;
      final schedule = find.widgetWithText(
        OutlinedButton,
        strings.rebootOnSchedule,
      );
      final more = find.byTooltip(strings.moreCoreActions);

      void expectTrackInsideCard() {
        final bounds = tester.getRect(puppy);
        final card = tester.getRect(core);
        expect(bounds.top, greaterThan(card.top));
        expect(bounds.bottom, lessThan(tester.getTopLeft(divider).dy));
        expect(bounds.left, greaterThan(card.left));
        expect(bounds.right, lessThan(card.right));
        expect(bounds.overlaps(tester.getRect(schedule)), isFalse);
        expect(bounds.overlaps(tester.getRect(more)), isFalse);
      }

      final headerHeight = tester.getSize(top).height;
      expect(headerHeight, inInclusiveRange(48, 70));
      expect(tester.getTopLeft(core), Offset(190, headerHeight + 4));
      expect(tester.getSize(core).width, 849);
      expectTrackInsideCard();
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is AckwrapCreamSticker &&
              widget.sticker == CreamSticker.bear,
        ),
        findsNothing,
      );

      final panels = [
        for (final title in ['IP 地址', '访问检查', '运行统计'])
          find
              .ancestor(of: find.text(title), matching: find.byType(Card))
              .first,
      ];
      final panelHeight = tester.getSize(panels.first).height;
      expect(panelHeight, inInclusiveRange(220, 240));
      for (final panel in panels) {
        expect(tester.getTopLeft(panel).dy, tester.getBottomLeft(core).dy + 13);
        expect(tester.getSize(panel).height, panelHeight);
      }
      expect(tester.getSize(panels[0]).width, closeTo(265, 1));
      expect(tester.getSize(panels[1]).width, closeTo(279, 1));
      expect(tester.getSize(panels[2]).width, closeTo(279, 1));
      expect(find.text('从桌面客户端探测，每分钟刷新。'), findsNothing);
      expect(find.text('未检测'), findsNWidgets(4));
      expect(find.text('检查中…'), findsOneWidget);
      expect(find.text('定时重启'), findsOneWidget);
      expect(find.text('停止核心'), findsNothing);

      final dayRects = [
        tester.getRect(core),
        for (final panel in panels) tester.getRect(panel),
      ];
      await _pickTheme(tester, 'dark');
      await tester.pumpAndSettle();
      expect([
        tester.getRect(core),
        for (final panel in panels) tester.getRect(panel),
      ], dayRects);
      expect(find.byType(AckwrapSegmentedTrack), findsNWidgets(2));
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is AckwrapCreamSticker &&
              widget.sticker == CreamSticker.puppy,
        ),
        findsWidgets,
      );
      final selected = find.byKey(const ValueKey((ManagedMode.proxy, 'rule')));
      final button = tester.widget<TextButton>(selected);
      expect(button.onPressed, isNull);
      expect(
        button.style?.textStyle?.resolve({WidgetState.disabled})?.fontWeight,
        FontWeight.w700,
      );

      tester.view.physicalSize = const Size(637, 780);
      await tester.pumpAndSettle();
      expect(tester.getSize(top).height, 62);
      expect(tester.getTopLeft(core), const Offset(16, 70));
      expectTrackInsideCard();
      expect(tester.getSize(core).width, 605);
      expect(
        tester.getTopLeft(panels[1]).dy,
        greaterThan(tester.getBottomLeft(panels[0]).dy),
      );

      tester.view.physicalSize = const Size(420, 780);
      await tester.pumpAndSettle();
      expectTrackInsideCard();
      expect(
        tester.getRect(puppy).top,
        greaterThanOrEqualTo(tester.getRect(schedule).bottom),
      );

      tester.view.physicalSize = const Size(1920, 1014);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(core), const Offset(206, 58));
      expect(tester.getSize(core).width, 1682);
      expectTrackInsideCard();
      expect(tester.getCenter(puppy).dy, tester.getCenter(schedule).dy);
      expect(
        tester.getRect(puppy).left,
        greaterThan(tester.getRect(schedule).right),
      );
      final restart = find.widgetWithText(OutlinedButton, strings.restartCore);
      expect(
        tester.getRect(puppy).right,
        lessThan(tester.getRect(restart).left),
      );
      final widePanelHeight = tester.getSize(panels.first).height;
      for (final panel in panels) {
        expect(tester.getSize(panel).height, widePanelHeight);
      }
      expect(tester.getSize(panels[0]).width, closeTo(533, 1));
      expect(tester.getSize(panels[1]).width, closeTo(561, 1));
      expect(tester.getSize(panels[2]).width, closeTo(561, 1));

      for (final viewport in [1920.0, 2560.0]) {
        tester.view.physicalSize = Size(viewport, 1014);
        await tester.pumpAndSettle();
        final sky = find.descendant(
          of: top,
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is AckwrapCreamSticker &&
                widget.sticker == CreamSticker.sky,
          ),
        );
        expect(tester.getRect(sky).width, closeTo(206, .01));
        expect(
          tester
              .getRect(find.byKey(const ValueKey('workspace-awake-cat')))
              .size,
          const Size(106, 40),
        );
      }
      expect(api.streams, hasLength(1));
    },
  );

  testWidgets('workspace menu changes preserve the shared shell', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(1360, 780);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(_app(_FakeApi()));
    await tester.pumpAndSettle();
    final header = find.byType(WorkspaceRuntimeBar);
    final content = find.byType(WorkspacePageInsets);
    final core = find.byKey(const ValueKey('dashboard-core'));

    for (final width in [1860.0, 2560.0]) {
      tester.view.physicalSize = Size(width, 1024);
      await tester.pumpAndSettle();
      await _navigate(tester, 'DNS 管理');
      final dnsInsets = tester.widget<WorkspacePageInsets>(content).value;
      await _navigate(tester, '配置生成');
      expect(tester.widget<WorkspacePageInsets>(content).value, dnsInsets);
    }
    await _navigate(tester, '控制面板');

    for (final width in [1360.0, 637.0]) {
      tester.view.physicalSize = Size(width, 780);
      await tester.pumpAndSettle();
      final headerRect = tester.getRect(header);
      final contentRect = tester.getRect(content);
      final insets = tester.widget<WorkspacePageInsets>(content).value;
      expect(headerRect.left, width >= 1024 ? 174 : 0);
      expect(
        tester.getTopLeft(core),
        contentRect.topLeft + Offset(insets.left, insets.top),
      );

      for (final themeToggle in ['dark', 'light']) {
        await _pickTheme(tester, themeToggle);
        await tester.pumpAndSettle();
        for (final title in [
          '订阅管理',
          '节点管理',
          '规则管理',
          'DNS 管理',
          '配置生成',
          '日志',
          '设置',
          '控制面板',
        ]) {
          await _navigate(tester, title);
          expect(
            find.descendant(of: header, matching: find.text(title)),
            findsOneWidget,
          );
          expect(tester.getRect(header), headerRect, reason: title);
          expect(tester.getRect(content), contentRect, reason: title);
          expect(tester.widget<WorkspacePageInsets>(content).value, insets);
          expect(
            find.byTooltip('展开导航'),
            width < 650 ? findsOneWidget : findsNothing,
          );
        }
      }
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'dashboard uses live rates, resets gaps, and closes the stream off-page',
    (tester) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(1180, 760);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final api = _DashboardFakeApi()
        ..runtime = _runtime('running')
        ..groups = const [
          ProxyGroup(
            name: 'Fixture strategy',
            type: 'Selector',
            members: ['Synthetic direct'],
            selected: 'Synthetic direct',
          ),
        ];
      await tester.pumpWidget(_app(api));
      await tester.pumpAndSettle();
      final stats = find.byType(TrafficPanel);
      final upload = find.descendant(of: stats, matching: find.text('上传'));
      final download = find.descendant(of: stats, matching: find.text('下载'));
      expect(upload, findsOneWidget);
      expect(download, findsOneWidget);
      expect(tester.getTopLeft(upload).dy, tester.getTopLeft(download).dy);
      expect(
        tester.getTopLeft(upload).dx,
        lessThan(tester.getTopLeft(download).dx),
      );
      expect(find.text('Fixture strategy'), findsOneWidget);
      expect(find.text('代理模式'), findsOneWidget);
      expect(find.text('规则'), findsOneWidget);
      expect(find.text('正在连接'), findsOneWidget);
      final uploadTile = find
          .ancestor(of: upload, matching: find.byType(ClipRRect))
          .first;
      final chart = find.descendant(
        of: uploadTile,
        matching: find.byType(CustomPaint),
      );

      double curveBottom() {
        final canvas = TestRecordingCanvas();
        tester
            .widget<CustomPaint>(chart)
            .painter!
            .paint(canvas, tester.getSize(chart));
        final calls = canvas.invocations.map((entry) => entry.invocation);
        final stroke = calls.lastWhere((call) => call.memberName == #drawPath);
        return (stroke.positionalArguments[0] as Path).getBounds().bottom;
      }

      api.streams.single.add(const TrafficSample(up: 250, down: 2048));
      await tester.pumpAndSettle();
      expect(find.text('250 B/s'), findsOneWidget);
      expect(find.text('2 KB/s'), findsOneWidget);
      expect(chart, findsNothing);
      api.streams.single.add(const TrafficSample(up: 500, down: 4096));
      await tester.pumpAndSettle();
      final before = curveBottom();

      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures();
      await tester.pump();
      api.streams.single.add(const TrafficSample(up: 0, down: 8192));
      // Deliver the async sample, then draw its first frame on an idle dashboard.
      await tester.pump();
      await tester.pump();
      expect(find.text('0 B/s'), findsOneWidget);
      expect(curveBottom(), before);
      await tester.pump(const Duration(milliseconds: 120));
      final middle = curveBottom();
      expect(middle, greaterThan(before));

      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      await tester.pumpAndSettle();
      expect(curveBottom(), greaterThan(middle));
      api.streams.single.addError(const ApiException('synthetic error'));
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.text('实时流量断开'), findsOneWidget);
      expect(find.text('0 B/s'), findsNothing);
      expect(chart, findsNothing);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(api.streams, hasLength(2));

      await _navigate(tester, '日志');
      expect(api.canceled, 2);
      expect(upload, findsNothing);
      expect(download, findsNothing);
    },
  );

  testWidgets('ambient pets pause and the cat wakes from the runtime state', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(1440, 900);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures();
    final initial = Completer<RuntimeInfo>();
    final api = _DashboardFakeApi()..readRuntime = () => initial.future;
    await tester.pumpWidget(_app(api));
    final dot = find.byKey(const ValueKey('workspace-connection-dot'));
    Color? signal() =>
        (tester.widget<DecoratedBox>(dot).decoration as BoxDecoration).color;
    final tokens = AckwrapTokens.of(tester.element(dot));
    expect(signal(), tokens.warning);

    api.readRuntime = null;
    initial.complete(api.runtime);
    await tester.pump();
    await tester.pump();
    final cat = find.byKey(const ValueKey('workspace-cat-breath'));
    final fish = find.byKey(const ValueKey('dashboard-empty-fish'));
    final awake = find.byKey(const ValueKey('workspace-awake-cat'));
    Offset position(Finder mascot) {
      final value = tester.widget<Transform>(mascot).transform.getTranslation();
      return Offset(value.x, value.y);
    }

    expect(awake, findsNothing);
    final resting = (position(cat), position(fish));
    await tester.pump(const Duration(milliseconds: 500));
    expect(position(cat), isNot(resting.$1));
    expect(position(fish), isNot(resting.$2));

    // Only a confirmed mode change moves the pill.
    final mode = find.byKey(const ValueKey((ManagedMode.proxy, 'global')));
    await tester.tap(mode);
    await tester.pump();
    await tester.pump();
    expect(api.modeWrites, [(ManagedMode.proxy, 'global')]);
    expect(
      tester.widgetList<AnimatedSlide>(find.byType(AnimatedSlide)),
      everyElement(
        isA<AnimatedSlide>().having(
          (slide) => slide.duration,
          'duration',
          const Duration(milliseconds: 280),
        ),
      ),
    );

    final binding = tester.binding;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    final paused = (position(cat), position(fish));
    await tester.pump(const Duration(milliseconds: 250));
    expect((position(cat), position(fish)), paused);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump(const Duration(milliseconds: 350));
    expect((position(cat), position(fish)), paused);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(position(cat), isNot(paused.$1));
    expect(position(fish), isNot(paused.$2));

    api
      ..runtime = _runtime('running')
      ..emit(const RealtimeEvent(type: 'core.status'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(signal(), tokens.success);
    expect(awake, findsOneWidget);
    expect(position(cat), Offset.zero);
    expect(fish, findsOneWidget);
    expect(position(fish), Offset.zero);
    expect(tester.takeException(), isNull);
  });

  testWidgets('motion preference applies immediately and survives reopening', (
    tester,
  ) async {
    final directory = Directory.systemTemp.createTempSync('ackwrap-motion-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final file = File('${directory.path}/simplified-motion');
    final preference = DesktopMotionPreference(file);
    await tester.pumpWidget(
      _app(_FakeApi()..runtime = _runtime('running'), motion: preference),
    );
    await tester.pumpAndSettle();
    await _navigate(tester, strings.settings);
    final setting = find.byKey(const ValueKey('desktop-simplified-motion'));
    bool reduced() => MediaQuery.disableAnimationsOf(
      tester.element(find.byType(WorkspaceRuntimeBar)),
    );

    expect(tester.widget<SwitchListTile>(setting).value, isFalse);
    expect(reduced(), isTrue); // The OS setting takes precedence.
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures();
    await tester.pumpAndSettle();
    expect(reduced(), isFalse);
    await tester.ensureVisible(setting);
    await tester.runAsync(() async {
      await tester.tap(setting);
      for (var attempt = 0; attempt < 50 && !preference.simplified; attempt++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(preference.simplified, isTrue);
    });
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(setting).value, isTrue);
    expect(reduced(), isTrue);

    final reopened = DesktopMotionPreference(file);
    await tester.runAsync(reopened.load);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(
      _app(_FakeApi()..runtime = _runtime('running'), motion: reopened),
    );
    await tester.pumpAndSettle();
    expect(reduced(), isTrue);
  });

  testWidgets('dashboard refresh and probe motion end with the real reads', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(1440, 900);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures();
    final pending = {
      for (final target in DashboardProbeTarget.values)
        if (!target.isAddress) target: Completer<DashboardProbeReading>(),
    };
    final api = _DashboardFakeApi()..runtime = _runtime('running');
    await tester.pumpWidget(
      _app(
        api,
        probe: (target) => pending[target]?.future ?? _offlineProbe(target),
      ),
    );
    await tester.pumpAndSettle();

    Finder action(String label) => find.byWidgetPredicate(
      (widget) => widget is DesktopRefreshAction && widget.label == label,
    );
    final access = action(strings.conductOfVisitInspections);
    await tester.tap(access);
    await tester.pump();
    expect(tester.widget<DesktopRefreshAction>(access).busy, isTrue);
    await tester.pump(const Duration(milliseconds: 180));
    const latencies = {
      DashboardProbeTarget.baidu: 99,
      DashboardProbeTarget.chatgpt: 300,
      DashboardProbeTarget.github: 301,
      DashboardProbeTarget.youtube: null,
    };
    for (final entry in pending.entries) {
      entry.value.complete((
        address: null,
        details: null,
        milliseconds: latencies[entry.key],
      ));
    }
    await tester.pump();
    await tester.pump();
    expect(tester.widget<DesktopRefreshAction>(access).busy, isFalse);
    expect(find.text('99 ms'), findsOneWidget);
    expect(find.text('300 ms'), findsOneWidget);
    expect(find.text('301 ms'), findsOneWidget);

    Finder lane(DashboardProbeTarget target) =>
        find.byKey(ValueKey(('dashboard-access-race', target)));
    Finder racer(DashboardProbeTarget target) =>
        find.descendant(of: lane(target), matching: find.byType(FittedBox));
    AlignmentGeometry spriteFrame(DashboardProbeTarget target) => tester
        .widget<OverflowBox>(
          find.descendant(
            of: racer(target),
            matching: find.byType(OverflowBox),
          ),
        )
        .alignment;
    for (final (index, target) in latencies.keys.indexed) {
      final sprite = tester.widget<Image>(
        find.descendant(of: racer(target), matching: find.byType(Image)),
      );
      final provider = switch (sprite.image) {
        ResizeImage(:final imageProvider) => imageProvider,
        final other => other,
      };
      expect(
        (provider as AssetImage).keyName,
        'packages/ackwrap_ui/assets/dashboard/access-race.webp',
      );
      expect(
        spriteFrame(target).resolve(TextDirection.ltr).y,
        closeTo(2 * index / 3 - 1, .001),
      );
    }
    final start = {
      for (final target in latencies.keys)
        target: tester.getTopLeft(racer(target)).dx,
    };
    double moved(DashboardProbeTarget target) =>
        tester.getTopLeft(racer(target)).dx - start[target]!;
    double badgeOpacity(DashboardProbeTarget target) => tester
        .widget<Opacity>(
          find.descendant(
            of: find.byKey(ValueKey(('dashboard-probe-result', target))),
            matching: find.byType(Opacity),
          ),
        )
        .opacity;
    await tester.pump(const Duration(milliseconds: 25));
    expect(badgeOpacity(DashboardProbeTarget.baidu), greaterThan(0));
    expect(badgeOpacity(DashboardProbeTarget.chatgpt), 0);
    await tester.pump(const Duration(milliseconds: 50));
    expect(badgeOpacity(DashboardProbeTarget.chatgpt), greaterThan(0));
    expect(badgeOpacity(DashboardProbeTarget.github), 0);
    expect(
      moved(DashboardProbeTarget.baidu),
      greaterThan(moved(DashboardProbeTarget.chatgpt)),
    );
    expect(
      moved(DashboardProbeTarget.chatgpt),
      greaterThan(moved(DashboardProbeTarget.github)),
    );
    expect(moved(DashboardProbeTarget.github), greaterThan(0));
    expect(moved(DashboardProbeTarget.youtube), 0);
    await tester.pump(const Duration(milliseconds: 280));
    expect(badgeOpacity(DashboardProbeTarget.youtube), 1);
    await tester.pump(const Duration(milliseconds: 650));
    final stopped = {
      for (final target in latencies.keys)
        target: tester.getTopLeft(racer(target)).dx,
    };
    final frames = {
      for (final target in latencies.keys) target: spriteFrame(target),
    };
    final expectedDistances = [
      1.0 - 0.22 * (99.0 / 100.0),
      0.42,
      0.06 + 0.36 / (1.0 + (301.0 - 300.0) / 320.0),
      0.0,
    ];
    for (final (index, target) in latencies.keys.indexed) {
      final travel =
          tester.getSize(lane(target)).width -
          tester.getSize(racer(target)).width;
      expect(
        stopped[target]! - tester.getTopLeft(lane(target)).dx,
        closeTo(travel * expectedDistances[index], .01),
      );
    }
    await tester.pump(const Duration(milliseconds: 425));
    for (final target in latencies.keys) {
      expect(tester.getTopLeft(racer(target)).dx, stopped[target]);
      expect(spriteFrame(target), isNot(frames[target]));
    }
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    await tester.pumpAndSettle();
    for (final target in latencies.keys) {
      expect(spriteFrame(target).resolve(TextDirection.ltr).x, -1);
      expect(tester.getTopLeft(racer(target)).dx, stopped[target]);
    }

    final read = Completer<RuntimeInfo>();
    api.readRuntime = () => read.future;
    final refresh = action(strings.refreshDashboard);
    await tester.tap(refresh);
    await tester.pump();
    expect(tester.widget<DesktopRefreshAction>(refresh).busy, isTrue);
    read.completeError(const ApiException('synthetic read failure'));
    await tester.pumpAndSettle();
    expect(tester.widget<DesktopRefreshAction>(refresh).busy, isFalse);
    expect(
      find.descendant(
        of: find.byType(WorkspaceRuntimeBar),
        matching: find.text(strings.notConnected),
      ),
      findsOneWidget,
    );
  });

  testWidgets('access races resize without losing latency order', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(1440, 900);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures();
    final api = _DashboardFakeApi()..runtime = _runtime('running');
    const paired = {
      DashboardProbeTarget.baidu: 53,
      DashboardProbeTarget.chatgpt: 194,
      DashboardProbeTarget.github: 286,
      DashboardProbeTarget.youtube: 567,
    };
    await tester.pumpWidget(
      _app(
        api,
        probe: (target) async => target.isAddress
            ? (await _offlineProbe(target))
            : (address: null, details: null, milliseconds: paired[target]),
      ),
    );
    await tester.pumpAndSettle();

    final access = find.byWidgetPredicate(
      (widget) =>
          widget is DesktopRefreshAction &&
          widget.label == strings.conductOfVisitInspections,
    );
    await tester.tap(access);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1100));

    Finder lane(DashboardProbeTarget target) =>
        find.byKey(ValueKey(('dashboard-access-race', target)));
    Finder racer(DashboardProbeTarget target) =>
        find.descendant(of: lane(target), matching: find.byType(FittedBox));
    double dx(DashboardProbeTarget target) => tester.getTopLeft(racer(target)).dx;
    double rowY(DashboardProbeTarget target) => tester
        .widget<OverflowBox>(
          find.descendant(
            of: racer(target),
            matching: find.byType(OverflowBox),
          ),
        )
        .alignment
        .resolve(TextDirection.ltr)
        .y;

    expect(
      rowY(DashboardProbeTarget.chatgpt),
      closeTo(rowY(DashboardProbeTarget.github), .001),
    );
    expect(
      dx(DashboardProbeTarget.baidu),
      greaterThan(dx(DashboardProbeTarget.chatgpt)),
    );
    expect(
      dx(DashboardProbeTarget.chatgpt),
      greaterThan(dx(DashboardProbeTarget.github)),
    );
    expect(
      dx(DashboardProbeTarget.github),
      greaterThan(dx(DashboardProbeTarget.youtube)),
    );

    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    await tester.pumpAndSettle();
    final track = lane(DashboardProbeTarget.github);
    final sprite = racer(DashboardProbeTarget.github);
    final badge = find.text('286 ms');
    final wideTrackHeight = tester.getSize(track).height;
    final wideSpriteHeight = tester.getSize(sprite).height;
    final badgeHeight = tester.getSize(badge).height;
    for (final width in [1055.0, 480.0]) {
      tester.view.physicalSize = Size(width, 900);
      await tester.pumpAndSettle();
      expect(tester.getSize(track).height, lessThan(wideTrackHeight));
      expect(tester.getSize(sprite).height, lessThan(wideSpriteHeight));
      expect(tester.getSize(badge).height, badgeHeight);
      expect(tester.getRect(track).right, lessThan(tester.getRect(badge).left));
      expect(find.text('53 ms'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
    tester.view.physicalSize = const Size(1440, 900);
    await tester.pumpAndSettle();
    expect(tester.getSize(track).height, wideTrackHeight);
    expect(tester.getSize(sprite).height, wideSpriteHeight);
  });

  testWidgets('usage squirrel follows the exact quota and hops once on hover', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(1440, 900);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures();
    DashboardUsage usage(int bytes) => DashboardUsage(
      monthlyBytes: bytes,
      subscriptionBytes: 49152,
      expiredCount: 0,
      nextExpiry: null,
      recordingError: false,
    );
    final api = _DashboardFakeApi()
      ..runtime = _runtime('running')
      ..usage = usage(12288);
    await tester.pumpWidget(_app(api));
    await tester.pumpAndSettle();
    final anchor = find.byKey(const ValueKey('dashboard-usage-squirrel'));
    final squirrel = find.descendant(
      of: anchor,
      matching: find.byType(AckwrapCreamSticker),
    );
    final origin = tester.getCenter(squirrel);
    expect(
      find.byTooltip(
        '${strings.fieldValue(strings.monthlyTrafficUsed, '12288 B')}\n'
        '${strings.fieldValue(strings.subscriptionTotal, '49152 B')}',
      ),
      findsOneWidget,
    );
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(origin);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 85));
    expect(tester.getCenter(squirrel).dy, lessThan(origin.dy));
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.getCenter(squirrel), origin);

    api.usage = usage(36864);
    await tester.tap(find.byTooltip(strings.refreshDashboard));
    await tester.pumpAndSettle();
    expect(tester.getCenter(squirrel).dx, greaterThan(origin.dx));
  });

  testWidgets('control panel only changes saved modes while stopped', (
    tester,
  ) async {
    final api = _DashboardFakeApi()..runtime = _runtime('running');
    final global = find.byKey(const ValueKey((ManagedMode.proxy, 'global')));
    final tun = find.byKey(const ValueKey((ManagedMode.inbound, 'tun')));
    await tester.pumpWidget(_app(api));
    await tester.pumpAndSettle();
    expect(tester.widget<TextButton>(global).onPressed, isNull);
    expect(tester.widget<TextButton>(tun).onPressed, isNull);

    api.runtime = _runtime('stopped');
    api.emit(const RealtimeEvent(type: 'core.status'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    await tester.tap(global);
    await tester.pumpAndSettle();
    expect(api.modeWrites, [(ManagedMode.proxy, 'global')]);
    expect(find.text('代理模式已保存，下次启动核心时使用。'), findsOneWidget);
    expect(tester.widget<TextButton>(global).onPressed, isNull);
    await tester.tap(tun);
    await tester.pumpAndSettle();
    expect(api.modeWrites, hasLength(1));
    await tester.tap(find.text('确认切换'));
    await tester.pumpAndSettle();
    expect(api.modeWrites.last, (ManagedMode.inbound, 'tun'));
    expect(api.coreWrites, isEmpty);
  });

  testWidgets('Windows TUN conflicts block mode changes until the core stops', (
    tester,
  ) async {
    final api = _DashboardFakeApi()
      ..runtime = _runtime('error')
      ..inbound = 'tun_mixed'
      ..inboundError = const ApiException(
        'fixture backend detail',
        statusCode: 409,
      );
    final mixed = find.byKey(const ValueKey((ManagedMode.inbound, 'mixed')));
    final global = find.byKey(const ValueKey((ManagedMode.proxy, 'global')));
    await tester.pumpWidget(_app(api));
    await tester.pumpAndSettle();
    final before = api.runtimeReads;
    await tester.tap(mixed);
    await tester.pumpAndSettle();
    expect(api.modeWrites, [(ManagedMode.inbound, 'mixed')]);
    expect(api.runtimeReads, greaterThan(before));
    expect(api.inbound, 'tun_mixed');
    expect(find.text(strings.windowsTunModeChangeBlocked), findsOneWidget);
    expect(find.textContaining('fixture backend detail'), findsNothing);
    expect(tester.widget<TextButton>(mixed).onPressed, isNull);
    expect(tester.widget<TextButton>(global).onPressed, isNull);
    await tester.tap(mixed);
    await tester.pumpAndSettle();
    expect(api.modeWrites, hasLength(1));

    api
      ..runtime = _runtime('stopped')
      ..inboundError = null;
    api.emit(const RealtimeEvent(type: 'core.status'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.text(strings.windowsTunModeChangeBlocked), findsNothing);
    await tester.tap(mixed);
    await tester.pumpAndSettle();
    expect(api.inbound, 'mixed');
    expect(api.modeWrites, hasLength(2));
    expect(api.coreWrites, isEmpty);
  });

  testWidgets(
    'narrow and scaled dashboard keeps actions in bounds and retains traffic',
    (tester) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(1160, 760);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final api = _DashboardFakeApi()..runtime = _runtime('running');
      await tester.pumpWidget(_app(api));
      await tester.pumpAndSettle();
      final scroll = find.byKey(const ValueKey('overview-scroll'));
      final download = find.descendant(
        of: find.byType(TrafficPanel),
        matching: find.text('下载'),
      );
      expect(download, findsOneWidget);
      api.streams.single.add(const TrafficSample(up: 0, down: 32768));
      await tester.pumpAndSettle();

      tester.view.physicalSize = const Size(540, 600);
      tester.platformDispatcher.textScaleFactorTestValue = 1.55;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpAndSettle();
      expect(api.streams, hasLength(1));
      expect(find.text('32 KB/s'), findsOneWidget);
      for (final action in [find.text('定时重启'), find.byTooltip('更多核心操作')]) {
        expect(action.hitTestable(), findsOneWidget);
        expect(
          tester.getRect(scroll).contains(tester.getCenter(action)),
          isTrue,
        );
      }
      await tester.tap(find.byTooltip('更多核心操作'));
      await tester.pumpAndSettle();
      expect(find.text('停止核心').hitTestable(), findsOneWidget);
      expect(find.text('重载配置').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'control panel keeps bounded recent observations and stops polling off-page',
    (tester) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(1160, 780);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final api = _DashboardFakeApi()
        ..runtime = _runtime('running')
        ..connections = const DashboardConnections(
          activeCount: 1,
          uploadBytes: 1024,
          downloadBytes: 2048,
          memoryBytes: 4096,
          flows: [
            DesktopFlow(
              id: 'fixture-flow',
              source: 'fixture.exe',
              target: '127.0.0.1:32100',
              outbound: 'demo-direct',
              uploadBytes: 12,
              downloadBytes: 24,
            ),
          ],
        );
      await tester.pumpWidget(_app(api));
      await tester.pumpAndSettle();
      expect(find.text('本月已用流量'), findsOneWidget);
      expect(find.text('暂无订阅上报额度。'), findsOneWidget);
      expect(find.text('127.0.0.1:32100'), findsOneWidget);

      api.connections = const DashboardConnections(
        activeCount: 0,
        uploadBytes: 1024,
        downloadBytes: 2048,
        memoryBytes: 4096,
        flows: [],
      );
      await tester.pump(const Duration(milliseconds: 2500));
      await tester.pumpAndSettle();
      expect(find.text('127.0.0.1:32100'), findsNothing);
      await tester.tap(find.text('最近请求'));
      await tester.pumpAndSettle();
      expect(find.text('127.0.0.1:32100'), findsOneWidget);

      await _navigate(tester, '日志');
      final reads = api.activityReads;
      await tester.pump(const Duration(seconds: 15));
      expect(api.activityReads, reads);
    },
  );

  testWidgets('coalesces related realtime status events into one refresh', (
    tester,
  ) async {
    final api = _FakeApi();
    await tester.pumpWidget(_app(api));
    await tester.pumpAndSettle();
    final runtimeReads = api.runtimeReads;
    final configReads = api.configReads;
    api
      ..runtime = _runtime('running')
      ..config = const ConfigInfo(hasConfig: true, fileName: 'changed.json')
      ..emit(const RealtimeEvent(type: 'runtime.status'))
      ..emit(const RealtimeEvent(type: 'core.status'))
      ..emit(const RealtimeEvent(type: 'config.status'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.text('运行中'), findsOneWidget);
    expect(api.runtimeReads, runtimeReads + 1);
    expect(api.configReads, configReads + 1);
    expect(api.logReads, isEmpty);
  });

  testWidgets('accepts only explicit local addresses and masks auth errors', (
    tester,
  ) async {
    const fixtureToken = 'fixture-token-not-an-actual-secret';
    final denied = _FakeApi()
      ..readRuntime = () async =>
          throw const ApiException('invalid $fixtureToken', statusCode: 401);
    final allowed = _FakeApi();
    final connections = <({Uri uri, String? token})>[];
    await tester.pumpWidget(
      AckwrapDesktopApp(
        initialEndpoint: 'http://127.0.0.1',
        probe: _offlineProbe,
        apiFactory: (uri, token) {
          connections.add((uri: uri, token: token));
          return token == null ? allowed : denied;
        },
      ),
    );
    expect(find.textContaining('请填写 Ackwrap 管理端口'), findsOneWidget);
    expect(find.text('连接设置'), findsOneWidget);
    expect(connections, isEmpty);

    await _openSettings(tester);
    final address = find.byType(TextFormField).at(0);
    final token = find.byType(TextFormField).at(1);
    expect(
      tester.widget<EditableText>(find.byType(EditableText).at(1)).obscureText,
      isTrue,
    );
    await tester.enterText(address, 'http://192.0.2.10:8080');
    await tester.tap(find.text('连接'));
    await tester.pumpAndSettle();
    expect(find.textContaining('请输入本机管理地址'), findsOneWidget);
    expect(connections, isEmpty);

    await tester.enterText(address, 'localhost:8081');
    await tester.enterText(token, fixtureToken);
    await tester.tap(find.text('连接'));
    await tester.pumpAndSettle();
    expect(connections.single.uri, Uri.parse('http://127.0.0.1:8081'));
    expect(connections.single.token, fixtureToken);
    expect(find.textContaining('访问被拒绝'), findsOneWidget);
    expect(find.textContaining(fixtureToken), findsNothing);

    await _openSettings(tester);
    final tokenField = tester.widget<EditableText>(
      find.byType(EditableText).at(1),
    );
    expect(tokenField.controller.text, isEmpty);
    await tester.tap(find.text('连接'));
    await tester.pumpAndSettle();
    expect(connections.last.token, isNull);
    expect(denied.closed, isTrue);
    expect(find.textContaining('访问被拒绝'), findsNothing);
    expect(find.text('连接设置'), findsNothing);
    expect(find.text('已停止'), findsOneWidget);
  });

  testWidgets(
    'old connection completion cannot publish status after replacing it',
    (tester) async {
      final delayed = Completer<RuntimeInfo>();
      final old = _FakeApi()..readRuntime = () => delayed.future;
      final fresh = _FakeApi()
        ..runtime = _runtime('running', version: 'new-core')
        ..config = const ConfigInfo(hasConfig: true, fileName: 'new.json');
      await tester.pumpWidget(
        AckwrapDesktopApp(
          initialEndpoint: '127.0.0.1:8080',
          apiFactory: (uri, _) => uri.port == 8080 ? old : fresh,
          probe: _offlineProbe,
        ),
      );
      expect(find.text('连接中'), findsOneWidget);
      await _navigate(tester, '设置');
      await _openSettings(tester);
      await tester.enterText(
        find.byType(TextFormField).first,
        '127.0.0.1:8081',
      );
      await tester.tap(find.text('连接'));
      await tester.pumpAndSettle();
      await _navigate(tester, '控制面板');

      expect(old.closed, isTrue);
      expect(find.text('new-core'), findsOneWidget);
      expect(fresh.configReads, greaterThan(0));
      delayed.complete(_runtime('stopped', version: 'old-core'));
      await tester.pumpAndSettle();
      expect(old.configReads, 0);
      expect(find.text('old-core'), findsNothing);
      expect(find.text('new-core'), findsOneWidget);
    },
  );

  testWidgets('only Selector groups send a runtime member selection', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(1180, 900);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final api = _FakeApi()
      ..runtime = _runtime('running')
      ..groups = const [
        ProxyGroup(
          name: '香港节点',
          type: 'Selector',
          members: ['Alpha', 'Beta'],
          selected: 'Alpha',
        ),
        ProxyGroup(
          name: '英国流媒体',
          type: 'Selector',
          members: ['London'],
          selected: 'London',
        ),
        ProxyGroup(
          name: '肯尼亚节点',
          type: 'Selector',
          members: ['Nairobi'],
          selected: 'Nairobi',
        ),
        ProxyGroup(
          name: 'Auto',
          type: 'URLTest',
          members: ['Gamma', 'Delta'],
          selected: 'Gamma',
        ),
      ];
    await tester.pumpWidget(_app(api));
    await tester.pumpAndSettle();
    expect(api.groupReads, 0);
    await tester.tap(find.byTooltip('查看全部策略组'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widgetList<AckwrapCountryFlag>(find.byType(AckwrapCountryFlag))
          .map((flag) => flag.countryCode),
      unorderedEquals(['HK', 'GB', 'KE']),
    );

    await tester.tap(find.text('Auto'));
    await tester.pumpAndSettle();
    expect(find.textContaining('URLTest'), findsOneWidget);
    final automatic = find.byKey(const ValueKey(('Auto', 'Delta')));
    expect(automatic, findsOneWidget);
    await tester.tap(automatic);
    await tester.pumpAndSettle();
    expect(api.proxyWrites, isEmpty);

    await tester.enterText(find.byType(TextField), 'Beta');
    await tester.pumpAndSettle();
    expect(find.text('Auto'), findsNothing);
    expect(find.byKey(const ValueKey(('香港节点', 'Alpha'))), findsNothing);
    final beta = find.byKey(const ValueKey(('香港节点', 'Beta')));
    expect(beta, findsOneWidget);
    await tester.tap(beta);
    await tester.pumpAndSettle();
    expect(api.proxyWrites, [(group: '香港节点', member: 'Beta')]);
    expect(api.coreWrites, isEmpty);
    expect(find.text('Beta'), findsWidgets);
    expect(find.text('已切换策略组成员，未修改配置文件。'), findsOneWidget);

    await tester.tap(find.text('测速').first);
    await tester.pumpAndSettle();
    expect(api.groupDelayTests, ['香港节点']);
  });

  testWidgets('overview opens wide proxy group workbench dialog', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(1280, 900);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final api = _FakeApi()
      ..runtime = _runtime('running')
      ..groups = const [
        ProxyGroup(
          name: 'GLOBAL',
          type: 'Fallback',
          members: ['香港节点', 'DIRECT'],
          selected: '香港节点',
          memberDetails: {
            '香港节点': ProxyMemberDetail(
              name: '香港节点',
              type: 'Selector',
              isGroup: true,
              resolvedName: 'HK-1',
              delayMs: 95,
            ),
            'DIRECT': ProxyMemberDetail(name: 'DIRECT', type: 'Direct'),
          },
        ),
        ProxyGroup(
          name: '香港节点',
          type: 'Selector',
          members: ['HK-1', 'HK-2'],
          selected: 'HK-1',
          delayMs: 95,
          memberDetails: {
            'HK-1': ProxyMemberDetail(
              name: 'HK-1',
              type: 'VLESS',
              udp: true,
              delayMs: 95,
            ),
            'HK-2': ProxyMemberDetail(
              name: 'HK-2',
              type: 'Hysteria2',
              udp: true,
            ),
          },
        ),
      ];
    await tester.pumpWidget(_app(api));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('打开策略组面板'));
    await tester.pumpAndSettle();
    final dialog = find.byType(AckwrapDialog);
    expect(dialog, findsOneWidget);
    expect(find.descendant(of: dialog, matching: find.text('全部')), findsOneWidget);
    expect(find.descendant(of: dialog, matching: find.text('节点组')), findsOneWidget);
    await tester.tap(find.descendant(of: dialog, matching: find.text('GLOBAL')));
    await tester.pumpAndSettle();
    final mixedSize = tester.getSize(
      find.byKey(const ValueKey(('GLOBAL', '香港节点'))),
    );
    expect(
      tester.getSize(find.byKey(const ValueKey(('GLOBAL', 'DIRECT')))),
      mixedSize,
    );
    await tester.tap(find.descendant(of: dialog, matching: find.text('节点组')));
    await tester.pumpAndSettle();
    expect(find.descendant(of: dialog, matching: find.text('GLOBAL')), findsNothing);
    final hkCard = find.descendant(of: dialog, matching: find.text('香港节点'));
    expect(hkCard, findsOneWidget);
    await tester.tap(hkCard);
    await tester.pumpAndSettle();
    final hk2 = find.descendant(
      of: dialog,
      matching: find.byKey(const ValueKey(('香港节点', 'HK-2'))),
    );
    expect(hk2, findsOneWidget);
    expect(
      tester.getSize(hk2),
      tester.getSize(find.byKey(const ValueKey(('香港节点', 'HK-1')))),
    );
    expect(tester.getSize(hk2).height, lessThan(mixedSize.height));
    await tester.tap(hk2);
    await tester.pumpAndSettle();
    expect(api.proxyWrites, [(group: '香港节点', member: 'HK-2')]);
  });

  testWidgets('glass proxy workbench shares a blur and moves its tab lens', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(1280, 900);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final api = _FakeApi()
      ..runtime = _runtime('running')
      ..groups = const [
        ProxyGroup(
          name: 'GLOBAL',
          type: 'Selector',
          members: ['DIRECT'],
          selected: 'DIRECT',
        ),
      ];
    await tester.pumpWidget(_app(api));
    await tester.pumpAndSettle();
    await _pickTheme(tester, 'glass');
    await tester.tap(find.byTooltip('打开策略组面板'));
    await tester.pumpAndSettle();
    final dialog = find.byType(AckwrapDialog);
    Finder inside(Finder target) =>
        find.descendant(of: dialog, matching: target);
    expect(inside(find.byType(BackdropFilter)), findsOneWidget);
    final lens = inside(find.byKey(const ValueKey('glass-indicator')));
    final start = tester.getCenter(lens).dx;
    await tester.tap(inside(find.text('节点组')));
    await tester.pumpAndSettle();
    expect(tester.getCenter(lens).dx, greaterThan(start));
    expect(inside(find.text('GLOBAL')), findsNothing);
    await tester.tap(inside(find.text('全部')));
    await tester.pumpAndSettle();
    expect(inside(find.text('GLOBAL')), findsOneWidget);
    await tester.enterText(inside(find.byType(TextField)), 'GLO');
    await tester.pumpAndSettle();

    final platform = tester.platformDispatcher;
    addTearDown(() {
      platform.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures();
    });
    platform.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
      highContrast: true,
      disableAnimations: true,
    );
    await tester.pumpAndSettle();
    expect(inside(find.byType(BackdropFilter)), findsNothing);
    expect(inside(find.text('GLO')), findsOneWidget);
    final materialDialog = tester.widget<Dialog>(inside(find.byType(Dialog)));
    expect(materialDialog.elevation, 16);
    expect(
      (materialDialog.shape as RoundedRectangleBorder).side,
      isNot(BorderSide.none),
    );
    platform.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
      disableAnimations: true,
    );
    await tester.pumpAndSettle();
    expect(inside(find.byType(BackdropFilter)), findsOneWidget);
    expect(inside(find.text('GLO')), findsOneWidget);
  });

  testWidgets('mobile proxy workbench uses the safe area for live groups', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(428, 926)
      ..padding = const FakeViewPadding(top: 48, bottom: 34);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.view.resetViewInsets);
    final api = _FakeApi()
      ..runtime = _runtime('running')
      ..groups = [
        ProxyGroup(
          name: 'GLOBAL',
          type: 'Fallback',
          members: List.generate(28, (i) => 'Member $i'),
          selected: 'Member 1',
        ),
        for (int i = 1; i < 20; i++)
          ProxyGroup(
            name: 'Pool $i',
            type: 'Selector',
            members: const ['Alpha', 'Beta'],
            selected: 'Alpha',
            delayMs: 150 - i,
          ),
      ];
    final session = DesktopSession((_, _) => api)
      ..connectInitial('127.0.0.1:8080', null);
    addTearDown(session.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: ackwrapTheme(Brightness.dark, density: AckwrapDensity.mobile),
        home: const Scaffold(),
      ),
    );
    await tester.pumpAndSettle();
    final dialog = showDesktopProxyWorkbenchDialog(
      tester.element(find.byType(Scaffold)),
      session,
    );
    await tester.pumpAndSettle();
    final close = find.byType(CloseButton);
    expect(tester.getTopLeft(close).dy, 48);
    expect(find.text(strings.close), findsNothing);
    final list = tester.getRect(find.byType(ListView));
    expect(list.width, 408);
    expect(list.bottom, 926 - 34);
    expect(list.height, greaterThan(700));
    expect(find.text(strings.testAll).hitTestable(), findsOneWidget);
    expect(find.text('Pool 7').hitTestable(), findsOneWidget);
    await tester.tap(find.text(strings.nodeGroupsTab));
    await tester.pumpAndSettle();
    expect(find.text('GLOBAL'), findsNothing);
    await tester.tap(find.byTooltip(strings.defaultOrder));
    await tester.pumpAndSettle();
    expect(find.text('Pool 19').hitTestable(), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Pool 19');
    await tester.pumpAndSettle();
    tester.view
      ..physicalSize = const Size(732, 360)
      ..viewInsets = const FakeViewPadding(bottom: 144);
    await tester.pumpAndSettle();
    expect(tester.testTextInput.hasAnyClients, isTrue);
    expect(tester.takeException(), isNull);
    tester.view
      ..physicalSize = const Size(428, 926)
      ..resetViewInsets();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(strings.expandAll));
    await tester.pumpAndSettle();
    final alpha = find.byKey(const ValueKey(('Pool 19', 'Alpha')));
    final beta = find.byKey(const ValueKey(('Pool 19', 'Beta')));
    expect(tester.getTopLeft(alpha).dy, tester.getTopLeft(beta).dy);
    await tester.tap(beta);
    await tester.pumpAndSettle();
    expect(api.proxyWrites, [(group: 'Pool 19', member: 'Beta')]);
    tester.view.physicalSize = const Size(320, 620);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(strings.testAll));
    await tester.pumpAndSettle();
    expect(api.groupDelayTests, ['Pool 19']);
    expect(tester.takeException(), isNull);
    await tester.tap(close);
    await tester.pumpAndSettle();
    await dialog;
    expect(find.byType(ProxyGroupsWorkbench), findsNothing);
  });

  testWidgets('narrow workbench scrolls to the group opened from overview', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(620, 900);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    const groupName = 'Demo group 40';
    const member = 'Fixture node';
    final api = _DashboardFakeApi()
      ..runtime = _runtime('running')
      ..groups = [
        for (var index = 1; index <= 40; index++)
          ProxyGroup(
            name: 'Demo group $index',
            type: 'Selector',
            members: const [member],
            selected: member,
          ),
      ];
    await tester.pumpWidget(_app(api));
    await tester.pumpAndSettle();

    final search = find.byTooltip(strings.searchProxyGroup);
    await tester.ensureVisible(search);
    await tester.tap(search);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), groupName);
    await tester.pumpAndSettle();
    final group = find.widgetWithText(DesktopProxyGroupRow, groupName);
    await tester.ensureVisible(group);
    await tester.tap(group);
    await tester.pumpAndSettle();

    final cardMember = find.descendant(
      of: find.byType(AckwrapDialog),
      matching: find.byKey(const ValueKey((groupName, member))),
    );
    expect(cardMember.hitTestable(), findsOneWidget);
  });

  testWidgets('batch proxy tests count failures and reuse an in-flight test', (
    tester,
  ) async {
    const groups = ['Group A', 'Group B'];
    final pending = Completer<Map<String, int>>();
    final api = _FakeApi()
      ..runtime = _runtime('running')
      ..readGroupDelay = (name) async {
        if (name == groups.first) return pending.future;
        throw const ApiException('Fixture unavailable', statusCode: 502);
      };
    final operations = <OperationResult>[];
    final session = DesktopSession((_, _) => api, onOperation: operations.add)
      ..connectInitial('127.0.0.1:8080', null);
    try {
      await tester.pump();
      final owner = session.connectionIdentity;
      final single = session.testGroupDelay(owner, groups.first);
      await tester.pump();
      expect(api.groupDelayTests, [groups.first]);
      final batch = session.testAllGroups(owner, groups);
      await tester.pump();
      expect(api.groupDelayTests, [groups.first]);
      expect(session.testingAllGroups, isTrue);

      pending.complete({'Fixture node': 75});
      await single;
      await batch;
      expect(api.groupDelayTests, groups);
      expect(
        operations.last,
        (message: strings.batchGroupTestSummary(1, 1), succeeded: false),
      );

      api.readGroupDelay = (_) async {
        throw const ApiException('Fixture unavailable', statusCode: 502);
      };
      operations.clear();
      await session.testAllGroups(owner, groups);
      expect(
        operations,
        [(message: strings.batchGroupTestSummary(0, 2), succeeded: false)],
      );
    } finally {
      session.dispose();
    }
  });

  testWidgets('pending proxy tests cannot publish after session disposal', (
    tester,
  ) async {
    final nodeDelay = Completer<int>();
    final groupDelay = Completer<Map<String, int>>();
    final api = _FakeApi()..runtime = _runtime('running');
    api.readProxyDelay = (_) => nodeDelay.future;
    api.readGroupDelay = (_) => groupDelay.future;
    final operations = <OperationResult>[];
    final session = DesktopSession((_, _) => api, onOperation: operations.add)
      ..connectInitial('127.0.0.1:8080', null);
    late final Future<void> node;
    late final Future<void> batch;
    try {
      await tester.pump();
      final owner = session.connectionIdentity;
      node = session.testProxyDelay(owner, 'Fixture node');
      batch = session.testAllGroups(owner, ['Group A', 'Group B']);
      await tester.pump();
      expect(api.proxyDelayTests, ['Fixture node']);
      expect(api.groupDelayTests, ['Group A']);
    } finally {
      session.dispose();
    }

    nodeDelay.complete(75);
    groupDelay.completeError(
      const ApiException('Fixture unavailable', statusCode: 502),
    );
    await Future.wait([node, batch]);
    expect(api.groupDelayTests, ['Group A']);
    expect(operations, isEmpty);
  });

  testWidgets(
    'log source switching discards stale history and merges live rows',
    (tester) async {
      final coreHistory = Completer<List<LogEntry>>();
      final appHistory = Completer<List<LogEntry>>();
      final api = _FakeApi()
        ..readLogs = (source) => switch (source) {
          LogSource.core => coreHistory.future,
          LogSource.app => appHistory.future,
        };
      await tester.pumpWidget(_app(api));
      await tester.pumpAndSettle();
      api.emit(const RealtimeEvent(type: 'runtime.status'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(api.logReads, isEmpty);

      await tester.tap(find.byKey(const ValueKey('desktop-nav-logs')));
      await tester.pump();
      expect(find.text('正在读取日志历史…'), findsOneWidget);
      await tester.tap(find.text('应用日志'));
      await tester.pump();
      coreHistory.complete([_log(10, 'old core result')]);
      await tester.pump();
      expect(api.logReads, [LogSource.core, LogSource.app]);

      api.emit(
        RealtimeEvent(type: 'core.log', log: _log(12, 'ignored source')),
      );
      api.emit(
        RealtimeEvent(type: 'tool.log', log: _log(10, 'overlapping row')),
      );
      api.emit(
        RealtimeEvent(type: 'tool.log', log: _log(11, 'new live app row')),
      );
      await tester.pump();
      appHistory.complete([
        _log(9, 'history app row'),
        _log(10, 'overlapping row'),
      ]);
      await tester.pumpAndSettle();
      expect(find.text('old core result'), findsNothing);
      expect(find.text('ignored source'), findsNothing);
      expect(find.text('overlapping row'), findsOneWidget);
      expect(find.text('new live app row'), findsOneWidget);
      expect(find.text('history app row'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('new live app row')).dy,
        greaterThan(tester.getTopLeft(find.text('history app row')).dy),
      );
    },
  );

  testWidgets('desktop sidebar can collapse without resetting the dashboard', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(1180, 740);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final api = _DashboardFakeApi()..runtime = _runtime('running');
    await tester.pumpWidget(_app(api));
    await tester.pumpAndSettle();
    final power = find.byKey(const ValueKey('dashboard-core'));
    final start = tester.getTopLeft(power);
    await tester.tap(find.byTooltip('收起侧栏'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('展开侧栏'), findsOneWidget);
    expect(tester.getTopLeft(power).dx, lessThan(start.dx));
    expect(api.streams, hasLength(1));
    await _navigate(tester, '日志');
    expect(find.text('暂无核心日志'), findsOneWidget);
  });

  testWidgets('filters logs by both content and severity', (tester) async {
    final api = _FakeApi()
      ..readLogs = (_) async => [
        _log(1, 'listening on fixture loopback'),
        LogEntry(
          id: 2,
          time: DateTime.utc(2026),
          level: 'error',
          tag: 'fixture.startup',
          message: 'fixture error on startup',
        ),
      ];
    const errorText = '[fixture.startup] fixture error on startup';
    await tester.pumpWidget(_app(api));
    await tester.pumpAndSettle();
    await _navigate(tester, '日志');
    expect(find.text(errorText), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'error'));
    await tester.pumpAndSettle();
    expect(find.text('listening on fixture loopback'), findsNothing);
    final viewport = find.byKey(const ValueKey('logs-viewport'));
    tester
        .widget<SelectionArea>(
          find.descendant(of: viewport, matching: find.byType(SelectionArea)),
        )
        .focusNode!
        .requestFocus();
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    final search = find.byKey(const ValueKey('logs-search-field'));
    expect(tester.widget<TextField>(search).focusNode!.hasPrimaryFocus, isTrue);
    await tester.enterText(search, 'FIXTURE.STARTUP');
    await tester.pumpAndSettle();
    expect(find.text(errorText), findsOneWidget);
    expect(find.text('当前显示 1 行'), findsOneWidget);
    await tester.enterText(search, 'not found');
    await tester.pumpAndSettle();
    expect(find.text('没有匹配的日志。'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(search, findsNothing);
    expect(find.text(errorText), findsOneWidget);
    final toggle = find.byKey(const ValueKey('logs-search-toggle'));
    expect(
      tester.widget<AckwrapIconAction>(toggle).focusNode!.hasPrimaryFocus,
      isTrue,
    );
  });

  testWidgets(
    'log tabs wrap by group and arrows move focus without selecting',
    (tester) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(1920, 1014);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final api = _FakeApi();
      await tester.pumpWidget(_app(api));
      await tester.pumpAndSettle();
      await _navigate(tester, '日志');
      final core = find.byKey(const ValueKey('logs-source-core'));
      final app = find.byKey(const ValueKey('logs-source-app'));
      final all = find.byKey(const ValueKey('logs-level-all'));
      final trace = find.byKey(const ValueKey('logs-level-trace'));
      final panic = find.byKey(const ValueKey('logs-level-panic'));
      final refresh = find.byKey(const ValueKey('logs-refresh'));
      expect(tester.getCenter(core).dy, lessThan(tester.getCenter(all).dy));
      expect(tester.getCenter(all).dy, tester.getCenter(refresh).dy);
      expect(
        tester.getTopLeft(all).dx,
        greaterThan(tester.getTopRight(app).dx),
      );

      tester.view.physicalSize = const Size(637, 790);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(all).dx, tester.getTopLeft(core).dx);
      expect(
        tester.getCenter(all).dy,
        greaterThan(tester.getBottomLeft(core).dy),
      );
      expect(
        tester.getCenter(refresh).dy,
        greaterThan(tester.getCenter(all).dy),
      );

      tester.view.physicalSize = const Size(365, 650);
      await tester.pumpAndSettle();
      expect(
        tester.getCenter(panic).dy,
        greaterThan(tester.getCenter(trace).dy),
      );
      await tester.tap(core);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.end);
      await tester.pumpAndSettle();
      expect(
        tester.widget<AckwrapChoice>(app).focusNode!.hasPrimaryFocus,
        isTrue,
      );
      expect(tester.widget<AckwrapChoice>(core).selected, isTrue);
      expect(api.logReads, [LogSource.core]);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(tester.widget<AckwrapChoice>(app).selected, isTrue);
      expect(trace, findsNothing);
      expect(api.logReads, [LogSource.core, LogSource.app]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'log viewport follows the tail, pauses and resumes with new rows',
    (tester) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(637, 790);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final api = _FakeApi()
        ..readLogs = (_) async => [
          for (var i = 1; i < 64; i++) _log(i, 'fixture $i'),
          _log(64, 'fixture 64 ${'wrap_' * 88}'),
        ];
      await tester.pumpWidget(_app(api));
      await tester.pumpAndSettle();
      await _navigate(tester, '日志');
      final rows = find.byKey(const ValueKey('logs-rows'));
      final viewport = find.byKey(const ValueKey('logs-viewport'));
      final position = tester.widget<ListView>(rows).controller!.position;
      expect(position.maxScrollExtent, greaterThan(500));
      expect(position.extentAfter, closeTo(0, .5));
      expect(tester.getSize(find.byKey(const ValueKey(63))).height, 20);
      expect(
        tester.getBottomLeft(find.byKey(const ValueKey(64))).dy,
        closeTo(tester.getBottomLeft(viewport).dy - 13, .5),
      );
      tester
          .widget<SelectionArea>(
            find.descendant(of: viewport, matching: find.byType(SelectionArea)),
          )
          .focusNode!
          .requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.home);
      await tester.pumpAndSettle();
      expect(position.pixels, 0);
      expect(find.text('跟随'), findsOneWidget);
      api.emit(
        RealtimeEvent(type: 'core.log', log: _log(65, 'fixture latest')),
      );
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(position.pixels, 0);
      expect(find.text('fixture latest').hitTestable(), findsNothing);
      await tester.tap(find.byKey(const ValueKey('logs-follow')));
      await tester.pumpAndSettle();
      expect(position.extentAfter, closeTo(0, .5));
      expect(
        tester.getBottomLeft(find.byKey(const ValueKey(65))).dy,
        closeTo(tester.getBottomLeft(viewport).dy - 13, .5),
      );
      expect(find.text('跟随中'), findsOneWidget);
    },
  );

  testWidgets('refresh keeps the log buffer on error and allows retry', (
    tester,
  ) async {
    final api = _FakeApi()
      ..readLogs = (_) async => [_log(1, 'log before refresh')];
    await tester.pumpWidget(_app(api));
    await tester.pumpAndSettle();
    await _navigate(tester, '日志');
    final refresh = find.byKey(const ValueKey('logs-refresh'));
    api.readLogs = (_) async => throw const ApiException('fixture-private');
    await tester.tap(refresh);
    await tester.pumpAndSettle();
    expect(find.text('读取日志历史失败，请刷新重试。'), findsOneWidget);
    expect(find.textContaining('fixture-private'), findsNothing);
    expect(find.text('log before refresh'), findsOneWidget);

    api.readLogs = (_) async => [_log(2, 'log after retry')];
    await tester.tap(refresh);
    await tester.pumpAndSettle();
    expect(find.text('读取日志历史失败，请刷新重试。'), findsNothing);
    expect(find.text('log before refresh'), findsNothing);
    expect(find.text('log after retry'), findsOneWidget);
    expect(api.logReads, [LogSource.core, LogSource.core, LogSource.core]);
  });

  testWidgets('clears only the confirmed log source, then reads it back', (
    tester,
  ) async {
    final pendingClear = Completer<void>();
    final api = _FakeApi()
      ..writeClear = ((_) => pendingClear.future)
      ..readLogs = (_) async => [_log(1, 'fixture-old')];
    await tester.pumpWidget(_app(api));
    await tester.pumpAndSettle();
    await _navigate(tester, '日志');
    await tester.tap(find.text('应用日志'));
    await tester.pumpAndSettle();
    expect(find.text('fixture-old'), findsOneWidget);
    await tester.tap(find.text('清空'));
    await tester.pumpAndSettle();
    expect(find.text('清空应用日志？'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('清空应用日志？'), findsNothing);
    expect(api.clearedLogs, isEmpty);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('清空应用日志？'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('清空应用日志？'), findsNothing);
    expect(api.clearedLogs, isEmpty);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(api.clearedLogs, [LogSource.app]);
    expect(find.text('清空中…'), findsOneWidget);
    api.readLogs = (_) async => [_log(3, 'fixture-new')];
    api.emit(RealtimeEvent(type: 'tool.log', log: _log(2, 'fixture-stale')));
    await tester.pump();
    pendingClear.complete();
    await tester.pumpAndSettle();
    expect(find.text('fixture-old'), findsNothing);
    expect(find.text('fixture-stale'), findsNothing);
    expect(find.text('fixture-new'), findsOneWidget);
    expect(find.text('已清空应用日志。'), findsOneWidget);
    expect(api.logReads, [LogSource.core, LogSource.app, LogSource.app]);
  });

  testWidgets('an old connection or source cannot commit a log confirmation', (
    tester,
  ) async {
    final first = _FakeApi()..readLogs = (_) async => [_log(1, 'first')];
    final second = _FakeApi()..readLogs = (_) async => [_log(1, 'second')];
    final session = DesktopSession(
      (endpoint, _) => endpoint.port == 8081 ? first : second,
    )..connectInitial('127.0.0.1:8081', null);
    try {
      session.goTo(DesktopPage.logs);
      await tester.pump();
      final old = session.connectionIdentity;
      expect(session.canClearLogs, isTrue);
      session.showLogs(LogSource.app);
      await tester.pump();
      expect(session.canClearLogs, isTrue);
      session.clearVisibleLogs(old, LogSource.core);
      await tester.pump();
      expect(first.clearedLogs, isEmpty);

      session.connectInitial('127.0.0.1:8082', null);
      await tester.pump();
      expect(session.canClearLogs, isTrue);
      session.clearVisibleLogs(old, LogSource.app);
      await tester.pump();
      expect(first.clearedLogs, isEmpty);
      expect(second.clearedLogs, isEmpty);
    } finally {
      session.dispose();
    }
  });

  testWidgets(
    'realtime disconnect polls only visible resources and reconnects',
    (tester) async {
      final api = _FakeApi();
      await tester.pumpWidget(_app(api));
      await tester.pumpAndSettle();
      api.emit(const RealtimeEvent(type: 'runtime.status'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(api.eventAttempts, 1);
      final runtimeReads = api.runtimeReads;
      await tester.pump(const Duration(seconds: 20));
      expect(api.runtimeReads, runtimeReads);

      api.disconnect();
      await tester.pump();
      api.runtime = _runtime('running');
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
      expect(find.text('运行中'), findsOneWidget);
      expect(api.eventAttempts, 2);
      expect(api.logReads, isEmpty);

      await _navigate(tester, '日志');
      expect(api.logReads, [LogSource.core]);
      api
        ..emit(const RealtimeEvent(type: 'runtime.status'))
        ..readLogs = (source) async => [_log(2, 'fallback log history')];
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.text('实时连接正常'), findsOneWidget);
      api.failEvents();
      await tester.pumpAndSettle();
      expect(find.text('实时连接已断开，正在重连…'), findsOneWidget);
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
      expect(api.eventAttempts, 3);
      expect(find.text('fallback log history'), findsOneWidget);
    },
  );

  testWidgets('hidden logs retain bounded entries without waking the panel', (
    tester,
  ) async {
    final api = _FakeApi();
    final session = DesktopSession((_, _) => api)
      ..connectInitial('127.0.0.1:8080', null)
      ..goTo(DesktopPage.logs);
    addTearDown(session.dispose);
    await tester.pump();
    api.emit(RealtimeEvent(type: 'core.log', log: _log(1, 'first')));
    await tester.pump();
    session.setWindowVisible(false);
    var updates = 0;
    session.addListener(() => updates++);
    for (var id = 2; id <= 1001; id++) {
      api.emit(RealtimeEvent(type: 'core.log', log: _log(id, 'entry')));
    }
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(updates, 0);
    session.setWindowVisible(true);
    expect(updates, 1);
    final logs = session.logs;
    expect(logs, hasLength(DesktopSession.logLimit));
    expect(logs.first.id, 1001);
    expect(session.logs, same(logs));
    api.emit(RealtimeEvent(type: 'core.log', log: _log(1002, 'restored')));
    await tester.pump();
    expect(session.logs.first.id, 1002);
    expect(logs.first.id, 1001);
  });

  testWidgets('hidden fallback coalesces snapshots and forgets old pages', (
    tester,
  ) async {
    final api = _FakeApi()..runtime = _runtime('running');
    final session = DesktopSession((_, _) => api)
      ..connectInitial('127.0.0.1:8080', null)
      ..goTo(DesktopPage.groups);
    addTearDown(session.dispose);
    await tester.pump();
    expect(api.groupReads, 1);
    session.setWindowVisible(false);
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(seconds: 10));
    }
    expect(api.runtimeReads, greaterThan(1));
    expect(api.groupReads, 1);
    session.setWindowVisible(true);
    await tester.pump();
    expect(api.groupReads, 2);
    session.setWindowVisible(false);
    await tester.pump(const Duration(seconds: 10));
    session.goTo(DesktopPage.logs);
    session.showLogs(LogSource.app);
    await tester.pump();
    await tester.pump(const Duration(seconds: 10));
    expect(api.logReads, isEmpty);
    session.setWindowVisible(true);
    await tester.pump();
    expect(api.logReads, [LogSource.app]);
    expect(api.groupReads, 2);
  });

  testWidgets('history and live buffers retain only the latest 200 entries', (
    tester,
  ) async {
    final pendingHistory = Completer<List<LogEntry>>();
    final api = _FakeApi()..readLogs = (source) => pendingHistory.future;
    final session = DesktopSession((_, _) => api)
      ..connectInitial('127.0.0.1:8080', null)
      ..goTo(DesktopPage.logs);
    try {
      await tester.pump();
      expect(api.logLimits, [DesktopSession.logLimit]);
      for (var id = 101; id <= 350; id++) {
        api.emit(RealtimeEvent(type: 'core.log', log: _log(id, 'entry $id')));
      }
      api.emit(RealtimeEvent(type: 'core.log', log: _log(350, 'x' * 16000)));
      await tester.pump();
      expect(session.logs.length, DesktopSession.logLimit);
      pendingHistory.complete([
        for (var id = 1; id <= 105; id++) _log(id, 'entry $id'),
      ]);
      await tester.pump(const Duration(milliseconds: 100));
      expect(session.logs.length, DesktopSession.logLimit);
      expect(session.logs.first.id, 350);
      expect(session.logs.first.message.length, 8192);
      expect(session.logs.first.message, endsWith('…'));
      expect(session.logs.last.id, 151);
    } finally {
      session.dispose();
    }
  });

  testWidgets(
    'narrow dark windows keep navigation and the settings dialog usable',
    (tester) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(350, 470);
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      await tester.pumpWidget(_app(_FakeApi()));
      await tester.pumpAndSettle();
      expect(find.byTooltip('展开导航'), findsOneWidget);
      expect(
        Theme.of(tester.element(find.byTooltip('展开导航'))).brightness,
        Brightness.dark,
      );
      await tester.tap(find.byTooltip('展开导航'));
      await tester.pumpAndSettle();
      final drawer = find.byType(Drawer);
      for (final label in ['订阅管理', '节点管理', '规则管理', 'DNS 管理', '配置生成', '设置']) {
        expect(
          find.descendant(of: drawer, matching: _byTooltip(label)),
          findsOneWidget,
        );
      }
      final advanced = find.byKey(const ValueKey('desktop-nav-advanced'));
      await tester.ensureVisible(advanced);
      await tester.tap(advanced);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('desktop-nav-nodeEntries')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('desktop-nav-sshHosts')),
        findsOneWidget,
      );
      for (final name in ['ackTier', 'aiWorkbench']) {
        final row = find.byKey(ValueKey('desktop-nav-$name'));
        expect(
          find.descendant(of: row, matching: find.text('Beta')),
          findsOneWidget,
        );
      }
      final logs = find.descendant(of: drawer, matching: _byTooltip('日志'));
      await tester.ensureVisible(logs);
      await tester.tap(logs);
      await tester.pumpAndSettle();
      expect(find.text('暂无核心日志'), findsOneWidget);
      expect(find.text('连接设置'), findsNothing);
      await _navigate(tester, '设置');
      await _openSettings(tester);
      expect(find.text('本机服务连接'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}

Future<void> _pickTheme(WidgetTester tester, String choice) async {
  await tester.tap(find.byKey(const ValueKey('theme-picker')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(ValueKey('theme-$choice')));
  await tester.pumpAndSettle();
}

Widget _app(
  _FakeApi api, {
  DesktopDisplayPreference? display,
  DesktopMotionPreference? motion,
  DashboardProbe probe = _offlineProbe,
}) => AckwrapDesktopApp(
  initialEndpoint: 'http://127.0.0.1:8080',
  apiFactory: (_, _) => api,
  probe: probe,
  motionPreference: motion,
  displayPreference: display,
);

Future<DashboardProbeReading> _offlineProbe(DashboardProbeTarget _) async =>
    (address: null, milliseconds: null, details: null);

Future<void> _openSettings(WidgetTester tester) async {
  await tester.tap(find.text('连接设置'));
  await tester.pumpAndSettle();
}

Future<void> _chooseCoreAction(WidgetTester tester, String label) async {
  final action = find.text(label).hitTestable();
  final more = find.byTooltip('更多核心操作');
  if (action.evaluate().isEmpty && more.evaluate().isNotEmpty) {
    await tester.tap(more);
    await tester.pumpAndSettle();
  }
  await tester.tap(action);
  await tester.pump();
}

Finder _byTooltip(String message) => find.byWidgetPredicate(
  (widget) =>
      (widget is Tooltip &&
          (widget.message ?? widget.richMessage?.toPlainText()) == message) ||
      (widget is RawTooltip && widget.semanticsTooltip == message),
);

Future<void> _navigate(WidgetTester tester, String label) async {
  final menu = find.byTooltip('展开导航');
  if (menu.evaluate().isNotEmpty) {
    await tester.tap(menu);
    await tester.pumpAndSettle();
  }
  final destination = _byTooltip(label).first;
  await tester.ensureVisible(destination);
  await tester.tap(destination);
  await tester.pumpAndSettle();
}

RuntimeInfo _runtime(String status, {String version = 'test-core-1'}) =>
    RuntimeInfo(
      status: status,
      version: version,
      coreMode: 'embedded',
      platform: 'windows',
      proxyPort: 7890,
      uptimeSeconds: 3600,
      coreUptimeSeconds: status == 'running' ? 123 : null,
    );

LogEntry _log(int id, String message) => LogEntry(
  id: id,
  time: DateTime.utc(2026, 11, 1, 0, 0, id),
  level: 'info',
  message: message,
);

class _PolicyLibraryApi extends _FakeApi implements LibraryApi {
  bool failGroups = false;

  @override
  Future<DesktopNodePage> listNodes({
    String keyword = '',
    int offset = 0,
    int limit = 50,
  }) async => const DesktopNodePage(items: [], total: 0);

  @override
  Future<List<ProxyGroup>> getGroups() async {
    if (failGroups) throw StateError('fixture failure');
    return super.getGroups();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeApi implements DesktopApi {
  RuntimeInfo runtime = _runtime('stopped');
  ConfigInfo config = const ConfigInfo(
    hasConfig: true,
    fileName: 'active.json',
  );
  List<ProxyGroup> groups = [];

  Future<RuntimeInfo> Function()? readRuntime;
  Future<void> Function(CoreAction)? writeCore;
  Future<List<LogEntry>> Function(LogSource)? readLogs;
  Future<void> Function(LogSource)? writeClear;
  Future<int> Function(String)? readProxyDelay;
  Future<Map<String, int>> Function(String)? readGroupDelay;

  final coreWrites = <CoreAction>[];
  Completer<void>? selection;
  final proxyWrites = <({String group, String member})>[];
  final proxyDelayTests = <String>[];
  final groupDelayTests = <String>[];
  final logReads = <LogSource>[];
  final clearedLogs = <LogSource>[];
  final logLimits = <int>[];
  final _streams = <StreamController<RealtimeEvent>>[];
  int runtimeReads = 0;
  int configReads = 0;
  int groupReads = 0;
  bool closed = false;

  int get eventAttempts => _streams.length;

  void emit(RealtimeEvent event) => _streams.last.add(event);

  void disconnect() => unawaited(_streams.last.close());

  void failEvents() =>
      _streams.last.addError(const ApiException('socket failed'));

  @override
  Future<RuntimeInfo> getRuntime() async {
    runtimeReads++;
    return readRuntime == null ? runtime : await readRuntime!();
  }

  @override
  Future<ConfigInfo> getConfig() async {
    configReads++;
    return config;
  }

  @override
  Future<void> runCoreAction(CoreAction action) async {
    coreWrites.add(action);
    await writeCore?.call(action);
  }

  @override
  Future<List<ProxyGroup>> getGroups() async {
    groupReads++;
    return groups;
  }

  @override
  Future<void> selectProxy(String group, String member) async {
    proxyWrites.add((group: group, member: member));
    if (selection case final pending?) await pending.future;
    groups = [
      for (final item in groups)
        if (item.name == group)
          item.copyWith(selected: member)
        else
          item,
    ];
  }

  @override
  Future<int> testProxyDelay(String name, {int timeoutMs = 5000}) async {
    proxyDelayTests.add(name);
    if (readProxyDelay case final read?) return read(name);
    return 88;
  }

  @override
  Future<Map<String, int>> testGroupDelay(
    String group, {
    int timeoutMs = 6000,
  }) async {
    groupDelayTests.add(group);
    if (readGroupDelay case final read?) return read(group);
    final target = groups.where((item) => item.name == group).firstOrNull;
    return {
      for (final member in target?.members ?? const <String>[]) member: 95,
    };
  }

  @override
  Future<List<LogEntry>> getLogs(LogSource source, {int limit = 200}) async {
    logReads.add(source);
    logLimits.add(limit);
    return readLogs == null ? [] : await readLogs!(source);
  }

  @override
  Future<void> clearLogs(LogSource source) async {
    clearedLogs.add(source);
    await writeClear?.call(source);
  }

  @override
  Stream<RealtimeEvent> events({LogSource? Function()? logSource}) {
    final controller = StreamController<RealtimeEvent>();
    _streams.add(controller);
    return controller.stream;
  }

  @override
  void close() {
    closed = true;
    for (final stream in _streams) {
      if (!stream.isClosed) unawaited(stream.close());
    }
  }
}

class _DashboardFakeApi extends _FakeApi
    implements DashboardApi, ModeSettingsApi {
  final streams = <StreamController<TrafficSample>>[];
  final modeWrites = <(ManagedMode, String)>[];
  int canceled = 0;
  int activityReads = 0;
  int usageReads = 0;
  String inbound = 'mixed';
  String proxy = 'rule';
  ApiException? inboundError;
  DashboardUsage usage = const DashboardUsage(
    monthlyBytes: 2 * 1024 * 1024,
    subscriptionBytes: null,
    expiredCount: 1,
    nextExpiry: null,
    recordingError: false,
  );
  DashboardConnections connections = const DashboardConnections(
    activeCount: 0,
    uploadBytes: 0,
    downloadBytes: 0,
    memoryBytes: 0,
    flows: [],
  );

  @override
  Future<String> getInboundMode() async => inbound;

  @override
  Future<String> getProxyMode() async => proxy;

  @override
  Future<void> setInboundMode(String mode) async {
    modeWrites.add((ManagedMode.inbound, mode));
    if (inboundError case final error?) throw error;
    inbound = mode;
  }

  @override
  Future<void> setProxyMode(String mode) async {
    modeWrites.add((ManagedMode.proxy, mode));
    proxy = mode;
  }

  @override
  Future<DashboardUsage> getUsage() async {
    usageReads++;
    return usage;
  }

  @override
  Future<DashboardConnections> getConnections() async {
    activityReads++;
    return connections;
  }

  @override
  Stream<TrafficSample> traffic() {
    final stream = StreamController<TrafficSample>(
      onCancel: () {
        canceled++;
      },
    );
    streams.add(stream);
    return stream.stream;
  }

  @override
  void close() {
    for (final stream in streams) {
      if (!stream.isClosed) unawaited(stream.close());
    }
    super.close();
  }
}

class _ReviewApi extends _FakeApi implements WorkspaceTransport {
  Map<String, dynamic>? remote;
  bool conflict = false;
  int reads = 0;
  final approvals = <String>[];
  @override
  WorkspaceRequest get workspaceRequest => (method, path, {query, body}) async {
    if (path.join('/') == 'config/reconcile' && method == 'GET') {
      reads++;
      return remote ?? <String, dynamic>{'status': 'idle'};
    }
    if (path.join('/') == 'config/reconcile' && method == 'POST') {
      approvals.add(body!['revision']! as String);
      if (conflict) {
        emit(
          const RealtimeEvent(
            type: 'config.reconcile',
            reconcile: {'status': 'started'},
          ),
        );
        await Future<void>.delayed(Duration.zero);
        throw const ApiException('conflict', statusCode: 409);
      }
      return <String, dynamic>{'status': 'succeeded'};
    }
    throw UnsupportedError('unexpected request');
  };
  @override
  WorkspaceManagementCall get managementCall =>
      (route, {body}) async => throw UnsupportedError('unexpected route');
}
