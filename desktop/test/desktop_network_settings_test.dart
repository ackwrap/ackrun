import 'dart:async';

import 'package:ackwrap_desktop/ackwrap_api.dart';
import 'package:ackwrap_desktop/desktop_settings_api.dart';
import 'package:ackwrap_desktop/ui/settings_page.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('network cards and controls follow deployed breakpoints', (
    tester,
  ) async {
    final fixture = _Fixture();
    await _open(tester, fixture, const Size(1440, 960));
    final tun = _key('network-tun-card');
    final protection = _key('network-local-protection-card');
    expect(tester.getTopLeft(tun).dy, tester.getTopLeft(protection).dy);
    expect(tester.getTopLeft(protection).dx - tester.getTopRight(tun).dx, 16);
    expect(_key('network-repair-card'), findsNothing);
    expect(_key('network-dnsmasq'), findsNothing);
    expect(find.text('设备常驻防泄漏'), findsNothing);
    expect(find.text('Windows 网络接管'), findsOneWidget);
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
    expect(tester.getTopRight(_key('network-refresh')).dx, lessThan(640));

    tester.view.physicalSize = const Size(637, 790);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(core).dy, greaterThan(tester.getTopLeft(mode).dy));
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
    await _keyPress(tester, LogicalKeyboardKey.space);
    expect(dialog, findsOneWidget);
    await _keyPress(tester, LogicalKeyboardKey.tab);
    await _keyPress(tester, LogicalKeyboardKey.escape);
    expect(dialog, findsNothing);
    expect(fixture.writes, isEmpty);
    await _keyPress(tester, LogicalKeyboardKey.space);
    await _keyPress(tester, LogicalKeyboardKey.tab);
    await _keyPress(tester, LogicalKeyboardKey.enter);
    expect(dialog, findsNothing);
    expect(fixture.writes, [
      {'enabled': true},
    ]);
    expect(tester.widget<Checkbox>(opener).value, isTrue);
    expect(find.textContaining('系统阻断规则已核验'), findsOneWidget);
    await _tap(tester, opener);
    expect(find.textContaining('连接可能恢复外网直连'), findsOneWidget);
    await _tap(tester, _key('network-confirm-apply'));
    expect(fixture.writes, [
      {'enabled': true},
      {'enabled': false},
    ]);
    expect(tester.widget<Checkbox>(opener).value, isFalse);
  });

  testWidgets('macOS requires a running TUN to enable protection', (
    tester,
  ) async {
    final fixture = _Fixture()
      ..platform = 'darwin'
      ..inbound = 'mixed'
      ..general['dnsmasq_takeover_supported'] = false
      ..general['device_protection_supported'] = false;
    await _open(tester, fixture, const Size(1440, 860));
    final dns = _key('network-dnsmasq');
    final ping = _key('network-ping');
    bool editable(Finder field) =>
        tester.widget<Checkbox>(field).onChanged != null;
    expect(dns, findsNothing);
    expect(editable(ping), isFalse);
    expect(editable(_key('network-protection-toggle')), isFalse);
    expect(find.text('macOS 网络接管'), findsOneWidget);
    expect(find.text('请先启动带自动路由的 TUN 核心。'), findsOneWidget);
    expect(find.textContaining('固定 IP 和端口'), findsOneWidget);

    fixture.inbound = 'tun';
    await _tap(tester, _key('network-refresh'));
    expect(editable(_key('network-protection-toggle')), isTrue);
    expect(editable(ping), isFalse);
    fixture.status = 'stopped';
    await _tap(tester, _key('network-refresh'));
    expect(editable(ping), isTrue);
    expect(editable(_key('network-protection-toggle')), isFalse);
    expect(fixture.writes, isEmpty);
    await _tap(tester, ping);
    expect(fixture.writes, [
      {'real_ip_ping_bypass_enabled': true},
    ]);
    expect(tester.widget<Checkbox>(ping).value, isTrue);
  });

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
      const RealtimeEvent(type: 'core.status', runtimeStatus: 'stopping'),
    );
    await tester.pumpAndSettle();
    expect(_mayApply(tester, 'network-confirm-apply'), isFalse);
    expect(find.textContaining('当前网络状态不允许提交'), findsOneWidget);
    await _keyPress(tester, LogicalKeyboardKey.escape);
    expect(find.text('停止中'), findsOneWidget);
    expect(find.text('系统状态：正在核验…'), findsOneWidget);
    expect(fixture.writes, isEmpty);
    // REST can briefly lag behind the event. That cannot unlock the controls.
    events.add(
      const RealtimeEvent(type: 'runtime.status', runtimeStatus: 'stopped'),
    );
    await tester.pumpAndSettle();
    expect(find.text('已停止'), findsOneWidget);
    expect(tester.widget<Checkbox>(opener).onChanged, isNull);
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
    expect(
      tester.widget<Checkbox>(_key('network-protection-toggle')).onChanged,
      isNull,
    );
  });

  testWidgets('Space changes only the configured dnsmasq flag and reads back', (
    tester,
  ) async {
    final fixture = _Fixture()
      ..platform = 'linux'
      ..status = 'stopped';
    await _open(tester, fixture, const Size(1440, 860));
    final dns = _key('network-dnsmasq');
    expect(find.text('OpenWrt 网络与防火墙'), findsOneWidget);
    expect(_key('network-local-protection-card'), findsNothing);
    expect(_key('network-repair-card'), findsOneWidget);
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
      {'enabled': true},
    ]);
    expect(find.text('系统状态：核验异常'), findsOneWidget);
    expect(find.textContaining('已提交，但未能核验结果'), findsOneWidget);
    expect(find.textContaining('private-fixture-error'), findsNothing);
    await _tap(tester, opener);
    expect(find.text('关闭流量防泄露'), findsOneWidget);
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
      expect(find.text('未核验，可刷新网络状态'), findsOneWidget);
      fixture.networkAvailable = true;
      await _tap(tester, _key('network-refresh'));
      expect(find.text('核心未就绪'), findsOneWidget);
      expect(fixture.writes, isEmpty);
    },
  );

  testWidgets('TUN verification shows the result or links to core logs', (
    tester,
  ) async {
    final fixture = _Fixture()..status = 'error';
    await _open(tester, fixture, const Size(1360, 860));
    expect(find.text('TUN 接口与地址'), findsOneWidget);
    expect(find.text('核心异常，TUN 尚未核验'), findsOneWidget);
    expect(find.textContaining('下方网络恢复说明'), findsNothing);
    await _tap(tester, find.text('查看核心日志'));
    expect(fixture.openedNetworkViews, ['core logs']);

    fixture
      ..status = 'running'
      ..tunVerified = true;
    await _tap(tester, _key('network-refresh'));
    expect(find.text('核心异常，TUN 尚未核验'), findsNothing);
    expect(find.text('查看核心日志'), findsNothing);
    expect(find.text('网卡已启用，地址与运行配置一致'), findsOneWidget);
    await _tap(tester, find.text('去控制面板查看出口 IP'));
    expect(fixture.openedNetworkViews, ['core logs', 'overview']);
    expect(fixture.writes, isEmpty);
  });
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
          onOpenOverview: () => fixture.openedNetworkViews.add('overview'),
          onOpenCoreLogs: () => fixture.openedNetworkViews.add('core logs'),
        ),
      ),
    ),
  ),
);

