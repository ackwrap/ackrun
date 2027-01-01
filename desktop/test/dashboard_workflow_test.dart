import 'dart:convert';
import 'dart:io';

import 'package:ackwrap_desktop/dashboard_probe_api.dart';
import 'package:ackwrap_desktop/desktop_app.dart';
import 'package:ackwrap_desktop/desktop_preferences.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  testWidgets('Mixed and update actions use the local API in either layout', (
    tester,
  ) async {
    final copied = <Object?>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied.add(call.arguments);
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await _withDashboard(tester, (fixture) async {
      final modes = find.byType(AckwrapModeGroup);
      await _waitFor(
        tester,
        () => tester
            .widgetList<AckwrapModeGroup>(modes)
            .any((group) => group.value == 'mixed'),
        'Mixed 认证就绪',
      );
      expect(fixture.writes, isEmpty);
      expect(fixture.calls, isNot(contains('GET settings/mixed-inbound')));
      expect(find.text('Mixed 认证'), findsNothing);
      Future<void> openMixed() async {
        await _tap(tester, find.byTooltip('更多核心操作'));
        await _tap(tester, find.text('Mixed 认证'));
        await _until(tester, 'HTTP / SOCKS 代理认证 · 未配置');
      }

      await openMixed();
      final username = _key('mixed-username');
      final password = _key('mixed-password');
      expect(tester.widget<TextField>(password).obscureText, isTrue);
      await tester.enterText(username, ' fixture-user ');
      await _tap(tester, _key('mixed-save'));
      expect(find.text('用户名和密码须同时填写或同时清空。'), findsOneWidget);
      expect(fixture.writes, isEmpty);
      await _tap(tester, find.text('关闭'));

      await openMixed();
      expect(tester.widget<TextField>(username).controller!.text, isEmpty);
      await tester.enterText(username, ' fixture-user ');
      await tester.enterText(password, 'synthetic:@credential');
      await _tap(tester, _key('mixed-save'));
      await _until(tester, 'Mixed 认证已保存并读回。');
      expect(
        fixture.calls.where((call) => call.endsWith('settings/mixed-inbound')),
        [
          'GET settings/mixed-inbound',
          'GET settings/mixed-inbound',
          'PUT settings/mixed-inbound',
          'GET settings/mixed-inbound',
        ],
      );
      expect(tester.widget<TextField>(password).obscureText, isTrue);
      await _tap(tester, find.text('复制代理地址'));
      expect(copied, [
        {
          'text':
              'http://fixture-user:synthetic%3A%40credential@127.0.0.1:7890',
        },
      ]);

      fixture.rejectAuth = true;
      await tester.enterText(password, 'synthetic-rejected');
      await _tap(tester, _key('mixed-save'));
      await _until(tester, '未能确认 Mixed 认证已保存，请重新加载核对后再修改。');
      expect(
        tester.widget<AckwrapActionButton>(_key('mixed-save')).onPressed,
        isNull,
      );
      expect(find.textContaining(_private), findsNothing);
      await _tap(tester, find.text('重新加载'));
      await _until(tester, 'HTTP / SOCKS 代理认证 · 已配置');
      expect(
        tester.widget<TextField>(password).controller!.text,
        'synthetic:@credential',
      );
      expect(fixture.writes, [
        'PUT settings/mixed-inbound',
        'PUT settings/mixed-inbound',
      ]);
      await _tap(tester, find.text('关闭'));

      tester.view.physicalSize = const Size(480, 800);
      await tester.pumpAndSettle();
      await _tap(tester, find.byTooltip('更多核心操作'));
      await _tap(tester, find.text('检查更新'));
      await _until(tester, 'v1.2.4');
      expect(
        fixture.calls.where((call) => call == 'GET app/update'),
        hasLength(1),
      );
      expect(fixture.writes, everyElement('PUT settings/mixed-inbound'));
    });
  });

  testWidgets('IP and access probes refresh automatically while visible', (
    tester,
  ) async {
    await _withDashboard(tester, (fixture) async {
      const ipTargets = ['ipv4', 'ipv6', 'geoip', 'ident'];
      const accessTargets = ['baidu', 'chatgpt', 'github', 'youtube'];
      final flags = find.byType(AckwrapCountryFlag);
      final summary = find.text('合成国家 · 合成城市 · 合成运营商');
      final primary = _key('dashboard-primary-ip');
      final secondary = _key('dashboard-secondary-ipv6');
      final actions = find.byWidgetPredicate(
        (widget) =>
            widget is AckwrapIconAction &&
            (widget.label == '刷新 IP 地址' || widget.label == '执行访问检查'),
      );
      Future<void> finishProbes(int count) => _waitFor(
        tester,
        () =>
            fixture.probes.length >= count &&
            tester
                .widgetList<AckwrapIconAction>(actions)
                .every((action) => action.onPressed != null),
        '$count probes finished',
      );

      await _until(tester, '已停止');
      expect(fixture.probes, isEmpty);
      await tester.pump(const Duration(milliseconds: 1200));
      await finishProbes(8);
      expect(fixture.probes, unorderedEquals([...ipTargets, ...accessTargets]));
      expect(tester.widget<Text>(primary).data, '203.0.113.24');
      expect(tester.widget<Text>(secondary).data, contains('2001:db8::24'));
      expect(find.byTooltip('IPv6：2001:db8::24，点击复制 IP'), findsOneWidget);
      expect(find.byTooltip('IDENT.ME：获取失败'), findsOneWidget);
      expect(find.text('不可达'), findsOneWidget);
      expect(find.textContaining(RegExp(r'^\d+ ms$')), findsNWidgets(3));
      expect(flags, findsOneWidget);
      expect(summary, findsOneWidget);

      tester.view.physicalSize = const Size(440, 840);
      await tester.pumpAndSettle();
      expect(fixture.probes, hasLength(8));
      expect(secondary, findsOneWidget);
      fixture.ipv4 = '203.0.113.25';
      fixture.ipv6 = '';
      await _tap(tester, find.byTooltip('刷新 IP 地址'));
      await finishProbes(12);
      expect(fixture.probes.skip(8), unorderedEquals(ipTargets));
      expect(tester.widget<Text>(primary).data, '203.0.113.25');
      expect(secondary, findsNothing);
      expect(flags, findsNothing);
      expect(summary, findsNothing);

      await _tap(tester, find.byTooltip('执行访问检查'));
      await finishProbes(16);
      expect(fixture.probes.skip(12), unorderedEquals(accessTargets));

      fixture.ipv4 = '203.0.113.26';
      await tester.pump(const Duration(minutes: 1));
      await finishProbes(24);
      expect(
        fixture.probes.skip(16),
        unorderedEquals([...ipTargets, ...accessTargets]),
      );
      expect(tester.widget<Text>(primary).data, '203.0.113.26');

      final binding = tester.binding;
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump(const Duration(minutes: 2));
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      expect(fixture.probes, hasLength(24));
      fixture.geoUnavailable = true;
      await tester.pump(const Duration(milliseconds: 1200));
      await finishProbes(33);
      expect(
        fixture.probes.skip(24),
        unorderedEquals([...ipTargets, ...accessTargets, 'ipSb']),
      );
      expect(flags, findsNothing);
      expect(find.byTooltip('IP.SB：203.0.113.24，点击复制 IP'), findsOneWidget);
      expect(tester.widget<Text>(primary).data, '203.0.113.26');
      expect(fixture.writes, isEmpty);
    });
  });

  testWidgets(
    'default config uses one guarded write and reads back the selected file',
    (tester) async {
      await _withDashboard(tester, (fixture) async {
        await _until(tester, '等待配置');
        await _until(tester, '生成默认配置');
        await _tap(tester, find.text('生成默认配置'));
        await _tap(tester, find.text('取消'));
        expect(fixture.writes, isEmpty);

        await _tap(tester, find.text('生成默认配置'));
        fixture.active = 'concurrent-fixture.json';
        await _tap(tester, find.text('确认生成'));
        await _until(tester, '服务状态已变化，请刷新后重试。');
        expect(fixture.writes, isEmpty);
        expect(find.text('生成默认配置'), findsNothing);

        fixture.active = null;
        await _tap(tester, find.byTooltip('刷新控制面板'));
        await _until(tester, '生成默认配置');
        await _tap(tester, find.text('生成默认配置'));
        await _tap(tester, find.text('确认生成'));
        await _until(tester, '默认配置已生成并选用，未启动核心。');
        expect(fixture.active, 'config.json');
        expect(find.text('已停止'), findsOneWidget);
        expect(fixture.writes, ['POST config/default']);
        final write = fixture.calls.indexOf(fixture.writes.single);
        expect(fixture.calls[write - 1], 'GET config/status');
        expect(fixture.calls.skip(write + 1), contains('GET config/status'));
      }, noConfig: true);
    },
  );

  testWidgets('IP card checkup button opens dialog and shows checkup results', (
    tester,
  ) async {
    await _withDashboard(tester, (fixture) async {
      await _waitFor(
        tester,
        () => _key('overview-ip-checkup-button').evaluate().isNotEmpty,
        'IP 卡片体检按钮就绪',
      );
      await _tap(tester, _key('overview-ip-checkup-button'));
      await _until(tester, '网络防漏体检');
      await _until(tester, '核心与本机出口一致，未发现明显泄露');
      expect(find.text('1.1.1.1 · US'), findsOneWidget);
      expect(find.text('Claude API'), findsOneWidget);
      expect(fixture.calls, contains('POST runtime/network-checkup'));
      await _tap(tester, find.byTooltip('关闭'));
    });
  });

  testWidgets('narrow checkup handles IPv6 mismatch, missing DNS and retry', (
    tester,
  ) async {
    await _withDashboard(tester, (fixture) async {
      tester.view.physicalSize = const Size(620, 800);
      await tester.pump();
      await _waitFor(
        tester,
        () => _key('overview-ip-checkup-button').evaluate().isNotEmpty,
        'IP 卡片体检按钮就绪',
      );
      fixture.hostIPv6 = '2001:db8::99';
      await _tap(tester, _key('overview-ip-checkup-button'));
      await _until(tester, 'IPv6 出口不一致，请检查 IPv6 路由');
      fixture.hostIPv6 = fixture.ipv6;
      fixture.dnsFailed = true;
      await _tap(tester, find.text('重新体检'));
      await _until(tester, 'DNS 检测失败');
      await _until(tester, '未能获取完整结果，请稍后重试');
      fixture.checkupFailed = true;
      await _tap(tester, find.text('重新体检'));
      await _until(tester, '后端体检请求失败');
      await _until(tester, '未能获取完整结果，请稍后重试');
      expect(find.textContaining(_private), findsNothing);
      fixture.checkupFailed = fixture.dnsFailed = false;
      await _tap(tester, find.text('重新体检'));
      await _until(tester, '核心与本机出口一致，未发现明显泄露');
      await _tap(tester, find.byTooltip('关闭'));
    });
  });

  testWidgets('checkup flags IPv4-only proxy IPv6 leak and timeout errors', (
    tester,
  ) async {
    await _withDashboard(tester, (fixture) async {
      await _waitFor(
        tester,
        () => _key('overview-ip-checkup-button').evaluate().isNotEmpty,
        'IP 卡片体检按钮就绪',
      );
      fixture.hostIPv6 = '';
      fixture.ipv6Error = 'request_failed';
      await _tap(tester, _key('overview-ip-checkup-button'));
      await _until(tester, 'IPv6 出口不一致，请检查 IPv6 路由');
      await _until(tester, 'IPv6 探测失败');
      fixture.ipv6 = '';
      fixture.ipv6Error = 'network_unreachable';
      await _tap(tester, find.text('重新体检'));
      await _until(tester, '核心与本机出口一致，未发现明显泄露');
      await _until(tester, 'IPv6 网络不可达');
      fixture.probePath = 'direct';
      fixture.ipv6Error = 'timeout';
      await _tap(tester, find.text('重新体检'));
      await _until(tester, '核心与本机出口一致，未发现明显泄露');
      fixture.probePath = 'core_default';
      fixture.sameDirectIPv4 = true;
      await _tap(tester, find.text('重新体检'));
      await _until(tester, '核心与系统出口 IPv4 相同，请核对节点与规则');
      fixture.sameDirectIPv4 = false;
      fixture.ipv6 = '2001:db8::24';
      fixture.ipv6Error = 'unsupported_address_family';
      await _tap(tester, find.text('重新体检'));
      await _until(tester, 'IPv6 出口不一致，请检查 IPv6 路由');
      expect(find.text('2001:db8::24'), findsOneWidget);

      fixture.checkupTimedOut = true;
      await _tap(tester, find.text('重新体检'));
      await _until(tester, '后端检测超时，请稍后重试。');
      await _until(tester, '未能获取完整结果，请稍后重试');
      await _tap(tester, find.byTooltip('关闭'));
    });
  });

  testWidgets(
    'Traffic insights keeps the underlying list and stops polling on close',
    (tester) async {
      await _withDashboard(tester, (fixture) async {
        await _until(tester, '最近请求');
        await _tap(tester, find.text('最近请求'));
        await _tap(tester, find.byTooltip('搜索连接'));
        await tester.enterText(find.byType(TextField), 'list-query');
        expect(fixture.insightQueries, isEmpty);

        fixture.insightsFailed = true;
        await _tap(tester, _key('open-traffic-insights'));
        await _until(tester, '流量聚合暂不可用');
        expect(fixture.insightQueries.single, isNot(contains('search')));
        expect(
          tester.getSize(_key('traffic-insights-dialog')).width,
          greaterThan(900),
        );
        fixture.insightsFailed = false;
        await _tap(tester, find.byTooltip('刷新聚合'));
        await _until(tester, 'api.example.com');
        await tester.enterText(_key('traffic-insights-search'), 'cdn');
        await tester.pump(const Duration(milliseconds: 250));
        await _waitFor(
          tester,
          () => fixture.insightQueries.last['search'] == 'cdn',
          'independent query',
        );
        final beforeHide = fixture.insightQueries.length;
        final binding = tester.binding;
        binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        await tester.pump(const Duration(seconds: 9));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        expect(fixture.insightQueries, hasLength(beforeHide));
        binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await _waitFor(
          tester,
          () => fixture.insightQueries.length > beforeHide,
          'restore traffic insights',
        );
        expect(fixture.insightQueries, hasLength(beforeHide + 1));
        expect(fixture.insightQueries.last['search'], 'cdn');
        await _tap(tester, find.byTooltip('关闭'));
        expect(_key('traffic-insights-dialog'), findsNothing);
        expect(find.text('list-query'), findsOneWidget);
        expect(find.textContaining('仅记录本页观测到的最近'), findsOneWidget);
        final reads = fixture.insightQueries.length;
        await tester.pump(const Duration(seconds: 5));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        expect(fixture.insightQueries, hasLength(reads));
      }, running: true);
    },
  );

  testWidgets(
    'Legacy service keeps quick rule as draft and gives manual instructions',
    (tester) async {
      await _withDashboard(
        tester,
        (fixture) async {
          await _until(tester, '流量聚合');
          await _tap(tester, find.text('流量聚合'));
          await _until(tester, 'api.example.com');
          await _tap(tester, _key('insight-quick-rule-api.example.com'));
          await _until(tester, '仅保存规则');
          await _tap(tester, _key('quick-rule-submit'));
          await _until(tester, '已保存。未检测到自动应用支持，请手动生成、保存并重载配置。');
          expect(fixture.writes, ['POST rules']);
        },
        running: true,
        legacy: true,
      );
    },
  );

  testWidgets(
    'Phone traffic insights shows totals and opens details before quick rules',
    (tester) async {
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await _withDashboard(
        tester,
        (fixture) async {
          await _until(tester, '流量聚合');
          await _tap(tester, _key('open-traffic-insights'));
          await _until(tester, 'api.example.com');
          tester.view.physicalSize = const Size(390, 844);
          await tester.pumpAndSettle();

          final dialog = _key('traffic-insights-dialog');
          final row = _key('insight-row-api.example.com');
          const rule = 'domain_suffix=[example.com] => route(proxy)';
          expect(tester.getSize(dialog).width, 390);
          expect(
            find.descendant(of: row, matching: find.textContaining('3 条连接')),
            findsOneWidget,
          );
          final dimensionBox = tester.getRect(
            find.descendant(
              of: dialog,
              matching: find.byType(AckwrapSelect<String>),
            ),
          );
          final searchBox = tester.getRect(_key('traffic-insights-search'));
          expect(dimensionBox.center.dy, closeTo(searchBox.center.dy, 1));
          expect(dimensionBox.height, closeTo(searchBox.height, 1));
          expect(
            find
                .descendant(of: row, matching: find.text('5.86 KB'))
                .hitTestable(),
            findsOneWidget,
          );
          expect(
            find.descendant(of: dialog, matching: find.text(rule)),
            findsNothing,
          );
          expect(
            find.descendant(of: dialog, matching: find.text('HK-01')),
            findsNothing,
          );

          await _tap(
            tester,
            find.descendant(of: dialog, matching: find.text('代理')).first,
          );
          await _waitFor(
            tester,
            () => fixture.insightQueries.last['direction'] == 'proxy',
            'proxy traffic filter',
          );
          await _tap(tester, find.text('按域名'));
          await _tap(tester, find.text('按来源'));
          await _waitFor(
            tester,
            () => fixture.insightQueries.last['dimension'] == 'source',
            'group traffic by source',
          );
          expect(fixture.insightQueries.last['direction'], 'proxy');
          await _until(tester, 'api.example.com');
          tester.view.physicalSize = const Size(340, 760);
          tester.platformDispatcher.textScaleFactorTestValue = 1.3;
          await tester.pumpAndSettle();
          await _tap(tester, row);
          final details = _key('traffic-insight-details');
          expect(
            find.descendant(of: details, matching: find.text('4.69 KB')),
            findsOneWidget,
          );
          expect(
            find.descendant(of: details, matching: find.text('1.17 KB')),
            findsOneWidget,
          );
          expect(
            find.descendant(of: details, matching: find.textContaining(rule)),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: details,
              matching: find.textContaining('HK-01'),
            ),
            findsWidgets,
          );
          await _tap(tester, _key('insight-quick-rule-api.example.com'));
          await _until(tester, '快速新增分流规则');
          await tester.pumpAndSettle();
          expect(details, findsNothing);
          expect(
            tester.widget<TextField>(_key('quick-rule-value')).controller!.text,
            'api.example.com',
          );
        },
        running: true,
        mobile: true,
      );
    },
  );

  testWidgets(
    'Traffic insights saves once and delegates automatic publication to the service',
    (tester) async {
      await _withDashboard(tester, (fixture) async {
        await _until(tester, '流量聚合');
        await _tap(tester, find.text('流量聚合'));
        await _until(tester, 'api.example.com');
        expect(
          find.text('domain_suffix=[example.com] => route(proxy)'),
          findsOneWidget,
        );

        await _tap(tester, _key('insight-quick-rule-api.example.com'));
        await _until(tester, '快速新增分流规则');
        expect(
          tester.widget<TextField>(_key('quick-rule-value')).controller!.text,
          'api.example.com',
        );
        expect(
          tester.widget<TextField>(_key('quick-rule-name')).controller!.text,
          '直连 api.example.com',
        );

        await _tap(tester, _key('quick-rule-submit'));
        await _until(tester, '规则「直连 api.example.com」已保存，将自动应用。');
        expect(fixture.createdRules, hasLength(1));
        expect(fixture.createdRules.single['rule_type'], 'domain');
        expect(fixture.createdRules.single['values'], ['api.example.com']);
        expect(fixture.createdRules.single['outbound'], 'direct');
        expect(fixture.createdRules.single['priority'], 1);
        expect(fixture.writes, ['POST rules']);

        await _tap(tester, find.byTooltip('清空聚合记录'));
        await _until(tester, '暂无聚合流量记录');
        expect(fixture.writes.last, 'DELETE runtime/traffic-insights');
      }, running: true);
    },
  );

  testWidgets(
    'Quick rule uses the resolved direction rather than the exit label',
    (tester) async {
      await _withDashboard(tester, (fixture) async {
        fixture.matchDirection = 'direct';
        await _tap(tester, _key('open-traffic-insights'));
        await _until(tester, 'api.example.com');
        await _tap(tester, _key('insight-quick-rule-api.example.com'));
        await _tap(tester, _key('quick-rule-submit'));
        await _waitFor(tester, () => fixture.createdRules.isNotEmpty, 'rule');
        expect(fixture.createdRules.single['outbound'], 'proxy');
        expect(fixture.createdRules.single['enabled'], isFalse);
        expect(fixture.writes, ['POST rules']);
      }, running: true);
    },
  );

  testWidgets('Quick rule retry stays bound to its original connection', (
    tester,
  ) async {
    await _withDashboard(tester, (fixture) async {
      final session = tester
          .widget<AckwrapWorkspace>(find.byType(AckwrapWorkspace))
          .session;
      fixture.createRuleFailed = true;
      await _tap(tester, _key('open-traffic-insights'));
      await _until(tester, 'api.example.com');
      await _tap(tester, _key('insight-quick-rule-api.example.com'));
      await _tap(tester, _key('quick-rule-submit'));
      await _until(tester, '操作未完成，请刷新后重试。');

      final other = _DashboardFixture('other.json', running: true);
      final server = (await tester.runAsync(() async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        server.listen(other.handle);
        return server;
      }))!;
      addTearDown(() => server.close(force: true));
      session.connect(Uri.parse('http://127.0.0.1:${server.port}'), _token);
      await _waitFor(tester, () => session.isOnline, 'new connection');
      await _tap(tester, _key('quick-rule-submit'));
      await _until(tester, '连接已变化，请关闭窗口后重试。');
      expect(other.writes, isEmpty);
      expect(fixture.writes, ['POST rules']);
    }, running: true);
  });

  testWidgets('Narrow traffic insights saves unbound proxy rules disabled', (
    tester,
  ) async {
    await _withDashboard(tester, (fixture) async {
      tester.view.physicalSize = const Size(620, 800);
      await tester.pump();
      await _until(tester, '流量聚合');
      await _tap(tester, find.text('流量聚合'));
      await _until(tester, 'api.example.com');
      await _tap(tester, _key('insight-quick-rule-api.example.com'));
      await _until(tester, '快速新增分流规则');
      final dialog = find.byType(AlertDialog);
      await _tap(
        tester,
        find.descendant(of: dialog, matching: find.text('进程名称')),
      );
      await _tap(
        tester,
        find.descendant(of: dialog, matching: find.text('代理')),
      );
      await _until(tester, '仅保存规则');
      await _tap(tester, _key('quick-rule-submit'));
      await _until(tester, '已保存代理规则草稿，请到分流规则绑定策略后启用。');
      expect(fixture.createdRules.single['rule_type'], 'process_name');
      expect(fixture.createdRules.single['values'], ['chrome.exe']);
      expect(fixture.createdRules.single['enabled'], false);
      expect(fixture.writes, ['POST rules']);
    }, running: true);
  });

  testWidgets(
    'Quick rule and traffic insights redact raw errors, show modal toast, and scale at 340px 1.3x',
    (tester) async {
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await _withDashboard(tester, (fixture) async {
        await _waitFor(
          tester,
          () => _key('overview-ip-checkup-button').evaluate().isNotEmpty,
          'IP 卡片体检按钮就绪',
        );
        await _waitFor(
          tester,
          () => tester
              .widget<AckwrapWorkspace>(find.byType(AckwrapWorkspace))
              .session
              .supportsAutoApply,
          'auto-apply capability available before resizing',
        );
        tester.view.physicalSize = const Size(340, 760);
        await tester.pumpAndSettle();

        await _tap(tester, _key('overview-ip-checkup-button'));
        await _until(tester, '网络防漏体检');
        tester.platformDispatcher.textScaleFactorTestValue = 1.3;
        await tester.pumpAndSettle();
        final checkupDialog = tester.widget<AlertDialog>(
          find.byType(AlertDialog),
        );
        expect(
          checkupDialog.insetPadding,
          const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
        );
        expect(tester.takeException(), isNull);
        tester.platformDispatcher.clearTextScaleFactorTestValue();
        await tester.pumpAndSettle();
        await _tap(tester, find.byTooltip('关闭'));

        fixture.clearInsightsFailed = true;
        fixture.createRuleFailed = true;
        await _tap(tester, _key('open-traffic-insights'));
        await _until(tester, 'api.example.com');
        await _tap(tester, find.byTooltip('清空聚合记录'));
        await _until(tester, '操作未完成，请刷新后重试。');
        expect(find.textContaining(_private), findsNothing);

        await _tap(tester, _key('insight-quick-rule-api.example.com'));
        await _until(tester, '快速新增分流规则');
        tester.platformDispatcher.textScaleFactorTestValue = 1.3;
        await tester.pumpAndSettle();
        final quickRuleDialog = tester.widget<AlertDialog>(
          find.byType(AlertDialog),
        );
        expect(
          quickRuleDialog.insetPadding,
          const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
        );
        expect(tester.takeException(), isNull);
        await _tap(tester, _key('quick-rule-submit'));
        await _until(tester, '操作未完成，请刷新后重试。');
        expect(find.textContaining(_private), findsNothing);

        await _waitFor(
          tester,
          () =>
              fixture.writes.contains('POST rules') &&
              tester
                      .widget<FilledButton>(_key('quick-rule-submit'))
                      .onPressed !=
                  null,
          'first submission failed and unlocked',
        );
        fixture.createRuleFailed = false;
        await _tap(tester, _key('quick-rule-submit'));
        await _waitFor(
          tester,
          () => fixture.createdRules.length == 1,
          'retry reached API',
        );
        expect(find.textContaining('未检测到自动应用支持'), findsNothing);
        await _until(tester, '规则「直连 api.example.com」已保存，将自动应用。');
        expect(fixture.createdRules, hasLength(1));
      }, running: true);
    },
  );
}

