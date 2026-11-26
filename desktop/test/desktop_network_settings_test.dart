import 'dart:async';

import 'package:ackwrap_desktop/ackwrap_api.dart';
import 'package:ackwrap_desktop/desktop_settings_api.dart';
import 'package:ackwrap_desktop/ui/settings_page.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('network cards and controls follow deployed breakpoints', (
    tester,
  ) async {
    final fixture = _Fixture();
    await _open(tester, fixture, const Size(1440, 960));
    final tun = _key('network-tun-card');
    final protection = _key('network-protection-card');
    final repair = _key('network-repair-card');
    expect(tester.getTopLeft(tun).dy, tester.getTopLeft(protection).dy);
    expect(tester.getTopLeft(protection).dx - tester.getTopRight(tun).dx, 16);
    expect(tester.getTopLeft(repair).dy - tester.getBottomLeft(tun).dy, 16);
    expect(tester.getSize(_key('network-refresh')), const Size(124, 28));
    final networkReads = fixture.reads.where((p) => p == 'runtime/network');
    expect(networkReads, hasLength(1));
    final mode = find.text('配置的代理模式');
    final core = find.text('核心状态');
    tester.view.physicalSize = const Size(1024, 790);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(tun).dy, tester.getTopLeft(protection).dy);
    expect(tester.getTopLeft(core).dy, tester.getTopLeft(mode).dy);

    tester.view.physicalSize = const Size(640, 790);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(tun).dx, tester.getTopLeft(protection).dx);
    expect(tester.getTopLeft(core).dy, tester.getTopLeft(mode).dy);
    expect(tester.getTopLeft(protection).dy - tester.getBottomLeft(tun).dy, 16);
    expect(
      tester.getTopLeft(_key('network-refresh')).dx,
      tester.getTopLeft(tun).dx,
    );

    tester.view.physicalSize = const Size(637, 790);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(core).dy, greaterThan(tester.getTopLeft(mode).dy));
    expect(
      tester.getTopLeft(find.text('dnsmasq 本机核验')).dy,
      greaterThan(tester.getTopLeft(find.text('TUN 本机核验')).dy),
    );
    expect(networkReads, hasLength(1));
    await _tap(tester, find.text('查看流量排除'));
    expect(find.byKey(const ValueKey('traffic-bypass-card')), findsOneWidget);
    expect(fixture.writes, isEmpty);
  });

  testWidgets('confirmation defaults to Cancel and restores its opener', (
    tester,
  ) async {
    final fixture = _Fixture();
    await _open(tester, fixture, const Size(365, 650));
    final opener = _key('network-protection-toggle');
    final dialog = _key('network-confirmation');
    await _tap(tester, opener);
    expect(tester.getSize(dialog).width, 333);
    expect(
      FocusManager.instance.primaryFocus?.context?.widget,
      isA<Focus>().having((f) => f.autofocus, 'autofocus', true),
    );
    await _keyPress(tester, LogicalKeyboardKey.enter);
    expect(dialog, findsNothing);
    expect(fixture.writes, isEmpty);
    await _keyPress(tester, LogicalKeyboardKey.enter);
    expect(dialog, findsOneWidget);
    await _keyPress(tester, LogicalKeyboardKey.tab);
    await _keyPress(tester, LogicalKeyboardKey.escape);
    expect(dialog, findsNothing);
    expect(fixture.writes, isEmpty);
    await _keyPress(tester, LogicalKeyboardKey.enter);
    await _keyPress(tester, LogicalKeyboardKey.tab);
    await _keyPress(tester, LogicalKeyboardKey.enter);
    expect(dialog, findsNothing);
    expect(fixture.writes, [
      {'device_protection_enabled': true},
    ]);
    expect(find.text('防泄漏设置：已开启'), findsOneWidget);
    expect(find.textContaining('外网阻断规则已核验'), findsWidgets);
    await _tap(tester, opener);
    expect(find.textContaining('设备可能恢复外网直连'), findsOneWidget);
    await _tap(tester, _key('network-confirm-apply'));
    expect(fixture.writes, [
      {'device_protection_enabled': true},
      {'device_protection_enabled': false},
    ]);
    expect(find.text('防泄漏设置：已关闭'), findsOneWidget);
  });

  testWidgets(
    'unsupported environment, running core and wrong mode stay locked',
    (tester) async {
      final fixture = _Fixture()
        ..status = 'running'
        ..general['dnsmasq_takeover_supported'] = false
        ..general['device_protection_supported'] = false;
      await _open(tester, fixture, const Size(1440, 860));
      final dns = _key('network-dnsmasq');
      final ping = _key('network-ping');
      bool editable(Finder field) =>
          tester.widget<Checkbox>(field).onChanged != null;
      expect(editable(dns), isFalse);
      expect(editable(ping), isFalse);
      expect(_mayApply(tester, 'network-protection-toggle'), isFalse);
      expect(find.text('请先停止核心，再修改接管或防火墙设置。'), findsOneWidget);
      expect(find.text('后端核验：环境不支持'), findsOneWidget);

      fixture
        ..status = 'stopped'
        ..proxy = 'global'
        ..general['device_protection_supported'] = true;
      await _tap(tester, _key('network-refresh'));
      expect(editable(dns), isFalse);
      expect(editable(ping), isTrue);
      expect(_mayApply(tester, 'network-protection-toggle'), isFalse);
      expect(find.text('开启需要选择规则模式与 TUN（或 TUN + Mixed）。'), findsOneWidget);
      expect(fixture.writes, isEmpty);
      await _tap(tester, ping);
      expect(fixture.writes, [
        {'real_ip_ping_bypass_enabled': true},
      ]);
      expect(tester.widget<Checkbox>(ping).value, isTrue);
    },
  );

  testWidgets('new realtime lifecycle invalidates an open confirmation', (
    tester,
  ) async {
    final fixture = _Fixture();
    final events = StreamController<RealtimeEvent>.broadcast();
    addTearDown(events.close);
    await _open(tester, fixture, const Size(1440, 860), events: events.stream);
    final opener = _key('network-protection-toggle');
    await _tap(tester, opener);
    expect(_mayApply(tester, 'network-confirm-apply'), isTrue);
    events.add(
      const RealtimeEvent(type: 'core.status', runtimeStatus: 'starting'),
    );
    await tester.pumpAndSettle();
    expect(_mayApply(tester, 'network-confirm-apply'), isFalse);
    expect(find.textContaining('当前网络状态不允许提交'), findsOneWidget);
    await _keyPress(tester, LogicalKeyboardKey.escape);
    expect(find.text('启动中'), findsOneWidget);
    expect(find.text('后端核验：等待核心操作完成'), findsOneWidget);
    expect(fixture.writes, isEmpty);
    // REST can briefly lag behind the event. That cannot unlock the controls.
    events.add(
      const RealtimeEvent(type: 'runtime.status', runtimeStatus: 'running'),
    );
    await tester.pumpAndSettle();
    expect(find.text('运行中'), findsOneWidget);
    expect(_mayApply(tester, 'network-protection-toggle'), isFalse);
  });

  testWidgets('preflight rejects a mode or core change even without realtime', (
    tester,
  ) async {
    final fixture = _Fixture();
    await _open(tester, fixture, const Size(1440, 860));
    await _tap(tester, _key('network-protection-toggle'));
    fixture.inbound = 'mixed';
    await _tap(tester, _key('network-confirm-apply'));
    expect(fixture.writes, isEmpty);
    expect(find.textContaining('未提交'), findsOneWidget);
    expect(_mayApply(tester, 'network-protection-toggle'), isFalse);
  });

  testWidgets('Space changes only the configured dnsmasq flag and reads back', (
    tester,
  ) async {
    final fixture = _Fixture();
    await _open(tester, fixture, const Size(1440, 860));
    final dns = _key('network-dnsmasq');
    expect(tester.widget<Checkbox>(dns).value, isTrue);
    await tester.ensureVisible(dns);
    tester.widget<Checkbox>(dns).focusNode!.requestFocus();
    await tester.pumpAndSettle();
    await _keyPress(tester, LogicalKeyboardKey.space);
    expect(tester.widget<Checkbox>(dns).value, isFalse);
    expect(fixture.writes, [
      {'dnsmasq_takeover_enabled': false},
    ]);
    expect(
      fixture.reads.where((path) => path == 'runtime/network'),
      hasLength(3),
    );
  });

  testWidgets('reports a failed verification without repeating a write', (
    tester,
  ) async {
    final fixture = _Fixture()..protectionVerification = 'error';
    await _open(tester, fixture, const Size(1440, 860));
    final opener = _key('network-protection-toggle');
    await _tap(tester, opener);
    await _tap(tester, _key('network-confirm-apply'));
    expect(fixture.writes, [
      {'device_protection_enabled': true},
    ]);
    expect(find.text('后端核验：核验异常'), findsOneWidget);
    expect(find.textContaining('已提交，但未能核验结果'), findsOneWidget);
    expect(find.text('无法核验防火墙规则，请查看后端日志。'), findsOneWidget);
    expect(find.textContaining('private-fixture-error'), findsNothing);
    await _tap(tester, _key('network-protection-retry'));
    expect(find.text('重新应用常驻防泄漏'), findsOneWidget);
    await _keyPress(tester, LogicalKeyboardKey.escape);
    expect(fixture.writes, hasLength(1));
  });

  testWidgets('replacing the connection abandons an unsubmitted mutation', (
    tester,
  ) async {
    final fixture = _Fixture();
    final replacement = _Fixture();
    await _open(tester, fixture, const Size(1440, 860));
    await _tap(tester, _key('network-protection-toggle'));
    final gate = fixture.runtimeGate = Completer<void>();
    await _tap(tester, _key('network-confirm-apply'));
    await tester.pumpWidget(_app(replacement));
    await tester.pumpAndSettle();
    gate.complete();
    await tester.pumpAndSettle();
    expect(fixture.writes, isEmpty);
    expect(replacement.writes, isEmpty);
  });

  testWidgets(
    'optional observation failure stays unknown and can be refreshed',
    (tester) async {
      final fixture = _Fixture()..networkAvailable = false;
      await _open(tester, fixture, const Size(1440, 860));
      expect(find.text('未核验，可刷新网络状态'), findsNWidgets(2));
      fixture.networkAvailable = true;
      await _tap(tester, _key('network-refresh'));
      expect(find.text('核心未就绪'), findsNWidgets(2));
      expect(fixture.writes, isEmpty);
    },
  );
}

