import 'dart:async';

import 'package:ackwrap_desktop/ackwrap_api.dart';
import 'package:ackwrap_desktop/dashboard_probe_api.dart';
import 'package:ackwrap_desktop/l10n/desktop_language.dart';
import 'package:ackwrap_desktop/management_api.dart';
import 'package:ackwrap_desktop/ui/overview_page.dart';
import 'package:ackwrap_desktop/ui/routing_page.dart';
import 'package:ackwrap_desktop/ui/settings_page.dart';
import 'package:ackwrap_desktop/ui/sources_page.dart';
import 'package:ackwrap_desktop/workspace_request.dart';
import 'package:ackwrap_mobile/main.dart';
import 'package:ackwrap_mobile/vpn_controller.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

Future<DashboardProbeReading> _noopProbe(DashboardProbeTarget _) async =>
    (address: null, details: null, milliseconds: null);

class _Api extends Fake
    implements
        DesktopApi,
        DashboardApi,
        LibraryApi,
        DesktopConfigApi,
        WorkspaceTransport {
  int reads = 0;
  bool closed = false;
  final _eventStreams = <StreamController<RealtimeEvent>>[];
  final _trafficStreams = <StreamController<TrafficSample>>[];

  @override
  Future<RuntimeInfo> getRuntime() async {
    reads++;
    return const RuntimeInfo(
      status: 'no_config',
      version: 'fixture',
      coreMode: 'embedded',
      platform: 'android',
    );
  }

  @override
  Future<ConfigInfo> getConfig() async => const ConfigInfo(hasConfig: false);

  @override
  Future<List<ProxyGroup>> getGroups() async => const [];

  @override
  Future<String> getProxyMode() async => 'rule';

  @override
  Future<String> getInboundMode() async => 'tun';

  @override
  Future<DashboardUsage> getUsage() async => const DashboardUsage(
    monthlyBytes: 2048,
    subscriptionBytes: null,
    expiredCount: 0,
    nextExpiry: null,
    recordingError: false,
  );

  @override
  Future<DashboardConnections> getConnections() async =>
      const DashboardConnections(
        activeCount: 0,
        uploadBytes: 0,
        downloadBytes: 0,
        memoryBytes: null,
        flows: [],
      );

  @override
  Stream<TrafficSample> traffic() {
    final controller = StreamController<TrafficSample>();
    _trafficStreams.add(controller);
    return controller.stream;
  }

  @override
  Future<List<LogEntry>> getLogs(LogSource source, {int limit = 200}) async =>
      const [];

  @override
  Future<List<DesktopSubscription>> listSubscriptions() async => const [];

  @override
  Future<DesktopNodePage> listNodes({
    String keyword = '',
    int offset = 0,
    int limit = 50,
  }) async => const DesktopNodePage(items: [], total: 0);

  @override
  Future<List<DesktopConfigFile>> listConfigFiles() async => const [];

  @override
  Future<List<DesktopConfigBackup>> listConfigBackups() async => const [];

  @override
  Future<ConfigGenerationDefaults> getGenerationDefaults() async => (
    outbound: null,
    mixedPort: 2080,
    logLevel: 'info',
    tunIpv4: null,
    tunIpv6: null,
  );

  @override
  WorkspaceRequest get workspaceRequest =>
      (method, path, {query, body}) async => switch (path.join('/')) {
        'nodes' => <String, Object?>{
          'items': <Object?>[
            <String, Object?>{
              'uid': 'node-alpha-000001',
              'name': 'HK Edge 01',
              'type': 'vless',
              'subscription_id': 1,
              'subscription_name': 'Alpha',
              'latency_ms': 42,
              'status': 'available',
              'enabled': true,
              'preferred': true,
            },
          ],
          'total': 1,
        },
        'nodes/facets' => <String, Object?>{
          'total': 0,
          'types': <Object?>[],
          'subscriptions': <Object?>[],
        },
        'runtime' => <String, Object?>{
          'status': 'no_config',
          'platform': 'android',
        },
        'runtime/network' => <String, Object?>{
          'tun': <String, Object?>{'status': 'inactive', 'message': ''},
        },
        'settings/general' => <String, Object?>{
          'auto_start_core': false,
          'geo_source': 'sagernet',
          'dnsmasq_takeover_enabled': false,
          'dnsmasq_takeover_supported': false,
          'real_ip_ping_bypass_enabled': false,
        },
        'settings/inbound-mode' => <String, Object?>{'mode': 'tun'},
        'settings/proxy-mode' => <String, Object?>{'mode': 'rule'},
        'settings/mixed-inbound' => <String, Object?>{
          'username': '',
          'password': '',
        },
        'settings/core-restart' => <String, Object?>{
          'mode': 'off',
          'time': '04:00:00',
          'weekday': 1,
        },
        'settings/ntp' => <String, Object?>{
          'enabled': false,
          'server': 'time.apple.com',
          'server_port': 123,
          'interval': '30m',
          'detour': 'direct',
        },
        'settings/connectivity' => <String, Object?>{
          'test_url': 'https://www.gstatic.com/generate_204',
          'interval_seconds': 300,
        },
        'settings/connectivity-targets' => <Object?>[],
        'settings/geoip-providers' => <String, Object?>{
          'items': <Object?>[],
          'templates': <Object?>[],
        },
        'settings/local-traffic-protection' => <String, Object?>{
          'supported': false,
          'enabled': false,
          'can_enable': false,
          'status': 'unsupported',
        },
        'settings/traffic-bypass' => <String, Object?>{'rules': <Object?>[]},
        'settings/experimental' => <String, Object?>{
          'clash_api_enabled': true,
          'clash_api_port': '9090',
          'clash_api_secret': '',
          'cache_file_enabled': true,
          'cache_file_store_fakeip': false,
          'cache_file_store_dns': false,
        },
        'settings/update' => <String, Object?>{
          'acceleration': '',
          'custom_mirror_url': '',
        },
        'app/update/status' => <String, Object?>{
          'current_version': '1.0.0',
          'updating': false,
        },
        'mcp/settings' => <String, Object?>{
          'enabled': false,
          'token_configured': false,
          'endpoint_path': '/mcp',
          'access_mode': 'read_only',
          'tool_profile': 'compact',
        },
        'advanced/ssh/mcp/settings' => <String, Object?>{
          'enabled': false,
          'token_configured': false,
          'endpoint_path': '/mcp/ssh',
          'local_enabled': false,
          'local_name': 'Host',
        },
        'dns/global' => <String, Object?>{
          'enabled': true,
          'final': 'local',
          'proxy_final': 'remote',
          'strategy': 'prefer_ipv4',
          'cache_capacity': 1024,
          'disable_cache': false,
          'disable_expire': false,
          'independent_cache': false,
          'independent_cache_supported': true,
          'reverse_mapping': false,
          'fakeip_enabled': false,
          'fakeip_inet4_range': '198.18.0.0/15',
          'fakeip_inet6_range': 'fc00::/18',
          'client_subnet': '',
        },
        _ => <Object?>[],
      };

  @override
  WorkspaceManagementCall get managementCall =>
      (route, {body}) => workspaceRequest(route.method, route.bind(const {}));

  @override
  Stream<RealtimeEvent> events() {
    final controller = StreamController<RealtimeEvent>();
    _eventStreams.add(controller);
    return controller.stream;
  }

  @override
  void close() {
    closed = true;
    for (final stream in _eventStreams) {
      if (!stream.isClosed) unawaited(stream.close());
    }
    for (final stream in _trafficStreams) {
      if (!stream.isClosed) unawaited(stream.close());
    }
  }
}