const _token = 'synthetic-dashboard-token';
const _private = 'private synthetic server detail';

class _PhoneDisplay extends DesktopDisplayPreference {
  _PhoneDisplay() : super(null);

  @override
  AckwrapDensity get density => AckwrapDensity.mobile;
}

Future<void> _withDashboard(
  WidgetTester tester,
  Future<void> Function(_DashboardFixture) scenario, {
  bool noConfig = false,
  bool legacy = false,
  bool running = false,
  bool mobile = false,
}) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = const Size(1500, 950);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final fixture = _DashboardFixture(
    noConfig ? null : 'primary.json',
    running: running,
  )..legacy = legacy;
  final server = (await tester.runAsync(() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(fixture.handle);
    return server;
  }))!;
  final endpoint = Uri(scheme: 'http', host: '127.0.0.1', port: server.port);
  try {
    await tester.pumpWidget(
      AckwrapDesktopApp(
        initialEndpoint: endpoint.toString(),
        initialToken: _token,
        displayPreference: mobile ? _PhoneDisplay() : null,
        probe: DashboardProbeApi(
          uriFor: (target) => endpoint.replace(path: '/probe/${target.name}'),
        ).run,
      ),
    );
    await scenario(fixture);
    expect(fixture.unexpected, isEmpty);
    expect(tester.takeException(), isNull);
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      await server.close(force: true);
    });
    await tester.pump(const Duration(seconds: 7));
  }
}

