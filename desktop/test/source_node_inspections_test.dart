import 'dart:async';

import 'package:ackwrap_desktop/ackwrap_api.dart';
import 'package:ackwrap_desktop/node_inspections_api.dart';
import 'package:ackwrap_desktop/ui/source_node_inspections.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _uid = '0000000000000001';
const _otherUid = '0000000000000002';

void main() {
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
      expect(find.text('192.0.2.1'), findsNothing);
      expect(find.text('198.51.100.2'), findsOneWidget);
      await _press(tester, '出口 IP 归属详情（可选）');
      expect(checks, List.filled(2, NodeInspectionsApi.geoDisabled));
      await _press(tester, '查询归属');
      expect(checks.last, 'fixture-geo');
      expect(find.text('合成归属'), findsOneWidget);
    },
  );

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
        expect(find.text('192.0.2.1'), findsNothing);
        expect(find.text('target.example.test'), findsNothing);
        expect(find.text('目标地址已隐藏'), findsOneWidget);
      }

      expect(find.text('第 1 跳'), findsNothing);
      expectTraceLabels();
      tester.view.physicalSize = const Size(440, 900);
      await tester.pumpAndSettle();
      expect(find.byType(AckwrapMobileTable), findsOneWidget);
      expect(find.byType(AckwrapTableCard), findsNothing);
      expect(find.text('192.0.2.10'), findsOneWidget);
      expect(find.text('192.0.2.1'), findsNothing);
      expect(find.text('target.example.test'), findsNothing);
      expect(find.text('目标地址已隐藏'), findsOneWidget);
      await _pressChevron(tester);
      expect(find.text('* [CN2-BackBone]'), findsOneWidget);
      expect(find.text('合成运营商'), findsOneWidget);
      send(begins.first, _uid, 'completed');
      await tester.pumpAndSettle();
      expect(find.text('追踪完成，已到达目标'), findsOneWidget);
      await _press(tester, '重新追踪');
      expect(begins.toSet(), hasLength(2));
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

Widget _dialog(Widget dialog) => MaterialApp(
  theme: ackwrapTheme(Brightness.dark),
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