const _ready = {
  'endpoint': 'http://127.0.0.1:43210',
  'token': 'fixture',
  'connected': false,
  'pending': false,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = VpnController.channel;
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  Future<void> publish(Map<String, Object> state) async {
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(MethodCall('changed', state)),
      (_) {},
    );
  }

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  testWidgets(
    'phone tabs, canonical drawer, settings parity and system back work across rotation',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 720);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      initializeDesktopLanguage([const Locale('en')]);
      addTearDown(() => initializeDesktopLanguage([const Locale('zh')]));
      messenger.setMockMethodCallHandler(channel, (_) async => _ready);
      await tester.pumpWidget(
        AckwrapMobile(apiFactory: (_, _) => _Api(), probe: _noopProbe),
      );
      await tester.pumpAndSettle();

      Future<void> tab(int index) async {
        await tester.tap(find.byKey(ValueKey('mobile-tab-$index')));
        await tester.pumpAndSettle();
      }

      expect(find.byType(OverviewPage), findsOneWidget);
      expect(find.text('2 KB'), findsOneWidget);
      expect(find.text('TUN + Mixed'), findsOneWidget);
      expect(find.byKey(const Key('vpn-toggle')), findsOneWidget);

      await tab(1);
      final sources = find.byType(SourcesPage);
      expect(sources, findsOneWidget);
      expect(tester.widget<SourcesPage>(sources).showNodes, isTrue);
      expect(find.text('HK Edge 01'), findsOneWidget);
      expect(find.text('42 ms'), findsOneWidget);
      expect(find.text('vless · Alpha'), findsOneWidget);
      await tester.tap(find.text('HK Edge 01'));
      await tester.pumpAndSettle();
      expect(find.text(strings.routeTracking), findsOneWidget);

      await tab(4);
      for (final page in [
        'overview',
        'subscriptions',
        'nodes',
        'routing',
        'dns',
        'configuration',
        'logs',
        'settings',
      ]) {
        expect(find.byKey(ValueKey('desktop-nav-$page')), findsOneWidget);
      }
      expect(find.byKey(const ValueKey('drawer-close')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('desktop-nav-aiWorkbench')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('desktop-nav-groups')), findsNothing);
      expect(
        tester
            .getTopLeft(find.byKey(const ValueKey('desktop-nav-subscriptions')))
            .dy,
        lessThan(
          tester.getTopLeft(find.byKey(const ValueKey('desktop-nav-nodes'))).dy,
        ),
      );
      expect(
        tester.getTopLeft(find.byKey(const ValueKey('desktop-nav-logs'))).dy,
        lessThan(
          tester
              .getTopLeft(find.byKey(const ValueKey('desktop-nav-settings')))
              .dy,
        ),
      );

      for (final advanced in ['nodeEntries', 'sshHosts', 'ackTier']) {
        expect(find.byKey(ValueKey('desktop-nav-$advanced')), findsNothing);
      }
      final advancedToggle = find.byKey(const ValueKey('desktop-nav-advanced'));
      await tester.ensureVisible(advancedToggle);
      await tester.tap(advancedToggle);
      await tester.pumpAndSettle();
      for (final advanced in ['nodeEntries', 'sshHosts', 'ackTier']) {
        expect(find.byKey(ValueKey('desktop-nav-$advanced')), findsOneWidget);
      }

      final subscriptionsNav = find.byKey(
        const ValueKey('desktop-nav-subscriptions'),
      );
      await tester.ensureVisible(subscriptionsNav);
      await tester.tap(subscriptionsNav);
      await tester.pumpAndSettle();
      expect(tester.widget<SourcesPage>(sources).showNodes, isFalse);

      await tester.tap(find.byTooltip(strings.addSubscription));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('subscription-dialog-panel')),
        findsOneWidget,
      );
      expect(tester.testTextInput.isVisible, isTrue);
      Navigator.of(
        tester.element(find.byKey(const ValueKey('subscription-dialog-panel'))),
      ).pop();
      await tester.pumpAndSettle();

      await tab(0);
      expect(find.byType(OverviewPage), findsOneWidget);
      await tester.tap(find.byTooltip(strings.moreCoreActions));
      await tester.pumpAndSettle();
      for (final item in [
        strings.startCore,
        strings.restartCore,
        strings.reloadConfiguration,
        strings.rebootOnSchedule,
        strings.checkForUpdates,
        strings.mixedAuthentication,
      ]) {
        expect(find.text(item), findsOneWidget);
      }
      Navigator.of(tester.element(find.byType(OverviewPage))).pop();
      await tester.pumpAndSettle();

      await tab(2);
      expect(find.byType(RoutingPage), findsOneWidget);

      await tab(3);
      expect(find.byType(SettingsPage), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-connection')), findsNothing);
      for (final category in [
        'settings-general',
        'settings-network',
        'settings-bypass',
        'settings-experimental',
        'settings-update',
        'settings-mcp',
      ]) {
        expect(find.byKey(ValueKey(category)), findsOneWidget);
      }
      expect(find.byKey(const ValueKey('desktop-language')), findsOneWidget);

      tester.view.physicalSize = const Size(720, 360);
      await tester.pumpAndSettle();
      expect(find.byType(SettingsPage), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(OverviewPage), findsOneWidget);
      expect(find.byKey(const Key('vpn-toggle')), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'permission rejection, retry, native connect and disconnect on a fresh install',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 640);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      initializeDesktopLanguage([const Locale('zh')]);
      final api = _Api();
      final commands = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        commands.add(call.method);
        return switch (call.method) {
          'connect' => {..._ready, 'pending': true},
          'disconnect' || 'state' => _ready,
          _ => throw StateError('unexpected command'),
        };
      });
      await tester.pumpWidget(
        AckwrapMobile(apiFactory: (_, _) => api, probe: _noopProbe),
      );
      await tester.pumpAndSettle();
      final toggle = find.byKey(const Key('vpn-toggle'));
      await tester.tap(toggle);
      await tester.pump();
      await tester.tap(toggle);
      expect(commands, ['state', 'connect']);
      await publish({..._ready, 'error': 'Permission denied'});
      await tester.pumpAndSettle();
      expect(find.text('Permission denied'), findsOneWidget);
      await tester.tap(find.text('重试'));
      await tester.pump();
      await publish({..._ready, 'connected': true});
      await tester.pumpAndSettle();
      expect(find.text('断开 VPN'), findsOneWidget);
      expect(find.text('Permission denied'), findsNothing);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(find.text('连接 VPN'), findsOneWidget);
      expect(commands, ['state', 'connect', 'connect', 'disconnect']);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(api.closed, isTrue);
    },
  );

  testWidgets(
    'a new native update wins over a stale startup response; resume rereads state',
    (tester) async {
      final first = Completer<Map<String, Object>>();
      int reads = 0;
      messenger.setMockMethodCallHandler(channel, (_) async {
        if (++reads == 1) return first.future;
        return _ready;
      });
      final api = _Api();
      final vpn = VpnController(apiFactory: (_, _) => api)..attach();
      await tester.pump();
      await publish({
        ..._ready,
        'connected': true,
        'filesDir': '/data/user/0/org.ackwrap.mobile.flutter/files',
      });
      first.complete(_ready);
      await tester.pump();
      expect(vpn.connected, isTrue);
      expect(vpn.filesDir, '/data/user/0/org.ackwrap.mobile.flutter/files');
      final session = vpn.session!;
      vpn.setVisible(false);
      expect(session.windowVisible, isFalse);
      vpn.setVisible(true);
      await tester.pump();
      expect(vpn.connected, isFalse);
      expect(vpn.session, same(session));
      expect(api.reads, greaterThan(1));
      await publish({'error': 'Service disconnected'});
      expect(api.closed, isTrue);
      expect(vpn.session, isNull);
      vpn.dispose();
    },
  );

  testWidgets(
    'startup with a bound service but no endpoint times out and can retry',
    (tester) async {
      final api = _Api();
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => call.method == 'retry'
            ? _ready
            : <String, Object>{'pending': false},
      );
      final vpn = VpnController(apiFactory: (_, _) => api)..attach();
      await tester.pump();
      expect(vpn.unavailable, isFalse);
      await tester.pump(const Duration(seconds: 21));
      expect(vpn.unavailable, isTrue);
      vpn.retry();
      await tester.pump();
      expect(vpn.unavailable, isFalse);
      expect(vpn.session?.isOnline, isTrue);
      vpn.dispose();
    },
  );

  testWidgets(
    'invalid service address is rejected and retry binds a local service',
    (tester) async {
      final api = _Api();
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => call.method == 'retry'
            ? _ready
            : {..._ready, 'endpoint': 'http://example.invalid:80'},
      );
      final vpn = VpnController(apiFactory: (_, _) => api)..attach();
      await tester.pump();
      expect(vpn.unavailable, isTrue);
      expect(api.reads, 0);
      vpn.retry();
      await tester.pump();
      expect(vpn.session?.isOnline, isTrue);
      vpn.dispose();
    },
  );
}