Finder _key(String value) => find.byKey(ValueKey(value));

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 250));
}

Future<void> _until(WidgetTester tester, String text) =>
    _waitFor(tester, () => find.text(text).evaluate().isNotEmpty, text);

Future<void> _waitFor(
  WidgetTester tester,
  bool Function() done,
  String label,
) async {
  for (var i = 0; i < 120; i++) {
    await tester.pump(const Duration(milliseconds: 16));
    if (done()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 8)),
    );
  }
  fail('Expected dashboard state did not appear: $label');
}

class _DashboardFixture {
  _DashboardFixture(this.active, {this.running = false});
  bool legacy = false;

  String? active;
  bool running;
  bool insightsCleared = false;
  bool insightsFailed = false;
  bool clearInsightsFailed = false;
  bool createRuleFailed = false;
  String matchDirection = 'proxy';
  final insightQueries = <Map<String, String>>[];
  bool generateFailed = false;
  String generateError = 'fixture-validation';
  final createdRules = <Map<String, Object?>>[];
  var ipv4 = '203.0.113.24';
  var ipv6 = '2001:db8::24';
  var hostIPv6 = '2001:db8::24';
  var ipv6Error = '';
  var probePath = 'core_default';
  bool sameDirectIPv4 = false;
  bool dnsFailed = false;
  bool checkupFailed = false;
  bool checkupTimedOut = false;
  bool geoUnavailable = false;
  bool rejectAuth = false;
  var _auth = <String, Object?>{'username': '', 'password': ''};
  final calls = <String>[], writes = <String>[], probes = <String>[];
  final unexpected = <String>[];

