import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ackwrap_desktop/ackwrap_api.dart';
import 'package:ackwrap_desktop/dashboard_probe_api.dart';
import 'package:ackwrap_desktop/desktop_settings_api.dart';
import 'package:ackwrap_desktop/l10n/desktop_language.dart';
import 'package:ackwrap_desktop/l10n/desktop_ui_labels.dart';
import 'package:ackwrap_desktop/management_api.dart';
import 'package:ackwrap_desktop/node_entries_api.dart';
import 'package:ackwrap_desktop/ssh_hosts_api.dart';
import 'package:ackwrap_desktop/ssh_sessions_api.dart';
import 'package:ackwrap_desktop/ui/overview_page.dart';
import 'package:ackwrap_desktop/ui/routing_page.dart';
import 'package:ackwrap_desktop/ui/settings_page.dart';
import 'package:ackwrap_desktop/ui/sources_page.dart';
import 'package:ackwrap_desktop/ui/ssh_hosts_page.dart';
import 'package:ackwrap_desktop/ui/ssh_session_view.dart';
import 'package:ackwrap_desktop/ui/ssh_sftp_pane.dart';
import 'package:ackwrap_desktop/ui/workspace_page_insets.dart';
import 'package:ackwrap_desktop/workspace_request.dart';
import 'package:ackwrap_mobile/main.dart';
import 'package:ackwrap_mobile/vpn_controller.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Future<DashboardProbeReading> _noopProbe(DashboardProbeTarget _) async =>
    (address: null, details: null, milliseconds: null);

Finder _byTooltip(String message) => find.byWidgetPredicate(
  (widget) =>
      (widget is Tooltip &&
          (widget.message ?? widget.richMessage?.toPlainText()) == message) ||
      (widget is RawTooltip && widget.semanticsTooltip == message),
);

