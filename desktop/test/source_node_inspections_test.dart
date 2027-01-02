import 'dart:async';

import 'package:ackwrap_desktop/ackwrap_api.dart';
import 'package:ackwrap_desktop/node_inspections_api.dart';
import 'package:ackwrap_desktop/ui/source_node_inspections.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _uid = '0000000000000001';
const _otherUid = '0000000000000002';

void main() {
  test('trace target accepts hostnames and IPs but never connection links', () {
    expect(nodeTraceHost('endpoint.example.test'), 'endpoint.example.test');
    expect(nodeTraceHost('192.0.2.1'), '192.0.2.1');
    expect(nodeTraceHost('2001:db8::1'), '2001:db8::1');
    expect(nodeTraceHost('socks://fixture-only@127.0.0.1:1080'), isEmpty);
    expect(nodeTraceHost('user:secret@fixture.invalid'), isEmpty);
  });

  testWidgets('batch shares resolve to the clipboard only on user request', (
    tester,
  ) async {
    const fixtureLink = 'socks://fixture-user:fixture-only@127.0.0.1:1080';
    final fetches = <String>[];
    final clipboardChecks = <bool>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboardChecks.add((call.arguments as Map)['text'] == fixtureLink);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final api = NodeInspectionsApi((method, path, {query, body}) async {
      expect(method, 'GET');
      fetches.add(path.join('/'));
      if (path[1] == '2') throw const ApiException('synthetic share failure');
      return {'uri': fixtureLink};
    });
    await tester.pumpWidget(
      _dialog(
        SourceNodeShares(
          api: api,
          targets: const [(id: 1, name: '合成节点'), (id: 2, name: '失败节点')],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(fetches, ['nodes/1/share', 'nodes/2/share']);
    expect(find.text('生成完成：成功 1，失败 1'), findsOneWidget);
    expect(find.textContaining('fixture-only'), findsNothing);
    expect(clipboardChecks, isEmpty);
    await _press(tester, '复制成功链接 (1)');
    expect(clipboardChecks, [true]);
    expect(find.text('已复制'), findsOneWidget);
  });

  testWidgets(
    'exit IP prompts before checking, shows retry and fetches Geo only on request',
    (tester) async {
      final checks = <String>[];
      var fail = true;
      final api = NodeInspectionsApi((method, path, {query, body}) async {
        if (method == 'GET' && path.last == 'geoip-providers') {
          return {
            'items': [
              {
                'enabled': true,
                'key': 'fixture-geo',
                'name': '合成地理',
                'is_default': true,
              },
            ],
          };
        }
        expect('$method ${path.join("/")}', 'POST nodes/$_uid/exit-ip');
        final provider = query!['geo_provider']!;
        checks.add(provider);
        if (fail) {
          throw const ApiException(
            'never show backend error details',
            statusCode: 504,
          );
        }
        return {
          'uid': _uid,
          'node_ip': '192.0.2.1',
          'exit_ip': '198.51.100.2',
          'matched': false,
          'resolution': 'literal',
          if (provider == 'fixture-geo')
            'geo': {'country': '合成归属', 'asnumber': '64512'},
        };
      });
      await tester.pumpWidget(
        _dialog(SourceNodeExit(name: '合成节点', uid: _uid, api: api)),
      );
      await tester.pumpAndSettle();
      expect(checks, isEmpty);
      await _press(tester, '开始检测');
      expect(find.text('后端检测超时，请稍后重试。'), findsOneWidget);
      expect(find.textContaining('never show'), findsNothing);
      fail = false;
      await _press(tester, '重新检测');
      expect(find.text('入口 IP 与出口 IP 不一致'), findsOneWidget);
      expect(find.text('192.0.2.1'), findsOneWidget);
      expect(find.text('198.51.100.2'), findsOneWidget);
      await _press(tester, '出口 IP 归属详情（可选）');
      expect(checks, List.filled(2, NodeInspectionsApi.geoDisabled));
      await _press(tester, '查询归属');
      expect(checks.last, 'fixture-geo');
      expect(find.text('合成归属'), findsOneWidget);
    },
  );

  testWidgets('phone exit summary and Geo fields fit the available width', (
    tester,
  ) async {
    _phoneSize(tester);
    final providers = <String>[];
    final api = NodeInspectionsApi((method, path, {query, body}) async {
      if (method == 'GET') {
        return {
          'items': [
            {'enabled': true, 'key': 'demo', 'name': '合成地理位置服务'},
          ],
        };
      }
      final provider = query!['geo_provider']!;
      providers.add(provider);
      return {
        'uid': _uid,
        'node_ip': '2001:db8:1234:5678:90ab:cdef:1234:5679',
        'exit_ip': '2001:db8:1234:5678:90ab:cdef:1234:5678',
        'matched': false,
        'resolution': 'alidns_doh',
        if (provider == 'demo')
          'geo': {
            'country': '合成国家',
            'prov': '合成地区',
            'city': '合成城市',
            'asnumber': '64512',
            'owner': 'Synthetic Example Network Services',
            'source': 'Geo test',
            'lat': 15.25,
            'lng': 88.5,
          },
      };
    });
    await tester.pumpWidget(
      _dialog(SourceNodeExit(name: '测试节点', uid: _uid, api: api), mobile: true),
    );
    await tester.pumpAndSettle();
    expect(providers, isEmpty);
    await _press(tester, '开始检测');
    expect(
      tester.getSize(find.byKey(const ValueKey('node-exit-dialog'))).width,
      428,
    );
    expect(find.text('2001:db8:1234:5678:90ab:cdef:1234:5678'), findsOneWidget);
    expect(find.text('2001:db8:1234:5678:90ab:cdef:1234:5679'), findsOneWidget);
    await _press(tester, '出口 IP 归属详情（可选）');
    expect(providers, [NodeInspectionsApi.geoDisabled]);
    _expectGeoAligned(tester, '合成地理位置服务', '查询归属');
    await _press(tester, '查询归属');
    expect(providers.last, 'demo');
    expect(find.text('网段 / Whois'), findsNothing);
    expect(find.text('Geo test').hitTestable(), findsOneWidget);
    expect(
      tester.getTopRight(find.text('64512')).dx,
      closeTo(tester.getTopRight(find.text('Geo test')).dx, 1),
    );
    tester.view.physicalSize = const Size(320, 568);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Geo test'));
    await tester.pumpAndSettle();
    expect(find.byType(CloseButton).hitTestable(), findsOneWidget);
    await tester.tap(find.byTooltip('重新检测'));
    await tester.pumpAndSettle();
    expect(providers.last, NodeInspectionsApi.geoDisabled);
    expect(find.text('Geo test'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('phone trace prioritizes hops and still cancels on close', (
    tester,
  ) async {
    _phoneSize(tester);
    final events = StreamController<RealtimeEvent>.broadcast();
    addTearDown(events.close);
    late String task;
    final canceled = <String>[];
    final api = NodeInspectionsApi((method, path, {query, body}) async {
      if (method == 'GET') return {'items': []};
      if (method == 'DELETE') {
        canceled.add(path.last);
        return {'success': true};
      }
      task = body!['trace_id'] as String;
      return {'trace_id': task, 'uid': _uid, 'status': 'started'};
    });
    await tester.pumpWidget(
      _dialog(
        SourceNodeTrace(
          name: '测试节点',
          uid: _uid,
          host: 'node.example.test',
          api: api,
          events: events.stream,
          ready: () => true,
        ),
        mobile: true,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('ICMP · node.example.test'), findsOneWidget);
    _expectGeoAligned(tester, '关闭 Geo 查询', '开始追踪');
    await _press(tester, '开始追踪');
    events.add(
      RealtimeEvent(
        type: 'node.traceroute',
        trace: NodeTraceEvent.decode({
          'trace_id': task,
          'uid': _uid,
          'status': 'hop',
          'resolved_ip': '192.0.2.1',
          'duration_ms': 432,
          'hop': {
            'ttl': 1,
            'attempts': [
              {'success': true, 'ip': '192.0.2.10', 'rtt_ms': 123.4},
            ],
          },
        }),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.byType(AckwrapMobileTable)).dy,
      lessThan(220),
    );
    expect(find.text('ICMP · node.example.test → 192.0.2.1'), findsOneWidget);
    expect(find.text('192.0.2.10'), findsOneWidget);
    expect(find.text('432 ms'), findsOneWidget);
    expect(
      tester
          .renderObject<RenderParagraph>(find.text('123.4 ms'))
          .didExceedMaxLines,
      isFalse,
    );
    _expectGeoAligned(tester, '关闭 Geo 查询', '停止追踪');
    tester.view.physicalSize = const Size(320, 568);
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    await _pressChevron(tester);
    expect(find.text('123.40 ms'), findsOneWidget);
    await tester.tap(find.byType(CloseButton));
    await tester.pumpAndSettle();
    expect(canceled, [task]);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'route trace isolates UID and task, handles live hops and cancels on Escape',
    (tester) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(1600, 900);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final events = StreamController<RealtimeEvent>.broadcast();
      addTearDown(events.close);
      final begins = <String>[];
      final canceled = <String>[];
      final api = NodeInspectionsApi((method, path, {query, body}) async {
        switch ((method, path.last)) {
          case ('GET', 'geoip-providers'):
            return {'items': []};
          case ('POST', 'traceroute'):
            final id = body!['trace_id'] as String;
            begins.add(id);
            expect(body['geo_provider'], NodeInspectionsApi.geoDisabled);
            return {'trace_id': id, 'uid': _uid, 'status': 'started'};
          default:
            expect(method, 'DELETE');
            canceled.add(path.last);
            return {'success': true};
        }
      });
      await tester.pumpWidget(
        _dialog(
          SourceNodeTrace(
            name: '🇯🇵 合成节点',
            uid: _uid,
            host: 'node.example.test',
            api: api,
            events: events.stream,
            ready: () => false,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(begins, isEmpty);
      expect(find.text('正在连接实时通道'), findsOneWidget);
      events.add(const RealtimeEvent(type: 'local.realtime.connected'));
      await tester.pumpAndSettle();
      await _press(tester, '开始追踪');
      expect(begins, hasLength(1));

      void send(
        String id,
        String uid,
        String phase, {
        String? ip,
        String? hostname,
        String? error,
        Map<String, Object?>? geo,
        int ttl = 1,
      }) {
        final trace = NodeTraceEvent.decode({
          'trace_id': id,
          'uid': uid,
          'status': phase,
          'error': ?error,
          'resolved_ip': '192.0.2.1',
          'duration_ms': 52,
          'reached': phase == 'completed',
          if (ip != null)
            'hop': {
              'ttl': ttl,
              'attempts': [
                {
                  'success': true,
                  'ip': ip,
                  'rtt_ms': 3.0,
                  'hostname': ?hostname,
                  'geo': ?geo,
                },
              ],
            },
        });
        events.add(RealtimeEvent(type: 'node.traceroute', trace: trace));
      }

      send('different-id', _uid, 'hop', ip: '192.0.2.9');
      send(begins.first, _otherUid, 'hop', ip: '192.0.2.8');
      send(
        begins.first,
        _uid,
        'hop',
        ip: '192.0.2.10',
        geo: {'whois': 'CN2-BackBone', 'isp': '合成运营商'},
      );
      send(
        begins.first,
        _uid,
        'hop',
        ip: '192.0.2.1',
        hostname: 'target.example.test',
        ttl: 2,
        geo: {'asnumber': 'AS4812', 'whois': 'CHINANET-SH'},
      );
      send(
        begins.first,
        _uid,
        'hop',
        ip: '10.0.0.1',
        ttl: 3,
        geo: {'whois': 'RFC1918'},
      );
      await tester.pumpAndSettle();
      expect(find.text('192.0.2.10'), findsOneWidget);
      expect(find.text('192.0.2.9'), findsNothing);
      expect(find.text('192.0.2.8'), findsNothing);

      void expectTraceLabels() {
        expect(
          tester
              .widget<AckwrapCountryFlag>(find.byType(AckwrapCountryFlag))
              .countryCode,
          'JP',
        );
        expect(find.text('* [CN2-BackBone]'), findsOneWidget);
        expect(find.text('合成运营商'), findsOneWidget);
        expect(find.text('AS4812 [CHINANET-SH]'), findsOneWidget);
        expect(find.text('* [RFC1918]'), findsOneWidget);
        expect(find.text('node.example.test → 192.0.2.1'), findsOneWidget);
        expect(find.text('192.0.2.1'), findsOneWidget);
        expect(find.text('target.example.test'), findsOneWidget);
      }

      expect(find.text('第 1 跳'), findsNothing);
      expectTraceLabels();
      tester.view.physicalSize = const Size(440, 900);
      await tester.pumpAndSettle();
      expect(find.byType(AckwrapMobileTable), findsOneWidget);
      expect(find.byType(AckwrapTableCard), findsNothing);
      expect(find.text('192.0.2.10'), findsOneWidget);
      expect(find.text('192.0.2.1'), findsOneWidget);
      expect(find.text('目标地址已隐藏'), findsNothing);
      await _pressChevron(tester);
      expect(find.text('* [CN2-BackBone]'), findsOneWidget);
      expect(find.text('合成运营商'), findsOneWidget);
      send(begins.first, _uid, 'completed');
      await tester.pumpAndSettle();
      expect(find.text('追踪完成，已到达目标'), findsOneWidget);
      await _press(tester, '重新追踪');
      expect(begins.toSet(), hasLength(2));
      expect(find.text('node.example.test'), findsOneWidget);
      expect(find.textContaining('192.0.2.1'), findsNothing);
      send(
        begins.last,
        _uid,
        'failed',
        error: 'open ICMP socket: fixture.test: operation not permitted',
      );
      await tester.pumpAndSettle();
      expect(find.text('失败'), findsOneWidget);
      expect(find.text('路由追踪失败'), findsOneWidget);
      expect(find.text('系统拒绝了 Ackwrap 的 ICMP 请求，无法追踪路由。'), findsOneWidget);
      expect(find.textContaining('fixture.test'), findsNothing);
      await _press(tester, '重新追踪');
      expect(find.textContaining('系统拒绝'), findsNothing);
      send(
        begins.last,
        _uid,
        'failed',
        error: 'resolve trace target with AliDNS DoH: fixture.test: permission denied',
      );
      await tester.pumpAndSettle();
      expect(find.text('无法解析节点地址，请检查节点地址和 DNS 连接。'), findsOneWidget);
      expect(find.textContaining('fixture.test'), findsNothing);
      await _press(tester, '重新追踪');
      send(begins.last, _uid, 'canceled');
      await tester.pumpAndSettle();
      expect(find.text('已取消'), findsOneWidget);
      expect(find.text('追踪已取消'), findsOneWidget);
      expect(find.text('路由追踪失败'), findsNothing);
      await _press(tester, '重新追踪');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('node-trace-dialog')), findsNothing);
      expect(canceled, [begins.last]);
    },
  );
}

void _expectGeoAligned(WidgetTester tester, String selected, String action) {
  // Check the painted outline. The form field's hit box can extend below it.
  final field = InputDecorator.containerOf(
    tester.element(find.text(selected)),
  )!;
  final outline = field.localToGlobal(Offset.zero) & field.size;
  final button = tester.getRect(
    find.ancestor(
      of: find.text(action),
      matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
    ),
  );
  expect(outline.top, closeTo(button.top, 0.5));
  expect(outline.bottom, closeTo(button.bottom, 0.5));
}

Future<void> _press(WidgetTester tester, String text) async {
  final button = find.ancestor(
    of: find.text(text),
    matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
  );
  await tester.ensureVisible(button);
  await tester.tap(button);
  await tester.pumpAndSettle();
}

Future<void> _pressChevron(WidgetTester tester) async {
  final target = find.byType(AckwrapMobileChevron).first;
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void _phoneSize(WidgetTester tester) {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = const Size(428, 926);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}

Widget _dialog(Widget dialog, {bool mobile = false}) => MaterialApp(
  theme: ackwrapTheme(
    Brightness.dark,
    density: mobile ? AckwrapDensity.mobile : AckwrapDensity.compact,
  ),
  home: Scaffold(body: _OpenOnMount(dialog)),
);

class _OpenOnMount extends StatefulWidget {
  const _OpenOnMount(this.dialog);
  final Widget dialog;

  @override
  State<_OpenOnMount> createState() => _OpenOnMountState();
}

class _OpenOnMountState extends State<_OpenOnMount> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(
          showDialog<void>(context: context, builder: (_) => widget.dialog),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