  String get _status =>
      active == null ? 'no_config' : (running ? 'running' : 'stopped');

  Future<void> handle(HttpRequest request) async {
    final path = request.uri.path;
    if (path.startsWith('/probe/')) {
      await _probe(request, path.substring(7));
      return;
    }
    if (!path.startsWith('/api/v1/') ||
        request.headers.value(HttpHeaders.authorizationHeader) !=
            'Bearer $_token') {
      unexpected.add('Unexpected management path or auth');
      await _json(request, {}, status: 401);
      return;
    }
    final route = path.substring(8);
    final call = '${request.method} $route';
    calls.add(call);
    if (request.method != 'GET') writes.add(call);
    switch (call) {
      case 'GET realtime/ws':
        await _json(request, {}, status: 503);
      case 'GET runtime':
        await _json(request, {
          'core_mode': 'embedded',
          'status': _status,
          'platform': 'windows',
          'version': 'fixture-core',
          'proxy_port': 7890,
        });
      case 'GET config/reconcile':
        await _json(request, {'status': 'idle'}, status: legacy ? 404 : 200);
      case 'GET config/status':
        await _json(request, {
          'has_config': active != null,
          'file_name': active,
        });
      case 'GET runtime/summary':
        await _json(request, {
          'monthly_traffic': {'upload_bytes': 0, 'download_bytes': 0},
          'subscription_count': 0,
          'subscription_total_bytes': 0,
          'traffic_reported_count': 0,
          'expired_subscription_count': 0,
        });
      case 'GET settings/proxy-mode':
        await _json(request, {'mode': 'rule'});
      case 'GET settings/inbound-mode':
        await _json(request, {'mode': 'mixed'});
      case 'GET settings/mixed-inbound':
        await _json(request, _auth);
      case 'PUT settings/mixed-inbound':
        final body = jsonDecode(
          await utf8.decoder.bind(request).join(),
        ) as Map<String, Object?>;
        if (rejectAuth) {
          await _json(request, {
            'error': {'message': _private},
          }, status: 500);
        } else {
          if (body['username'] != 'fixture-user' ||
              body['password'] != 'synthetic:@credential') {
            unexpected.add('Unexpected synthetic auth payload');
          }
          _auth = body;
          await _json(request, {'success': true});
        }
      case 'GET app/update/status':
        await _json(request, {'current_version': '1.2.3', 'updating': false});
      case 'GET settings/update':
        await _json(request, {'acceleration': '', 'custom_mirror_url': ''});
      case 'GET app/update':
        await _json(request, {
          'current_version': '1.2.3',
          'updating': false,
          'latest_version': '1.2.4',
          'update_available': true,
          'can_install': false,
          'platform': 'windows',
          'architecture': 'amd64',
        });
      case 'POST runtime/network-checkup':
        if (checkupTimedOut) {
          await _json(request, {
            'error': {'message': _private},
          }, status: 504);
          return;
        }
        if (checkupFailed) {
          await _json(request, {
            'error': {'message': _private},
          }, status: 500);
          return;
        }
        await _json(request, {
          'checked_at': 1700000000000,
          'core_running': true,
          'proxy_mode': 'rule',
          'inbound_mode': 'mixed',
          'probe_path': probePath,
          'egress': {
            'available': true,
            'ipv4': ipv4,
            'ipv6': hostIPv6,
            if (ipv6Error.isNotEmpty) 'ipv6_error': ipv6Error,
            'country': 'US',
            'colo': 'SJC',
            'outbound': 'synthetic-node',
          },
          'direct_egress': {
            'available': true,
            'ipv4': sameDirectIPv4 ? ipv4 : '198.51.100.1',
          },
          if (dnsFailed)
            'dns_error': 'dns_failed'
          else
            'resolvers': [
              {'ip': '1.1.1.1', 'country': 'US', 'organization': 'Cloudflare'},
            ],
          'targets': [
            {
              'id': 'claude_api',
              'name': 'Claude API',
              'host': 'api.anthropic.com',
              'state': 'ok',
              'stage': 'response',
              'http_status': 200,
              'duration_ms': 42,
              'observed_ip': ipv4,
              'country': 'US',
              'colo': 'SJC',
              'protocol': 'http/2 · TLSv1.3',
            },
          ],
        });
      case 'POST config/default':
        if ((await utf8.decoder.bind(request).join()).isNotEmpty ||
            active != null) {
          unexpected.add('Unexpected default config write');
        }
        active = 'config.json';
        await _json(request, {'success': true});
      case 'GET clash/traffic':
        await _json(request, {}, status: 503);
      case 'GET clash/connections':
        await _json(request, {
          'uploadTotal': 1200,
          'downloadTotal': 4800,
          'connections': [],
        });
      case 'GET clash/proxies':
        await _json(request, {'proxies': {}});
      case 'GET runtime/traffic-insights':
        insightQueries.add(request.uri.queryParameters);
        if (insightsFailed) {
          await _json(request, {
            'error': {'message': 'fixture'},
          }, status: 503);
          return;
        }
        await _json(request, {
          'core_running': running,
          'dimension': request.uri.queryParameters['dimension'] ?? 'domain',
          'direction': request.uri.queryParameters['direction'] ?? 'all',
          'summary': {
            'total_upload_bytes': insightsCleared ? 0 : 1200,
            'total_download_bytes': insightsCleared ? 0 : 4800,
            'total_connections': insightsCleared ? 0 : 3,
            'active_connections': insightsCleared ? 0 : 1,
            'blocked_connections': 0,
            'proxy_bytes': insightsCleared ? 0 : 6000,
            'direct_bytes': 0,
            'evicted': false,
            'started_at': 1700000000000,
          },
          'rows': insightsCleared
              ? []
              : [
                  {
                    'key': 'api.example.com',
                    'label': 'api.example.com',
                    'dimension': 'domain',
                    'upload_bytes': 1200,
                    'download_bytes': 4800,
                    'connections': 3,
                    'active_connections': 1,
                    'blocked_count': 0,
                    'last_seen_at': 1700000001000,
                    'exits': [
                      {
                        'outbound': 'HK-01',
                        'direction': 'proxy',
                        'upload_bytes': 1200,
                        'download_bytes': 4800,
                        'connections': 3,
                      },
                    ],
                    'latest_match': {
                      'rule': 'domain_suffix=[example.com] => route(proxy)',
                      'outbound': 'HK-01',
                      'direction': matchDirection,
                      'chain': ['HK-01', 'proxy'],
                      'at': 1700000001000,
                    },
                    'sample_domain': 'api.example.com',
                    'sample_ip': '198.51.100.10',
                    'sample_process': 'chrome.exe',
                    'sample_source_ip': '127.0.0.1',
                  },
                ],
        });
      case 'DELETE runtime/traffic-insights':
        if (clearInsightsFailed) {
          await _json(request, {
            'error': {'message': _private},
          }, status: 500);
          return;
        }
        insightsCleared = true;
        await _json(request, {'success': true});
      case 'POST rules':
        final body = jsonDecode(
          await utf8.decoder.bind(request).join(),
        ) as Map<String, Object?>;
        if (createRuleFailed) {
          await _json(request, {
            'error': {'message': _private},
          }, status: 500);
          return;
        }
        createdRules.add(body);
        await _json(request, {'id': 101, ...body});
      case 'GET config/generate':
        await _json(request, {'default_outbound': 'proxy'});
      case 'POST config/generate':
        await utf8.decoder.bind(request).join();
        await _json(request, {
          'valid': !generateFailed,
          if (generateFailed) 'error': generateError,
          'config': {},
        });
      case 'POST config/apply':
        await utf8.decoder.bind(request).join();
        await _json(request, {'success': true});
      case 'POST core/reload-config':
        await utf8.decoder.bind(request).join();
        await _json(request, {'success': true});
      default:
        unexpected.add(call);
        await _json(request, {}, status: 404);
    }
  }