class _Fixture {
  var status = 'running';
  var platform = 'windows';
  var inbound = 'tun_mixed';
  var proxy = 'rule';
  var networkAvailable = true;
  var tunVerified = false;
  var protectionEnabled = false;
  var protectionVerification = 'protected';
  Completer<void>? runtimeGate;
  final reads = <String>[];
  final openedNetworkViews = <String>[];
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
        'runtime' => {'status': status, 'platform': platform},
        'settings/local-traffic-protection' => protection,
        'runtime/network' when networkAvailable => {
          'tun': tunVerified
              ? {'status': 'verified', 'message': '本机 TUN 接口和配置地址已核验'}
              : {'status': 'unknown', 'message': '核心未就绪'},
          'dnsmasq': {'status': 'unknown', 'message': '核心未就绪'},
        },
        _ => throw const ApiException('private-fixture-error'),
      };
    }
    if (route == 'settings/local-traffic-protection') {
      expect(method, 'PUT');
      expect(body, {'enabled': isA<bool>()});
      protectionEnabled = body!['enabled'] as bool;
      writes.add(Map.of(body));
      return protection;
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
    return {'success': true};
  });

  Map<String, Object?> get protection => {
    'supported': platform != 'linux',
    'can_enable':
        status == 'running' && inbound != 'mixed' && platform != 'linux',
    'enabled': protectionEnabled,
    'status': protectionEnabled ? protectionVerification : 'disabled',
  };
}