Finder _key(String key) => find.byKey(ValueKey(key));
bool _mayApply(WidgetTester tester, String key) =>
    tester.widget<AckwrapActionButton>(_key(key)).onPressed != null;

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _keyPress(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

Future<void> _open(
  WidgetTester tester,
  _Fixture fixture,
  Size size, {
  Stream<RealtimeEvent>? events,
}) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = size;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(_app(fixture, events: events));
  await tester.pumpAndSettle();
  await _tap(tester, _key('settings-network'));
}

Widget _app(_Fixture fixture, {Stream<RealtimeEvent>? events}) => MaterialApp(
  theme: ackwrapTheme(Brightness.dark),
  builder: (_, child) => AckwrapToastHost(child: child!),
  home: Scaffold(
    body: LayoutBuilder(
      builder: (_, constraints) => Padding(
        padding: EdgeInsets.only(left: constraints.maxWidth >= 1024 ? 224 : 0),
        child: SettingsPage(
          api: fixture.api,
          endpoint: Uri.parse('http://127.0.0.1:18080'),
          onConnection: () {},
          networkEvents: events,
          onOpenOverview: () {},
          onOpenRules: () {},
        ),
      ),
    ),
  ),
);

class _Fixture {
  var status = 'stopped';
  var inbound = 'tun_mixed';
  var proxy = 'rule';
  var networkAvailable = true;
  var protectionVerification = 'blocked';
  Completer<void>? runtimeGate;
  final reads = <String>[];
  final writes = <Map<String, Object?>>[];
  final general = <String, Object?>{
    'geo_source': 'sagernet',
    'auto_start_core': true,
    'dnsmasq_takeover_enabled': true,
    'dnsmasq_takeover_supported': true,
    'real_ip_ping_bypass_enabled': false,
    'device_protection_enabled': false,
    'device_protection_supported': true,
    'device_protection_status': 'disabled',
    'device_protection_count': 0,
    'device_protection_error': 'private-fixture-error',
  };
  late final api = DesktopSettingsApi((method, path, {query, body}) async {
    final route = path.join('/');
    if (method == 'GET') {
      reads.add(route);
      if (route == 'runtime') await runtimeGate?.future;
      return switch (route) {
        'settings/general' => Map.of(general),
        'settings/inbound-mode' => {'mode': inbound},
        'settings/proxy-mode' => {'mode': proxy},
        'settings/traffic-bypass' => {'rules': []},
        'runtime' => {'status': status},
        'runtime/network' when networkAvailable => {
          'tun': {'status': 'unknown', 'message': '核心未就绪'},
          'dnsmasq': {'status': 'unknown', 'message': '核心未就绪'},
        },
        _ => throw const ApiException('private-fixture-error'),
      };
    }
    expect((method, route), ('PUT', 'settings/general'));
    expect(body, hasLength(1));
    final entry = body!.entries.single;
    expect(
      NetworkOption.values.map((option) => option.field),
      contains(entry.key),
    );
    expect(entry.value, isA<bool>());
    writes.add(Map.of(body));
    general.addAll(body);
    if (entry.key == 'device_protection_enabled') {
      general['device_protection_status'] = entry.value == true
          ? protectionVerification
          : 'disabled';
    }
    return {'success': true};
  });
}