  Future<void> _probe(HttpRequest request, String target) async {
    probes.add(target);
    if (request.method != 'GET' ||
        request.uri.hasQuery ||
        request.headers.value(HttpHeaders.authorizationHeader) != null ||
        request.headers.value(HttpHeaders.cookieHeader) != null) {
      unexpected.add('Unexpected probe headers');
    }
    switch (target) {
      case 'ipv4':
        await _json(request, {'ip': ipv4});
      case 'ipv6':
        await _json(request, {'ip': ipv6});
      case 'geoip':
        if (geoUnavailable) {
          await _json(request, {}, status: 503);
        } else {
          await _json(request, {
            'ip': '203.0.113.24',
            'country_code': 'US',
            'country': '合成国家',
            'city': '合成城市',
            'isp': '合成运营商',
          });
        }
      case 'ipSb':
        request.response.write('203.0.113.24\n');
        await request.response.close();
      case 'ident':
        request.response.write(_private);
        await request.response.close();
      case 'baidu':
        await _json(request, {}, status: 403);
      case 'chatgpt':
        request.response.headers.set(
          HttpHeaders.locationHeader,
          '/probe/redirect',
        );
        await _json(request, {}, status: 302);
      case 'github':
        await _json(request, {});
      case 'youtube':
        (await request.response.detachSocket(writeHeaders: false)).destroy();
      default:
        unexpected.add('Unexpected probe');
        await _json(request, {}, status: 404);
    }
  }
}

Future<void> _json(HttpRequest request, Object data, {int status = 200}) async {
  request.response.statusCode = status;
  request.response.headers.contentType = ContentType.json;
  request.response.write(jsonEncode(data));
  await request.response.close();
}