class _Api extends Fake
    implements
        DesktopApi,
        DashboardApi,
        LibraryApi,
        DesktopConfigApi,
        WorkspaceTransport {
  int reads = 0;
  bool closed = false;
  String runtimeStatus = 'no_config';
  bool hasConfig = false;
  String inboundMode = 'tun';
  final inboundModeWrites = <String>[];
  List<Map<String, Object?>>? customNodesPage1;
  List<Map<String, Object?>>? customNodesPage2;
  int? customNodesTotal;
  final flagRequests = <List<String>>[];
  final deletedNodes = <Object?>[];
  final probedNodes = <String>[];
  bool populateTables = false;
  List<ProxyGroup> groups = const [];
  String updateMessage =
      'A new version is available for automatic installation';
  bool updateAvailable = true;
  bool updateCanInstall = true;
  int updateInstallTriggers = 0;
  String updateInstallLog = '';
  String updateAcceleration = '';
  String updateCustomMirror = '';
  final _eventStreams = <StreamController<RealtimeEvent>>[];
  final _trafficStreams = <StreamController<TrafficSample>>[];

  @override
  Future<RuntimeInfo> getRuntime() async {
    reads++;
    return RuntimeInfo(
      status: runtimeStatus,
      version: 'fixture',
      coreMode: 'embedded',
      platform: 'android',
    );
  }

  @override
  Future<ConfigInfo> getConfig() async => ConfigInfo(hasConfig: hasConfig);

  @override
  Future<List<ProxyGroup>> getGroups() async => groups;

  @override
  Future<String> getProxyMode() async => 'rule';

  @override
  Future<String> getInboundMode() async => inboundMode;

  @override
  Future<void> setInboundMode(String mode) async {
    inboundModeWrites.add(mode);
    inboundMode = mode;
  }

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
  Future<int?> testNode(String uid) async {
    probedNodes.add(uid);
    return 37;
  }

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
        'nodes/flags' => () {
          final items = ((body as Map)['items'] as List).cast<Map>();
          flagRequests.add([for (final item in items) item['name'] as String]);
          return {
            'items': [
              for (final item in items.reversed)
                {
                  'key': item['key'],
                  'flag': (item['name'] as String).startsWith('TW')
                      ? '🇹🇼'
                      : '🇭🇰',
                },
            ],
          };
        }(),
        'nodes/batch-delete' => () {
          deletedNodes.add(body);
          final ids = (body as Map)['ids'] as List;
          customNodesPage1!.removeWhere((node) => ids.contains(node['id']));
          return {'success': ids.length, 'failed': 0};
        }(),
        'nodes' => () {
          final offset = int.tryParse(query?['offset'] ?? '0') ?? 0;
          if (customNodesPage1 != null) {
            final items = offset >= 50
                ? (customNodesPage2 ?? const <Map<String, Object?>>[])
                : customNodesPage1!;
            return <String, Object?>{
              'items': items,
              'total': customNodesTotal ?? items.length,
            };
          }
          return <String, Object?>{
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
          };
        }(),
        'nodes/facets' => <String, Object?>{
          'total': customNodesTotal ?? 0,
          'types': <Object?>[
            if (customNodesPage1 != null)
              <String, Object?>{'value': 'vless', 'label': 'VLESS', 'count': 2},
          ],
          'subscriptions': <Object?>[
            if (customNodesPage1 != null) ...[
              <String, Object?>{'value': '1', 'label': 'Alpha', 'count': 1},
              <String, Object?>{'value': '2', 'label': 'Beta', 'count': 1},
            ],
          ],
        },
        'runtime' => <String, Object?>{
          'status': runtimeStatus,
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
        'settings/connectivity-targets' =>
          populateTables
              ? <Object?>[
                  <String, Object?>{
                    'id': 1,
                    'name': 'Cloudflare HTTP',
                    'url': 'http://cp.cloudflare.com/generate_204',
                    'enabled': true,
                    'builtin': true,
                  },
                  <String, Object?>{
                    'id': 2,
                    'name': 'Custom Probe',
                    'url': 'https://probe.example/204',
                    'enabled': false,
                    'builtin': false,
                  },
                ]
              : <Object?>[],
        'settings/geoip-providers' => <String, Object?>{
          'items': populateTables
              ? <Object?>[
                  <String, Object?>{
                    'id': 1,
                    'name': 'LeoMoeAPI',
                    'template': 'leomoe',
                    'mapping': <String, String>{'ip': 'ip'},
                    'enabled': true,
                    'is_default': true,
                    'builtin': true,
                  },
                  <String, Object?>{
                    'id': 2,
                    'name': 'CustomGeo',
                    'template': 'custom',
                    'url': 'https://geo.example/ip',
                    'mapping': <String, String>{'ip': 'ip'},
                    'enabled': false,
                    'is_default': false,
                    'builtin': false,
                  },
                ]
              : <Object?>[],
          'templates': <Object?>[
            if (populateTables)
              <String, Object?>{'key': 'custom', 'name': 'Custom JSON'},
          ],
        },
        'settings/local-traffic-protection' => <String, Object?>{
          'supported': false,
          'enabled': false,
          'can_enable': false,
          'status': 'unsupported',
        },
        'settings/traffic-bypass' => <String, Object?>{
          'rules': populateTables
              ? <Object?>[
                  <String, Object?>{
                    'type': 'ip_cidr',
                    'value': '192.168.50.0/24',
                    'remark': 'Home NAS',
                  },
                ]
              : <Object?>[],
        },
        'settings/experimental' => <String, Object?>{
          'cache_file_enabled': true,
          'cache_file_store_fakeip': false,
          'cache_file_store_dns': false,
        },
        'settings/update' => () {
          if (method == 'PUT' && body is Map<String, Object?>) {
            updateAcceleration = '${body['acceleration'] ?? ''}';
            updateCustomMirror = '${body['custom_mirror_url'] ?? ''}';
            return <String, Object?>{'success': true};
          }
          return <String, Object?>{
            'acceleration': updateAcceleration,
            'custom_mirror_url': updateCustomMirror,
          };
        }(),
        'app/update/status' => <String, Object?>{
          'current_version': '1.0.0',
          'updating': false,
          'install_log': updateInstallLog,
        },
        'app/update' => () {
          if (method == 'POST') {
            updateInstallTriggers++;
            updateInstallLog =
                '[2026-12-13T17:30:00+0800] Update package size and SHA-256 verified\n'
                '[2026-12-13T17:30:01+0800] Android system installer opened';
            return <String, Object?>{
              'success': true,
              'message': 'The system update is being prepared',
              'version': '1.1.0',
            };
          }
          return <String, Object?>{
            'current_version': '1.0.0',
            'latest_version': '1.1.0',
            'update_available': updateAvailable,
            'can_install': updateCanInstall,
            'platform': 'android',
            'architecture': 'arm64',
            'release_url':
                'https://github.com/ackwrap/ackrun/releases/tag/v1.1.0',
            'published_at': '2026-12-01T10:00:00Z',
            'message': updateMessage,
            'updating': false,
            'install_log': updateInstallLog,
          };
        }(),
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
        'dns/servers' =>
          populateTables
              ? <Object?>[
                  <String, Object?>{
                    'id': 1,
                    'tag': 'dns_ali_udp',
                    'server_type': 'udp',
                    'address': '223.5.5.5',
                    'detour': '',
                    'address_resolver': '',
                    'address_strategy': '',
                    'strategy': '',
                    'client_subnet': '',
                    'enabled': true,
                    'options_json': '{}',
                  },
                  <String, Object?>{
                    'id': 2,
                    'tag': 'dns_cloudflare',
                    'server_type': 'https',
                    'address': 'https://cloudflare-dns.com/dns-query',
                    'detour': 'proxy',
                    'address_resolver': 'dns_ali_udp',
                    'address_strategy': '',
                    'strategy': '',
                    'client_subnet': '',
                    'enabled': true,
                    'options_json': '{}',
                  },
                ]
              : <Object?>[],
        'dns/hosts' =>
          populateTables
              ? <Object?>[
                  <String, Object?>{
                    'id': 1,
                    'domain': 'nas.home.arpa',
                    'addresses': <Object?>['192.168.50.10'],
                    'comment': 'Local NAS',
                    'enabled': true,
                  },
                ]
              : <Object?>[],
        'dns/rules' =>
          populateTables
              ? <Object?>[
                  <String, Object?>{
                    'id': 1,
                    'priority': 1,
                    'enabled': true,
                    'rule_type': 'default',
                    'server': 'dns_ali_udp',
                    'disable_cache': false,
                    'rewrite_ttl': 0,
                    'client_subnet': '',
                    'conditions_json': '{"domain_suffix":["localhost","lan"]}',
                  },
                ]
              : <Object?>[],
        'node-groups' =>
          populateTables
              ? <Object?>[
                  <String, Object?>{
                    'id': 1,
                    'name': '香港节点',
                    'type': 'selector',
                    'filter_protocols': '',
                    'filter_subscriptions': '',
                    'filter_include': 'HK|香港|HongKong',
                    'filter_exclude': '免费|到期',
                    'node_uids': '',
                    'enabled': true,
                    'tolerance': 100,
                    'priority': 1,
                    'test_interval': 300,
                    'test_url': 'https://www.gstatic.com/generate_204',
                    'matched_node_count': 5,
                  },
                ]
              : <Object?>[],
        'rules/geo' => <Object?>[
          if (populateTables)
            for (final (id, type) in [(1, 'geoip'), (2, 'geosite')])
              <String, Object?>{
                'id': id,
                'name': 'SagerNet',
                'type': type,
                'available': true,
                'sync_status': 'idle',
                'local_path': '$type.db',
              },
        ],
        'rules' =>
          populateTables
              ? <Object?>[
                  <String, Object?>{
                    'id': 1,
                    'name': '广告拦截',
                    'enabled': true,
                    'priority': 1,
                    'rule_type': 'geosite',
                    'values': <Object?>['category-ads-all'],
                    'outbound': 'block',
                    'invert': false,
                    'system_key': 'ad_block',
                    'is_system': true,
                  },
                  <String, Object?>{
                    'id': 2,
                    'name': 'Direct LAN Domains',
                    'enabled': true,
                    'priority': 2,
                    'rule_type': 'domain_suffix',
                    'values': <Object?>['home.arpa', 'internal.lan'],
                    'outbound': 'direct',
                    'invert': false,
                    'is_system': false,
                  },
                ]
              : <Object?>[],
        _ => <Object?>[],
      };

  @override
  WorkspaceManagementCall get managementCall =>
      (route, {body}) => workspaceRequest(route.method, route.bind(const {}));

  @override
  Stream<RealtimeEvent> events({LogSource? Function()? logSource}) {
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
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text(strings.routeTracking), findsNothing);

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
      expect(find.byKey(const ValueKey('desktop-nav-ackTier')), findsOneWidget);
      for (final hidden in ['nodeEntries', 'sshHosts']) {
        expect(find.byKey(ValueKey('desktop-nav-$hidden')), findsNothing);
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

  testWidgets('VPN errors follow the panel language, not Android', (
    tester,
  ) async {
    initializeDesktopLanguage([const Locale('en')]);
    addTearDown(() => initializeDesktopLanguage([const Locale('zh')]));
    final api = _Api();
    messenger.setMockMethodCallHandler(channel, (_) async => _ready);
    await tester.pumpWidget(
      AckwrapMobile(apiFactory: (_, _) => api, probe: _noopProbe),
    );
    await tester.pumpAndSettle();
    const zh = '没有可用节点，请先添加订阅或手动添加节点，并确保节点已启用。';
    const en =
        'Add a subscription or a node manually, then enable at least one node.';
    await publish({..._ready, 'error': zh, 'errorZh': zh, 'errorEn': en});
    await tester.pumpAndSettle();
    expect(find.text(en), findsOneWidget);
    expect(find.text(zh), findsNothing);
    initializeDesktopLanguage([const Locale('zh')]);
    await tester.pumpAndSettle();
    expect(find.text(zh), findsOneWidget);
    expect(find.text(en), findsNothing);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text(zh), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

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
    'iOS resume keeps the settings page and scroll offset across a new local listener',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 600);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      var state = _ready;
      messenger.setMockMethodCallHandler(channel, (_) async => state);
      final api = _Api();
      await tester.pumpWidget(
        AckwrapMobile(apiFactory: (_, _) => api, probe: _noopProbe),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('mobile-tab-3')));
      await tester.pumpAndSettle();
      final settings = find.byType(SettingsPage);
      final page = tester.state(settings);
      final scroll = tester.state<ScrollableState>(
        find
            .descendant(
              of: settings,
              matching: find.byWidgetPredicate(
                (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
              ),
            )
            .first,
      );
      scroll.position.jumpTo(100);
      await tester.pumpAndSettle();
      final offset = scroll.position.pixels;
      expect(offset, greaterThan(0));

      final lifecycle = tester.binding.handleAppLifecycleStateChanged;
      lifecycle(AppLifecycleState.inactive);
      lifecycle(AppLifecycleState.hidden);
      lifecycle(AppLifecycleState.paused);
      state = {'pending': true, 'connected': false};
      await publish(state);
      await tester.pump(const Duration(seconds: 30));
      expect(page.mounted, isTrue);
      expect(api.closed, isFalse);
      final reads = api.reads;
      lifecycle(AppLifecycleState.hidden);
      lifecycle(AppLifecycleState.inactive);
      lifecycle(AppLifecycleState.resumed);
      await tester.pump();
      expect(api.reads, reads);
      state = {
        ..._ready,
        'endpoint': 'http://127.0.0.1:43211',
        'token': 'new-fixture',
      };
      await publish(state);
      await tester.pumpAndSettle();
      expect(tester.state(settings), same(page));
      expect(scroll.position.pixels, closeTo(offset, 0.1));
      expect(api.reads, greaterThan(reads));
      await tester.pumpWidget(const SizedBox.shrink());
      expect(api.closed, isTrue);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'iOS resume uses the replacement listener and rejects malformed updates',
    (tester) async {
      final overrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = overrides);
      Future<HttpServer> listen(String id) async {
        final server = (await tester.runAsync(
          () => HttpServer.bind(InternetAddress.loopbackIPv4, 0),
        ))!;
        addTearDown(() => tester.runAsync(() => server.close(force: true)));
        server.listen((request) async {
          final response = request.response;
          response.headers.contentType = ContentType.json;
          if (request.uri.path == '/api/v1/runtime' &&
              request.headers.value(HttpHeaders.authorizationHeader) ==
                  'Bearer $id') {
            response.write(
              jsonEncode({
                'status': 'stopped',
                'core_mode': 'embedded',
                'platform': 'ios',
                'version': id,
              }),
            );
          } else {
            response.statusCode = HttpStatus.notFound;
            response.write('{}');
          }
          await response.close();
        });
        return server;
      }

      final first = await listen('first');
      final second = await listen('second');
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => {
          ..._ready,
          'endpoint': 'http://127.0.0.1:${first.port}',
          'token': 'first',
        },
      );
      final vpn = VpnController()..attach();
      addTearDown(vpn.dispose);
      Future<void> waitForVersion(String id) async {
        for (var i = 0; i < 100; i++) {
          await tester.pump(const Duration(milliseconds: 10));
          if (vpn.session?.runtime?.version == id) return;
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
        }
        fail('No runtime response from the $id test listener');
      }

      await waitForVersion('first');
      final original = vpn.session!;
      vpn.setVisible(false);
      await publish({'pending': true});
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => {
          ..._ready,
          'endpoint': 'http://127.0.0.1:${second.port}',
          'token': 'second',
        },
      );
      vpn.setVisible(true);
      await waitForVersion('second');
      expect(vpn.session, same(original));
      expect(vpn.session?.endpoint?.port, second.port);
      await publish({'pending': true});
      await publish({..._ready, 'endpoint': 'http://example.invalid:43211'});
      expect(vpn.session, isNull);
      expect(vpn.unavailable, isTrue);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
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

  testWidgets(
    'rotating across 650px with drawer open resets _drawerOpen so back returns to overview',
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

      await tester.tap(find.byKey(const ValueKey('mobile-tab-3')));
      await tester.pumpAndSettle();
      expect(find.byType(SettingsPage), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('mobile-tab-4')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('drawer-close')), findsOneWidget);

      tester.view.physicalSize = const Size(720, 360);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('drawer-close')), findsNothing);

      tester.view.physicalSize = const Size(360, 720);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('drawer-close')), findsNothing);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(OverviewPage), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('glass panels cover configuration, logs and both Geo queries', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(380, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    initializeDesktopLanguage([const Locale('zh')]);
    messenger.setMockMethodCallHandler(channel, (_) async => _ready);
    final api = _Api()..populateTables = true;
    await tester.pumpWidget(
      AckwrapMobile(apiFactory: (_, _) => api, probe: _noopProbe),
    );
    await tester.pumpAndSettle();
    Finder keyed(String name) => find.byKey(ValueKey(name));
    Future<void> tap(String name) async {
      await tester.ensureVisible(keyed(name));
      await tester.tap(keyed(name));
      await tester.pumpAndSettle();
    }

    Future<void> open(String page) async {
      await tap('mobile-tab-4');
      await tap('desktop-nav-$page');
    }

    void expectGlass(String key) {
      expect(
        find.descendant(of: keyed(key), matching: find.byType(AckwrapGlass)),
        findsWidgets,
      );
    }

    void expectGlassField(String key) {
      final field = find
          .descendant(of: keyed(key), matching: find.byType(InputDecorator))
          .first;
      expect(
        tester.widget<InputDecorator>(field).decoration.fillColor!.a,
        lessThan(1),
      );
    }

    await tap('theme-picker');
    await tap('theme-glass');
    await open('configuration');
    expectGlass('config-parameters');
    expectGlass('config-module-section');
    expectGlassField('generation-mixed-port');
    expect(
      tester.getSize(keyed('config-module-section')).height,
      lessThan(240),
    );
    await tap('config-local-tools');
    expect(tester.takeException(), isNull);
    await open('logs');
    expectGlass('logs-card');
    final viewport = tester.widget<Container>(keyed('logs-viewport'));
    expect((viewport.decoration! as BoxDecoration).color!.a, lessThan(1));
    await tap('logs-source-app');
    expect(
      tester.widget<AckwrapChoice>(keyed('logs-source-app')).selected,
      isTrue,
    );
    await tap('mobile-tab-2');
    await tap('routing-geo-disclosure');
    expectGlass('routing-geo-section');
    for (final (id, key) in [
      (1, 'geo-lookup-target'),
      (2, 'geosite-lookup-tag'),
    ]) {
      final surface = find
          .descendant(
            of: keyed('geo-asset:$id'),
            matching: find.byType(DecoratedBox),
          )
          .first;
      final box = tester.widget<DecoratedBox>(surface);
      expect((box.decoration as BoxDecoration).color!.a, lessThan(1));
      expect(keyed(key), findsNothing);
      await tap('geo-query:$id');
      expectGlassField(key);
    }
    tester.view.physicalSize = const Size(1180, 820);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await tester.pumpAndSettle();
    expectGlass('routing-geo-section');
    expectGlassField('geo-lookup-target');
    expectGlassField('geosite-lookup-tag');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('glass slides and stretches between mobile and node tabs', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(380, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    initializeDesktopLanguage([const Locale('zh')]);
    messenger.setMockMethodCallHandler(channel, (_) async => _ready);
    final api = _Api()..populateTables = true;
    await tester.pumpWidget(
      AckwrapMobile(apiFactory: (_, _) => api, probe: _noopProbe),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('theme-picker')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('theme-glass')));
    await tester.pumpAndSettle();

    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures();
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pump();
    final indicators = find.byKey(const ValueKey('glass-indicator'));
    Rect bottom() => tester.getRect(indicators.last);
    Rect header() => tester.getRect(indicators.first);
    expect(find.byKey(const ValueKey('glass-dock-ink')), findsOneWidget);
    final origin = bottom();
    await tester.tap(find.byKey(const ValueKey('mobile-tab-1')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    final moving = bottom();
    expect(moving.width, greaterThan(origin.width * 1.2));
    expect(moving.height, greaterThan(origin.height));
    expect(moving.center.dx, greaterThan(origin.center.dx));
    await tester.pump(const Duration(milliseconds: 440));
    await tester.pump();
    expect(bottom().center.dx, greaterThan(moving.center.dx));
    expect(bottom().width, closeTo(origin.width, .1));
    expect(bottom().height, closeTo(origin.height, .1));

    for (final label in [strings.groupNodes, strings.nodeList]) {
      final from = header();
      await tester.tap(find.text(label));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(header().width, greaterThan(from.width * 1.2));
      await tester.pump(const Duration(milliseconds: 440));
      await tester.pump();
      expect(header().width, closeTo(from.width, .1));
      expect(
        header().center.dx,
        closeTo(
          tester.getCenter(find.widgetWithText(AckwrapChoice, label)).dx,
          .1,
        ),
      );
    }
    Offset tab(int index) =>
        tester.getCenter(find.byKey(ValueKey('mobile-tab-$index')));
    final cancel = await tester.startGesture(tab(1));
    await cancel.moveTo(tab(2));
    await tester.pump();
    await cancel.moveTo(tab(3));
    await tester.pump();
    expect(bottom().center.dx, closeTo(tab(3).dx, 1));
    expect(find.byKey(const ValueKey('node-list-card')), findsOneWidget);
    await cancel.cancel();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 480));
    expect(bottom().center.dx, closeTo(tab(1).dx, 1));
    final swipe = await tester.startGesture(tab(1));
    await swipe.moveTo(tab(2));
    await tester.pump();
    await swipe.moveTo(tab(3));
    await tester.pump();
    await swipe.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 480));
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(bottom().center.dx, closeTo(tab(3).dx, 1));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'early in-session theme, language and motion changes win over delayed filesDir load and persist',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 720);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      initializeDesktopLanguage([const Locale('zh')]);
      addTearDown(() => initializeDesktopLanguage([const Locale('zh')]));

      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('ackwrap-mobile-prefs-'),
      ))!;
      addTearDown(() => tester.runAsync(() => dir.delete(recursive: true)));
      final sep = Platform.pathSeparator;
      await tester.runAsync(() async {
        await File('${dir.path}${sep}theme').writeAsString('dark');
        await File('${dir.path}${sep}language').writeAsString('zh');
        await File('${dir.path}${sep}motion').writeAsString('false');
      });

      messenger.setMockMethodCallHandler(channel, (_) async => _ready);
      await tester.pumpWidget(
        AckwrapMobile(apiFactory: (_, _) => _Api(), probe: _noopProbe),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('theme-picker')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('theme-glass')));
      await tester.pumpAndSettle();
      expect(
        AckwrapTokens.of(
          tester.element(find.byKey(const ValueKey('mobile-tab-3'))),
        ).glass,
        isTrue,
      );
      await tester.tap(find.byKey(const ValueKey('theme-picker')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('theme-light')));
      await tester.pumpAndSettle();
      expect(
        tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
        ThemeMode.light,
      );

      await tester.tap(find.byKey(const ValueKey('mobile-tab-3')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('desktop-simplified-motion')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('desktop-language')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('English').hitTestable().last);
      await tester.pumpAndSettle();
      expect(desktopLocale.languageCode, 'en');

      ({String theme, String language, String motion})? persisted;
      await tester.runAsync(() async {
        await publish({..._ready, 'filesDir': dir.path});
        for (var i = 0; i < 60; i++) {
          final current = (
            theme: (await File('${dir.path}${sep}theme').readAsString()).trim(),
            language: (await File(
              '${dir.path}${sep}language',
            ).readAsString()).trim(),
            motion: (await File(
              '${dir.path}${sep}motion',
            ).readAsString()).trim(),
          );
          persisted = current;
          if (current.theme == 'light' &&
              current.language == 'en' &&
              current.motion == 'true') {
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
      });
      await tester.pumpAndSettle();

      expect(
        tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
        ThemeMode.light,
      );
      expect(desktopLocale.languageCode, 'en');
      expect(
        tester
            .widget<SwitchListTile>(
              find.byKey(const ValueKey('desktop-simplified-motion')),
            )
            .value,
        isTrue,
      );

      expect(persisted!.theme, 'light');
      expect(persisted!.language, 'en');
      expect(persisted!.motion, 'true');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'phone node flags and swipe actions target one row even with shared UIDs',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      initializeDesktopLanguage([const Locale('zh')]);
      final api = _Api()
        ..customNodesPage1 = [
          for (final (i, label) in [
            'hk-alpha',
            'TW-beta',
            '🇯🇵 Tokyo',
          ].indexed)
            {
              'id': i + 11,
              'uid': i == 2 ? '1111111111111111' : '0123456789abcdef',
              'name': label,
              'type': 'vless',
              'subscription_id': i + 1,
              'subscription_name': 'Fixture $i',
              'latency_ms': 0,
              'status': 'unknown',
              'enabled': true,
              'preferred': false,
            },
        ];
      messenger.setMockMethodCallHandler(channel, (_) async => _ready);
      await tester.pumpWidget(
        AckwrapMobile(apiFactory: (_, _) => api, probe: _noopProbe),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('mobile-tab-1')));
      await tester.pumpAndSettle();
      expect(api.flagRequests, [
        ['hk-alpha', 'TW-beta'],
      ]);
      expect(
        tester
            .widgetList<AckwrapCountryFlag>(find.byType(AckwrapCountryFlag))
            .map((flag) => flag.countryCode),
        ['HK', 'TW', 'JP'],
      );

      Future<void> swipe(String name, double dx) async {
        await tester.drag(find.text(name), Offset(dx, 0));
        await tester.pumpAndSettle();
      }

      final firstRow = tester.getCenter(find.text('hk-alpha'));
      await swipe('hk-alpha', -265);
      expect(tester.getCenter(find.text('hk-alpha')), firstRow);
      expect(find.text('探测'), findsOneWidget);
      expect(find.text(strings.delete), findsOneWidget);
      expect(
        tester.widget<Text>(find.text(strings.delete)).style?.color,
        Colors.white,
      );
      expect(
        tester
            .widget<Material>(
              find
                  .ancestor(
                    of: find.text(strings.delete),
                    matching: find.byType(Material),
                  )
                  .first,
            )
            .color,
        const Color(0xffcf252e),
      );
      expect(api.deletedNodes, isEmpty);
      await tester.dragFrom(firstRow, const Offset(165, 0));
      await tester.pumpAndSettle();
      expect(find.text(strings.delete), findsNothing);
      await swipe('hk-alpha', -180);
      await tester.tapAt(firstRow);
      await tester.pumpAndSettle();
      expect(find.text('探测'), findsNothing);
      expect(find.text(strings.routeTracking), findsNothing);
      await tester.tap(find.text('TW-beta'));
      await tester.pumpAndSettle();
      final sheet = find.byKey(const ValueKey('node-action-sheet'));
      expect(
        find.descendant(of: sheet, matching: find.text('TW-beta')),
        findsOneWidget,
      );
      for (final action in [
        strings.routeTracking,
        strings.iP,
        strings.details,
        strings.disableAction,
      ]) {
        expect(
          find.descendant(of: sheet, matching: find.text(action)).hitTestable(),
          findsOneWidget,
        );
      }
      expect(find.textContaining('unknown'), findsNothing);
      await tester.tap(
        find.descendant(of: sheet, matching: find.text(strings.details)),
      );
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);
      expect(find.byKey(const ValueKey('node-detail-dialog')), findsOneWidget);
      expect(find.text(strings.name2('TW-beta')), findsOneWidget);
      expect(find.text(strings.status2(strings.notTested)), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(tester.getCenter(find.text('hk-alpha')), firstRow);
      await swipe('hk-alpha', -180);
      await swipe('TW-beta', -180);
      expect(find.text(strings.delete), findsOneWidget);
      await tester.tap(find.text(strings.delete));
      await tester.pumpAndSettle();
      expect(
        find.text(strings.confirmDeleteNamedItem('TW-beta')),
        findsOneWidget,
      );
      await tester.tap(find.text(strings.cancel));
      await tester.pumpAndSettle();
      expect(api.deletedNodes, isEmpty);
      expect(find.text(strings.delete), findsNothing);
      await swipe('hk-alpha', -180);
      await tester.tap(find.text('探测'));
      await tester.pumpAndSettle();
      expect(api.probedNodes, ['0123456789abcdef']);
      expect(find.text('探测'), findsNothing);
      expect(api.flagRequests, hasLength(1));
      await swipe('TW-beta', -180);
      await tester.tap(find.text(strings.delete));
      await tester.pumpAndSettle();
      await tester.tap(find.text(strings.delete));
      await tester.pumpAndSettle();
      expect(api.deletedNodes, [
        {
          'ids': [12],
        },
      ]);
      expect(find.text('TW-beta'), findsNothing);
      expect(find.text('hk-alpha'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'mobile node table isolates duplicate uids, resets on page offset, scales at 1.3x, and separates 5 filter selects',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(340, 760);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      initializeDesktopLanguage([const Locale('en')]);
      addTearDown(() => initializeDesktopLanguage([const Locale('zh')]));

      final api = _Api()
        ..customNodesTotal = 60
        ..customNodesPage1 = [
          {
            'id': 11,
            'uid': 'dup-uid-00000001',
            'name': 'HK Alpha',
            'type': 'vless',
            'subscription_id': 1,
            'subscription_name': 'Alpha',
            'latency_ms': 1234,
            'status': 'available',
            'enabled': true,
            'preferred': true,
          },
          {
            'id': 12,
            'uid': 'dup-uid-00000001',
            'name': 'HK Beta',
            'type': 'vless',
            'subscription_id': 2,
            'subscription_name': 'Beta',
            'latency_ms': 88,
            'status': 'available',
            'enabled': true,
            'preferred': false,
          },
        ]
        ..customNodesPage2 = [
          {
            'id': 21,
            'uid': 'page2-uid-000001',
            'name': 'JP Page2',
            'type': 'trojan',
            'subscription_id': 1,
            'subscription_name': 'Alpha',
            'latency_ms': 60,
            'status': 'available',
            'enabled': true,
            'preferred': false,
          },
        ];

      messenger.setMockMethodCallHandler(channel, (_) async => _ready);
      await tester.pumpWidget(
        AckwrapMobile(apiFactory: (_, _) => api, probe: _noopProbe),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('mobile-tab-1')));
      await tester.pumpAndSettle();
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      await tester.pumpAndSettle();
      expect(find.text('1234 ms'), findsOneWidget);
      expect(find.text(strings.operation), findsOneWidget);

      await tester.tap(find.text('HK Alpha'));
      await tester.pumpAndSettle();
      expect(find.text(strings.routeTracking), findsOneWidget);
      await tester.tap(find.byType(CloseButton));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('node-action-sheet')), findsNothing);

      final nextPage = _byTooltip(desktopPaginationLabels.nextPage);
      await tester.ensureVisible(nextPage);
      await tester.tap(nextPage);
      await tester.pumpAndSettle();
      expect(find.text('JP Page2'), findsOneWidget);

      final prevPage = _byTooltip(desktopPaginationLabels.previousPage);
      await tester.ensureVisible(prevPage);
      await tester.tap(prevPage);
      await tester.pumpAndSettle();
      expect(find.text('HK Alpha'), findsOneWidget);
      expect(find.text(strings.routeTracking), findsNothing);

      final filterToggle = find.byKey(
        const ValueKey('mobile-node-filters-toggle'),
      );
      await tester.ensureVisible(filterToggle);
      await tester.tap(filterToggle);
      await tester.pumpAndSettle();
      final subWidth = tester
          .getSize(find.byKey(const ValueKey('node-filter-subscription')))
          .width;
      final enabledWidth = tester
          .getSize(find.byKey(const ValueKey('node-filter-enabled')))
          .width;
      final preferredWidth = tester
          .getSize(find.byKey(const ValueKey('node-filter-preferred')))
          .width;
      expect(enabledWidth, closeTo(subWidth, 1));
      expect(preferredWidth, closeTo(subWidth, 1));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'mobile blocks configuration Mixed mode, scopes dialog IME focus, and hides desktop-only update & bypass items',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 760);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      initializeDesktopLanguage([const Locale('en')]);
      addTearDown(() => initializeDesktopLanguage([const Locale('zh')]));

      final api = _Api()
        ..runtimeStatus = 'stopped'
        ..hasConfig = true;
      messenger.setMockMethodCallHandler(channel, (_) async => _ready);
      await tester.pumpWidget(
        AckwrapMobile(apiFactory: (_, _) => api, probe: _noopProbe),
      );
      await tester.pumpAndSettle();

      // Search dialog (Traffic Insights) must NOT auto-open soft keyboard.
      final insightsButton = find.byKey(
        const ValueKey('open-traffic-insights'),
      );
      await tester.ensureVisible(insightsButton);
      await tester.tap(insightsButton);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('traffic-insights-dialog')),
        findsOneWidget,
      );
      expect(tester.testTextInput.isVisible, isFalse);
      Navigator.of(
        tester.element(find.byKey(const ValueKey('traffic-insights-dialog'))),
      ).pop();
      await tester.pumpAndSettle();

      // Empty primary input dialog (MixedAuthDialog) MUST auto-open soft keyboard.
      final moreActions = find.byTooltip(strings.moreCoreActions);
      await tester.ensureVisible(moreActions);
      await tester.tap(moreActions);
      await tester.pumpAndSettle();
      await tester.tap(find.text(strings.mixedAuthentication));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('mixed-auth-dialog')), findsOneWidget);
      expect(tester.testTextInput.isVisible, isTrue);
      Navigator.of(
        tester.element(find.byKey(const ValueKey('mixed-auth-dialog'))),
      ).pop();
      await tester.pumpAndSettle();

      // ConfigurationPage blocks switching inbound mode to 'mixed' on mobile.
      await tester.tap(find.byKey(const ValueKey('mobile-tab-4')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('desktop-nav-configuration')));
      await tester.pumpAndSettle();
      final localTools = find.byKey(const ValueKey('config-local-tools'));
      await tester.ensureVisible(localTools);
      await tester.tap(localTools);
      await tester.pumpAndSettle();
      final mixedInbound = find.descendant(
        of: find.byKey(const ValueKey('config-mode-inbound')),
        matching: find.text('Mixed'),
      );
      await tester.ensureVisible(mixedInbound);
      await tester.tap(mixedInbound);
      await tester.pumpAndSettle();
      expect(
        find.text('System VPN requires TUN or TUN + Mixed.'),
        findsOneWidget,
      );
      expect(api.inboundModeWrites, isEmpty);

      // Settings -> Traffic Exclusions: omits Linux interface subtitle & dropdown-first editor omits process + interface and doesn't pop IME.
      await tester.tap(find.byKey(const ValueKey('mobile-tab-3')));
      await tester.pumpAndSettle();
      final bypassTab = find.byKey(const ValueKey('settings-bypass'));
      await tester.ensureVisible(bypassTab);
      await tester.tap(bypassTab);
      await tester.pumpAndSettle();
      expect(
        find.text(strings.interfaceExclusionAlsoBypassesIpCidr),
        findsNothing,
      );
      await tester.tap(find.byKey(const ValueKey('traffic-bypass-add')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('traffic-bypass-dialog')),
        findsOneWidget,
      );
      expect(tester.testTextInput.isVisible, isFalse);
      await tester.tap(find.byKey(const ValueKey('traffic-bypass-type')));
      await tester.pumpAndSettle();
      expect(find.text(strings.processName).hitTestable(), findsNothing);
      expect(find.text(strings.networkInterface).hitTestable(), findsNothing);
      expect(find.text(strings.domainSuffix).hitTestable(), findsWidgets);
      await tester.tap(find.text(strings.domainSuffix).hitTestable().last);
      await tester.pumpAndSettle();
      Navigator.of(
        tester.element(find.byKey(const ValueKey('traffic-bypass-dialog'))),
      ).pop();
      await tester.pumpAndSettle();

      // Settings -> Update: exposes download acceleration card and Android APK installation handoff on mobile.
      final updateTab = find.byKey(const ValueKey('settings-update'));
      await tester.ensureVisible(updateTab);
      await tester.tap(updateTab);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('update-preferences-card')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('update-check')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('update-install')), findsOneWidget);
      expect(find.byKey(const ValueKey('update-copy-notes')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('update-install')));
      await tester.pumpAndSettle();
      expect(find.text(strings.appUpdateConfirmBodyMobile), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('update-confirm-install')));
      await tester.pumpAndSettle();
      expect(api.updateInstallTriggers, 1);
      expect(find.text(strings.appUpdateInstallerLaunched), findsOneWidget);
      expect(
        find.textContaining('Android system installer opened'),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'mobile SSH workbench shows single top bar + SFTP switcher, supports touch folder/file navigation & SAF save, and quick Shell closes on back',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 740);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      initializeDesktopLanguage([const Locale('en')]);
      addTearDown(() => initializeDesktopLanguage([const Locale('zh')]));

      final hostsApi = _FakeSshHostsApi();
      final sftpApi = _FakeSshSftpApi();
      final sessionsApi = _FakeSshSessionsApi(sftpApi);
      Future<Object?> dummyRequest(
        String _,
        List<String> _, {
        Map<String, String>? query,
        Object? body,
      }) async => <String, Object?>{
        'enabled': false,
        'token_configured': false,
        'endpoint_path': '/mcp/ssh',
        'local_enabled': false,
        'local_name': 'Host',
      };

      await tester.pumpWidget(
        MaterialApp(
          theme: ackwrapTheme(Brightness.dark, density: AckwrapDensity.mobile),
          localizationsDelegates: desktopLocalizationDelegates,
          supportedLocales: supportedDesktopLocales,
          locale: desktopLocale,
          builder: (_, child) => SystemVpnScope(
            connected: false,
            pending: false,
            label: 'Connect VPN',
            toggle: () {},
            child: AckwrapToastHost(child: child!),
          ),
          home: Builder(
            builder: (homeContext) => Scaffold(
              body: SshHostsPage(
                api: hostsApi,
                entries: NodeEntriesApi(dummyRequest),
                settings: DesktopSettingsApi(dummyRequest),
                sessions: sessionsApi,
                endpoint: Uri.parse('http://127.0.0.1:43210'),
                refreshRevision: 0,
                openWorkbench: (host) => Navigator.of(homeContext).push<void>(
                  MaterialPageRoute<void>(
                    builder: (routeContext) => Scaffold(
                      appBar: AppBar(title: Text(host.name)),
                      body: SafeArea(
                        child: SshSessionView(
                          hostId: host.id,
                          hostName: host.name,
                          hosts: hostsApi,
                          sessions: sessionsApi,
                          workbench: true,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Expand host row in compact table, then verify Quick Shell dialog closes on Android system back.
      await tester.tap(find.text('Edge Router'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(strings.shell));
      await tester.pumpAndSettle();
      expect(find.text(strings.quickShell), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text(strings.quickShell), findsNothing);

      // Mobile Workbench shows single AppBar (no Quick Shell header), Terminal/SFTP switcher, and Reconnect.
      await tester.tap(find.text('Edge Router'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(strings.workbench));
      await tester.pumpAndSettle();
      expect(find.text(strings.quickShell), findsNothing);
      final sftpSegment = find.descendant(
        of: find.byType(SegmentedButton<bool>),
        matching: find.text(strings.sftpFiles),
      );
      expect(find.text(strings.terminal), findsOneWidget);
      expect(sftpSegment, findsOneWidget);
      expect(find.byTooltip(strings.reconnect), findsOneWidget);

      // Switch to SFTP Files and navigate directories via touch.
      await tester.tap(sftpSegment);
      await tester.pumpAndSettle();
      expect(find.text('logs'), findsOneWidget);
      expect(find.text('notes.txt'), findsOneWidget);

      // Single-tap directory row selects, second tap enters directory.
      await tester.tap(find.byKey(const ValueKey('ssh-sftp-entry-logs')));
      await tester.pumpAndSettle();
      expect(sftpApi.currentPath, '/root');
      await tester.tap(find.byKey(const ValueKey('ssh-sftp-entry-logs')));
      await tester.pumpAndSettle();
      expect(sftpApi.currentPath, '/root/logs');

      // Navigate back up and test 1-tap chevron folder open + tap-twice text open.
      await tester.tap(find.byTooltip(strings.parentDirectory));
      await tester.pumpAndSettle();
      expect(sftpApi.currentPath, '/root');
      await tester.tap(find.byKey(const ValueKey('ssh-sftp-open-logs')));
      await tester.pumpAndSettle();
      expect(sftpApi.currentPath, '/root/logs');
      await tester.tap(find.byTooltip(strings.parentDirectory));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('ssh-sftp-entry-notes.txt')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ssh-sftp-entry-notes.txt')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('hello mobile sftp'), findsOneWidget);
      Navigator.of(tester.element(find.text('hello mobile sftp'))).pop();
      await tester.pumpAndSettle();

      // Close workbench route.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      // Direct SshSftpPane mobile SAF download streams bytes cleanly.
      String? savedName;
      List<int>? savedBytes;
      await tester.pumpWidget(
        MaterialApp(
          theme: ackwrapTheme(Brightness.dark, density: AckwrapDensity.mobile),
          localizationsDelegates: desktopLocalizationDelegates,
          supportedLocales: supportedDesktopLocales,
          locale: desktopLocale,
          home: SystemVpnScope(
            connected: false,
            pending: false,
            label: 'Connect VPN',
            toggle: () {},
            child: Scaffold(
              body: SshSftpPane(
                api: sftpApi,
                active: () => true,
                saveMobileDownload: (fileName, bytes) async {
                  savedName = fileName;
                  savedBytes = bytes;
                  return true;
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ssh-sftp-entry-notes.txt')));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip(strings.downloadFile));
      await tester.pumpAndSettle();
      expect(savedName, 'notes.txt');
      expect(utf8.decode(savedBytes!), 'hello mobile sftp');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('mobile opens the inline policy panel and returns to nodes', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 640);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    tester.platformDispatcher.textScaleFactorTestValue = 1.25;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    initializeDesktopLanguage([const Locale('zh')]);
    final api = _Api()
      ..runtimeStatus = 'running'
      ..groups = const [
        ProxyGroup(
          name: 'Pool',
          type: 'Selector',
          members: ['Alpha', 'Beta'],
          selected: 'Alpha',
          memberDetails: {
            'Alpha': ProxyMemberDetail(
              name: 'Alpha',
              type: 'Selector',
              isGroup: true,
              resolvedName: '🇯🇵 Tokyo',
              delayMs: 57,
            ),
          },
        ),
      ];
    messenger.setMockMethodCallHandler(channel, (_) async => _ready);
    await tester.pumpWidget(
      AckwrapMobile(apiFactory: (_, _) => api, probe: _noopProbe),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('mobile-tab-1')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('策略面板'));
    await tester.tap(find.text('策略面板'));
    await tester.pumpAndSettle();
    // At 1.25x text scale the toolbar keeps a full-size, labelled icon button.
    expect(find.byTooltip(strings.testAll).hitTestable(), findsOneWidget);
    expect(find.text('Pool'), findsOneWidget);
    expect(find.byType(Dialog), findsNothing);
    await tester.tap(find.text('Pool'));
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byKey(const ValueKey(('Pool', 'Beta')))),
      tester.getSize(find.byKey(const ValueKey(('Pool', 'Alpha')))),
    );
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.text('节点列表'));
    await tester.tap(find.text('节点列表'));
    await tester.pumpAndSettle();
    expect(find.text('Pool'), findsNothing);
    expect(find.byKey(const ValueKey('node-search')), findsOneWidget);
  });

  testWidgets(
    'mobile node groups, routing, DNS, and settings render compact tables without card bloat or overflow',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 640);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      tester.platformDispatcher.textScaleFactorTestValue = 1.25;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      initializeDesktopLanguage([const Locale('zh')]);

      final api = _Api()..populateTables = true;
      messenger.setMockMethodCallHandler(channel, (call) async => _ready);

      await tester.pumpWidget(
        AckwrapMobile(apiFactory: (_, _) => api, probe: _noopProbe),
      );
      await tester.pumpAndSettle();

      Future<void> tab(int index) async {
        await tester.tap(find.byKey(ValueKey('mobile-tab-$index')));
        await tester.pumpAndSettle();
      }

      // 1. Node Groups compact mobile table + inline expansion.
      await tab(1);
      await tester.tap(find.text('节点分组'));
      await tester.pumpAndSettle();
      expect(find.byType(AckwrapMobileTable), findsOneWidget);
      expect(find.byType(AckwrapTableCard), findsNothing);
      expect(find.text('香港节点'), findsOneWidget);
      await tester.tap(find.text('香港节点'));
      await tester.pumpAndSettle();
      expect(find.textContaining('HK|香港|HongKong'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 2. Routing rules open a bottom sheet and preserve the list on return.
      await tab(2);
      expect(find.byType(AckwrapMobileTable), findsWidgets);
      expect(find.byType(AckwrapTableCard), findsNothing);
      expect(find.text('Direct LAN Domains'), findsOneWidget);
      await tester.tap(find.text('Direct LAN Domains'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('routing-edit:2')), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('routing-edit:2')), findsNothing);
      expect(find.text('Direct LAN Domains'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 3. DNS Management: Global Settings & DNS Mode collapsed by default, plus 3 compact mobile tables.
      await tab(4);
      final dnsNav = find.byKey(const ValueKey('desktop-nav-dns'));
      await tester.ensureVisible(dnsNav);
      await tester.tap(dnsNav);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('dns-global-disclosure')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('dns-mode-disclosure')), findsOneWidget);
      expect(find.byKey(const ValueKey('dns-global-cache')), findsNothing);
      expect(find.byKey(const ValueKey('dns-global-mode')), findsNothing);
      expect(find.byType(AckwrapMobileTable), findsNWidgets(3));
      expect(find.byType(AckwrapTableCard), findsNothing);
      expect(find.text('dns_ali_udp'), findsOneWidget);
      expect(find.text('nas.home.arpa'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('dns-global-disclosure')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('dns-global-cache')), findsOneWidget);
      final modeDisclosure = find.byKey(const ValueKey('dns-mode-disclosure'));
      await tester.ensureVisible(modeDisclosure);
      await tester.tap(modeDisclosure);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('dns-global-mode')), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 4. Settings (Connectivity Targets, GeoIP Providers, Traffic Bypass) compact mobile tables.
      await tab(3);
      expect(find.byType(AckwrapMobileTable), findsNWidgets(2));
      expect(find.byType(AckwrapTableCard), findsNothing);
      expect(find.text('LeoMoeAPI'), findsOneWidget);
      expect(find.text('Cloudflare HTTP'), findsOneWidget);
      expect(tester.takeException(), isNull);

      final bypassCategory = find.byKey(const ValueKey('settings-bypass'));
      await tester.ensureVisible(bypassCategory);
      await tester.tap(bypassCategory);
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('traffic-bypass-list')),
          matching: find.text('192.168.50.0/24'),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'mobile AckTier hides policy tab for ordinary member and reveals compact ACL workbench when paired or P2P admin',
    (tester) async {
      HttpOverrides.global = null;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 720);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      initializeDesktopLanguage([const Locale('zh')]);
      addTearDown(() => initializeDesktopLanguage([const Locale('zh')]));

      var paired = false;
      var p2pActive = false;
      var p2pAdmin = false;
      var meshState = 'running';
      final server = (await tester.runAsync(
        () => HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      ))!;
      addTearDown(() => tester.runAsync(() => server.close(force: true)));

      server.listen((req) async {
        final body = await utf8.decoder.bind(req).join();
        req.response.headers.contentType = ContentType.json;
        final path = req.uri.path;
        final Object reply = switch ((req.method, path)) {
          ('GET', '/api/v1/runtime') => {
            'status': 'running',
            'version': '1.0.0',
            'core_mode': 'embedded',
            'platform': 'android',
          },
          ('GET', '/api/v1/runtime/summary') => {
            'monthly_traffic': {'upload_bytes': 0, 'download_bytes': 0},
          },
          ('GET', '/api/v1/config/status') => {'has_config': true},
          ('GET', '/api/v1/settings/inbound-mode') => {'mode': 'tun'},
          ('GET', '/api/v1/settings/proxy-mode') => {'mode': 'rule'},
          ('GET', '/api/v1/clash/proxies') => {'proxies': <String, Object?>{}},
          ('GET', '/api/v1/clash/connections') => {
            'uploadTotal': 0,
            'downloadTotal': 0,
            'connections': <Object?>[],
          },
          ('GET', '/api/v1/acktier') => {
            'status': meshState,
            if (meshState == 'running') ...{
              'mode': 'standalone',
              'interface_name': 'acktier0',
            },
            if (p2pActive)
              'decentralized': {
                'enabled': true,
                'networkId': 'mobile-p2p-net',
                'isAdmin': p2pAdmin,
                'policyVersion': 1,
              },
          },
          ('GET', '/api/v1/acktier/overview') => {
            'daemonRunning': meshState == 'running',
            'selfHostname': 'phone-node',
            'mesh': {'routes': <Object?>[]},
            if (meshState == 'running')
              'status': {
                'state': 'Running',
                'networkAuthorized': true,
                'selfName': 'phone-node',
                'selfNodeKey': 'phone-short',
                'selfNodePublicKey': 'ab' * 32,
                'ipv4': '10.77.0.8',
                'tunName': 'acktier0',
                'icmpSimulation': {'enabled': true, 'minMs': 15, 'maxMs': 25},
                'peers': <Object?>[],
              },
          },
          ('GET', '/api/v1/acktier/center') => {'status': 'unconfigured'},
          ('GET', '/api/v1/acktier/preferences') => {
            'server_url': 'https://mesh.mobile.test',
            'hostname': 'phone-node',
            'udp_listen': '0.0.0.0:0',
            'allow_insecure_http': false,
            'enable_upnp': true,
            'enable_lan_discovery': true,
            'relay_mode': 'off',
            'relay_max_mbps': 0,
            'owner_trust_configured': false,
          },
          ('GET', '/api/v1/acktier/trusted-node') => {
            'supported': true,
            'paired': paired,
            'versionText': paired ? '1' : '',
            'expiresAt': paired ? '2099-01-01T00:00:00Z' : '',
            'serverUrl': paired ? 'https://mesh.mobile.test' : '',
            'policy': paired
                ? {
                    'members': <Object?>[],
                    'acl': {
                      'groups': <String, Object?>{},
                      'hosts': <String, Object?>{},
                      'acls': [
                        {
                          'action': 'accept',
                          'proto': 'tcp',
                          'src': ['*'],
                          'dst': ['*:443'],
                        },
                      ],
                    },
                  }
                : null,
            'trust': paired
                ? {'publicKey': 'a' * 64, 'minimumVersion': 1}
                : null,
          },
          ('POST', '/api/v1/acktier/trusted-node/pair') => () {
            final map = jsonDecode(body) as Map<String, Object?>;
            expect(map['code'], hasLength(32));
            paired = true;
            return {'ok': true};
          }(),
          ('GET', '/api/v1/acktier/trusted-node/requests') => {
            'ok': true,
            'items': <Object?>[],
          },
          ('GET', '/api/v1/acktier/trusted-node/nodes') => {
            'ok': true,
            'items': <Object?>[],
          },
          ('GET', '/api/v1/acktier/trusted-node/keys') => {
            'ok': true,
            'items': <Object?>[],
          },
          ('DELETE', '/api/v1/acktier/enrollment') => () {
            paired = false;
            meshState = 'stopped';
            return {'ok': true, 'trustedNodeReset': true};
          }(),
          ('GET', '/api/v1/acktier/p2p/policy') => {
            'networkId': 'mobile-p2p-net',
            'version': 1,
            'versionText': '1',
            'expiresAt': '2099-01-01T00:00:00Z',
            'policy': {
              'members': [
                {
                  'id': 1,
                  'nodeKey': 'ab' * 32,
                  'name': 'phone-node',
                  'ipv4': '10.77.0.8',
                  'tags': ['tag:admin'],
                },
              ],
              'acl': {
                'groups': <String, Object?>{},
                'hosts': <String, Object?>{},
                'acls': [
                  {
                    'action': 'accept',
                    'proto': 'tcp',
                    'src': ['*'],
                    'dst': ['*:443'],
                  },
                ],
              },
            },
          },
          _ => () {
            req.response.statusCode = HttpStatus.notFound;
            return {
              'error': {'code': 'not_found', 'message': path},
            };
          }(),
        };
        req.response.write(jsonEncode(reply));
        await req.response.close();
      });

      messenger.setMockMethodCallHandler(
        channel,
        (_) async => {
          'endpoint': 'http://127.0.0.1:${server.port}',
          'token': 'fixture-mobile-token',
          'connected': true,
          'pending': false,
        },
      );

      Future<void> waitFor(Finder target) async {
        for (var i = 0; i < 120; i++) {
          await tester.pump(const Duration(milliseconds: 20));
          if (target.evaluate().isNotEmpty) {
            await tester.pump(const Duration(milliseconds: 100));
            return;
          }
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
        }
        fail('Timed out waiting for $target');
      }

      await tester.pumpWidget(const AckwrapMobile(probe: _noopProbe));
      await waitFor(find.byKey(const ValueKey('mobile-tab-4')));

      // Open drawer -> Advanced -> AckTier
      await tester.tap(find.byKey(const ValueKey('mobile-tab-4')));
      await waitFor(find.byKey(const ValueKey('desktop-nav-advanced')));
      await tester.ensureVisible(
        find.byKey(const ValueKey('desktop-nav-advanced')),
      );
      await tester.tap(find.byKey(const ValueKey('desktop-nav-advanced')));
      await waitFor(find.byKey(const ValueKey('desktop-nav-ackTier')));
      await tester.ensureVisible(
        find.byKey(const ValueKey('desktop-nav-ackTier')),
      );
      await tester.tap(find.byKey(const ValueKey('desktop-nav-ackTier')));
      await waitFor(find.byKey(const ValueKey('acktier-toolbar')));
      await waitFor(find.textContaining('10.77.0.8'));

      // Ordinary member: compact single-row header, no overflow, policy tab hidden.
      expect(find.byKey(const ValueKey('acktier-tab-policy')), findsNothing);
      expect(tester.takeException(), isNull);

      final peersTab = find.byKey(const ValueKey('acktier-tab-peers'));
      await Scrollable.ensureVisible(tester.element(peersTab));
      await tester.tap(peersTab);
      await waitFor(find.text('节点与路径状态'));
      expect(find.byKey(const ValueKey('icmp-simulation')), findsNothing);

      // Pair as trusted signer in Config tab -> Policy tab dynamically appears.
      final configTab = find.byKey(const ValueKey('acktier-tab-config'));
      await Scrollable.ensureVisible(tester.element(configTab));
      await tester.tap(configTab);
      await waitFor(find.byKey(const ValueKey('acktier-trusted-pair-open')));
      await Scrollable.ensureVisible(
        tester.element(find.byKey(const ValueKey('acktier-trusted-pair-open'))),
      );
      await tester.tap(find.byKey(const ValueKey('acktier-trusted-pair-open')));
      await waitFor(find.byKey(const ValueKey('acktier-trusted-pair-code')));
      await tester.enterText(
        find.byKey(const ValueKey('acktier-trusted-pair-code')),
        'abcdef0123456789abcdef0123456789',
      );
      await tester.tap(find.text(strings.ackTierTrustedPairSubmit));
      await waitFor(find.byKey(const ValueKey('acktier-tab-policy')));
      expect(tester.takeException(), isNull);

      // Unbind trusted signer -> Policy tab hides and returns to Overview.
      await Scrollable.ensureVisible(tester.element(configTab));
      await tester.tap(configTab);
      await waitFor(find.byKey(const ValueKey('acktier-trusted-unbind')));
      await Scrollable.ensureVisible(
        tester.element(find.byKey(const ValueKey('acktier-trusted-unbind'))),
      );
      await tester.tap(find.byKey(const ValueKey('acktier-trusted-unbind')));
      await waitFor(find.byType(AckwrapDialog));
      await tester.tap(
        find.descendant(
          of: find.byType(AckwrapDialog),
          matching: find.widgetWithText(
            AckwrapActionButton,
            strings.ackTierTrustedUnbind,
          ),
        ),
      );
      await waitFor(find.text(strings.ackTierEnrollmentDeleted));
      expect(find.byKey(const ValueKey('acktier-tab-policy')), findsNothing);
      final toolbarRefresh = find.descendant(
        of: find.byKey(const ValueKey('acktier-toolbar')),
        matching: find.byTooltip(strings.refresh),
      );
      final toolbarStart = find.descendant(
        of: find.byKey(const ValueKey('acktier-toolbar')),
        matching: find.byType(AckwrapActionButton),
      );
      await waitFor(toolbarStart);
      expect(
        tester.getTopLeft(toolbarStart).dx -
            tester.getTopRight(toolbarRefresh).dx,
        lessThanOrEqualTo(12),
      );

      // Switch to P2P Admin -> Policy tab dynamically appears with compact AckwrapMobileTable.
      meshState = 'running';
      p2pActive = true;
      p2pAdmin = true;
      await tester.tap(toolbarRefresh);
      await waitFor(find.byKey(const ValueKey('acktier-tab-policy')));
      await tester.tap(find.byKey(const ValueKey('acktier-tab-policy')));
      await waitFor(find.byKey(const ValueKey('acktier-p2p-rule-table')));
      expect(find.byType(AckwrapMobileTable), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}

class _FakeSshHostsApi extends Fake implements SshHostsApi {
  @override
  Future<bool> getHideAddress() async => false;

  @override
  Future<List<SshCredential>> listCredentials() async => const [];

  @override
  Future<List<SshHost>> listHosts() async => [
    const SshHost(
      id: 1,
      name: 'Edge Router',
      group: '',
      host: '192.0.2.10',
      addressHidden: false,
      port: 22,
      username: 'root',
      credentialId: 1,
      credentialName: 'Key',
      entryId: null,
      entryName: '',
      terminalType: 'xterm-256color',
      enabled: true,
      tags: [],
      notes: '',
      keyTrusted: true,
      status: 'online',
      latency: 12,
      viaEntry: false,
      checkedAt: null,
    ),
  ];
}

class _FakeSshSession extends Fake implements SshSession {
  @override
  final String id = 'a' * 48;

  @override
  final String attachToken = 'b' * 64;

  @override
  final String sftpToken = 'c' * 64;

  @override
  DateTime get expiresAt => DateTime.now().add(const Duration(minutes: 10));
}

class _FakeSshSessionsApi extends Fake implements SshSessionsApi {
  _FakeSshSessionsApi(this._sftp);

  final SshSftpApi _sftp;
  final _controllers = <StreamController<Map<String, Object?>>>[];

  @override
  Future<SshSession> create(int hostId, int columns, int rows) async =>
      _FakeSshSession();

  @override
  Future<void> close(String session) async {
    for (final c in _controllers) {
      if (!c.isClosed) unawaited(c.close());
    }
  }

  @override
  Stream<Map<String, Object?>> events(
    void Function(SshTerminalSend send) ready,
  ) {
    late final StreamController<Map<String, Object?>> controller;
    controller = StreamController<Map<String, Object?>>(
      onListen: () {
        ready((type, fields) {
          if (type == 'ssh.session.attach' && !controller.isClosed) {
            controller.add({
              'type': 'ssh.session.status',
              'data': {
                'session_id': fields['session_id'],
                'status': 'attached',
              },
            });
          }
        });
      },
    );
    _controllers.add(controller);
    return controller.stream;
  }

  @override
  SshSftpApi files(SshSession session) => _sftp;

  @override
  Future<SshMonitorSnapshot> monitor(SshSession session) async =>
      throw const ApiException('offline');
}

class _FakeSshSftpApi extends Fake implements SshSftpApi {
  String currentPath = '/root';

  @override
  Future<SshSftpDirectory> list([String path = '']) async {
    final target = path.isEmpty ? '/root' : path;
    currentPath = target;
    if (target == '/root/logs') {
      return (
        path: '/root/logs',
        parent: '/root',
        home: '/root',
        entries: const <SshSftpEntry>[],
      );
    }
    return (
      path: '/root',
      parent: '/',
      home: '/root',
      entries: <SshSftpEntry>[
        (
          name: 'logs',
          path: '/root/logs',
          directory: true,
          symlink: false,
          size: 0,
          modified: null,
        ),
        (
          name: 'notes.txt',
          path: '/root/notes.txt',
          directory: false,
          symlink: false,
          size: 17,
          modified: null,
        ),
      ],
    );
  }

  @override
  Future<SshSftpText> readText(String path) async =>
      (content: 'hello mobile sftp', sha256: 'd' * 64);

  @override
  Future<int> download(
    SshSftpEntry entry,
    StreamConsumer<List<int>> destination,
  ) async {
    final bytes = utf8.encode('hello mobile sftp');
    await destination.addStream(Stream<List<int>>.value(bytes));
    await destination.close();
    return bytes.length;
  }
}
