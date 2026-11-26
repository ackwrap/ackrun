import 'dart:async';

import 'package:ackwrap_desktop/ackwrap_api.dart';
import 'package:ackwrap_desktop/node_inspections_api.dart';
import 'package:ackwrap_desktop/ui/source_node_inspections.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';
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
            name: '合成节点',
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
        int ttl = 1,
      }) {
        final trace = NodeTraceEvent.decode({
          'trace_id': id,
          'uid': uid,
          'status': phase,
          'resolved_ip': '192.0.2.1',
          'duration_ms': 52,
          'reached': phase == 'completed',
          if (ip != null)
            'hop': {
              'ttl': ttl,
              'attempts': [
                {'success': true, 'ip': ip, 'rtt_ms': 3.0},
              ],
            },
        });
        events.add(RealtimeEvent(type: 'node.traceroute', trace: trace));
      }

      send('different-id', _uid, 'hop', ip: '192.0.2.9');
      send(begins.first, _otherUid, 'hop', ip: '192.0.2.8');
      send(begins.first, _uid, 'hop', ip: '192.0.2.10');
      send(begins.first, _uid, 'hop', ip: '192.0.2.1', ttl: 2);
      await tester.pumpAndSettle();
      expect(find.text('192.0.2.10'), findsOneWidget);
      expect(find.text('192.0.2.9'), findsNothing);
      expect(find.text('192.0.2.8'), findsNothing);
      expect(find.text('192.0.2.1'), findsNothing);
      expect(find.text('目标地址已隐藏'), findsOneWidget);
      send(begins.first, _uid, 'completed');
      await tester.pumpAndSettle();
      expect(find.text('追踪完成，已到达目标'), findsOneWidget);
      await _press(tester, '重新追踪');
      expect(begins.toSet(), hasLength(2));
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
