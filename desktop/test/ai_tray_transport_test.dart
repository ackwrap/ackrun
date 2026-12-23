import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ackwrap_desktop/ackwrap_api.dart';
import 'package:ackwrap_desktop/ai_workbench/ai_tray.dart';
import 'package:ackwrap_desktop/ui/desktop_session.dart';
import 'package:ackwrap_desktop/ui/window_title_bar.dart';
import 'package:flutter_test/flutter_test.dart';

class _TraySession extends DesktopSession {
  _TraySession(this.api, this.local) : super((_, _) => api);
  final AckwrapApi api;
  final Uri local;
  final stream = StreamController<RealtimeEvent>.broadcast();
  bool remote = false;
  @override
  Uri get endpoint => remote ? Uri.https('example.invalid') : local;
  @override
  AckwrapApi get managementTransport => api;
  @override
  Stream<RealtimeEvent> get workspaceUpdates => stream.stream;
  void disconnect() {
    remote = true;
    notifyListeners();
  }

  @override
  void dispose() {
    stream.close();
    api.close();
    super.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // The only transport in this isolate points to the temporary loopback server.
  HttpOverrides.global = null;
  test(
    'hidden tray uses only local status and single-use switch commands',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var selected = 'a', writes = 0, reads = 0;
      final alerts = <Map<String, Object>>[];
      server.listen((req) async {
        if (WebSocketTransformer.isUpgradeRequest(req)) {
          final socket = await WebSocketTransformer.upgrade(req);
          for (final type in [
            'ai.request',
            'ai.inflight',
            'ai.gateway',
            'ai.alert',
          ]) {
            socket.add(
              jsonEncode({
                'type': type,
                'time': 1,
                'data': {'id': 'synthetic', 'body': 'excluded'},
              }),
            );
          }
          await socket.close();
          return;
        }
        req.response.headers.contentType = ContentType.json;
        if (req.uri.path.endsWith('ai/gateway/switch')) {
          final body = jsonDecode(await utf8.decoder.bind(req).join());
          expect(body, {
            'source': 'p',
            'model': 'b',
            'instance': 'instance',
            'switch_revision': 'v1',
          });
          writes++;
          selected = 'b';
        } else if (req.uri.path.endsWith('ai/backup')) {
          req.response.statusCode = 409;
          req.response.write(
            jsonEncode({
              'error': {'code': 'AI_PLAN_CHANGED', 'message': 'excluded'},
            }),
          );
          await req.response.close();
          return;
        } else {
          expect(req.uri.path, endsWith('ai/status'));
          reads++;
        }
        req.response.write(
          jsonEncode({
            'available': true,
            'running': true,
            'instance': 'instance',
            'source': 'p',
            'model': selected,
            'switch_revision': 'v1',
            'workspace': {
              'settings': {
                'alerts': {'system': true},
              },
              'providers': [
                {
                  'id': 'p',
                  'name': 'Test',
                  'enabled': true,
                  'models': ['a', 'b'],
                },
              ],
            },
            'alerts': alerts,
          }),
        );
        await req.response.close();
      });
      final endpoint = Uri.parse('http://127.0.0.1:${server.port}');
      final api = AckwrapApi(baseUri: endpoint);
      final session = _TraySession(api, endpoint);
      addTearDown(session.dispose);
      session.setWindowVisible(false);
      final events = await api
          .events()
          .take(4)
          .toList()
          .timeout(const Duration(seconds: 5));
      expect(events.map((e) => e.type), [
        'ai.request',
        'ai.inflight',
        'ai.gateway',
        'ai.alert',
      ]);
      expect(events.last.aiAlertId, 'synthetic');
      await expectLater(
        api.callManagement(
          ManagementRoute.postAiBackup,
          body: {'action': 'undo'},
        ),
        throwsA(
          isA<ApiException>()
              .having((e) => e.code, 'code', 'AI_PLAN_CHANGED')
              .having(
                (e) => e.message,
                'safe error',
                isNot(contains('excluded')),
              ),
        ),
      );
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final menus = <Map>[];
      final delivered = Completer<void>();
      var notices = 0;
      messenger.setMockMethodCallHandler(ackwrapWindowChannel, (call) async {
        if (call.method == 'setDesktopLanguage') {
          menus.add(call.arguments as Map);
        }
        if (call.method == 'aiNotify') {
          expect((call.arguments as Map)['target'], 'history');
          notices++;
          if (!delivered.isCompleted) delivered.complete();
          return true;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(ackwrapWindowChannel, null),
      );
      final tray = AiTrayController(
        session,
        (message) => fail('unexpected error'),
      );
      addTearDown(tray.dispose);
      await tray.start();
      await tray.refresh();
      final initialCount = menus.length;
      await tray.refresh();
      expect(menus, hasLength(initialCount));
      final menu = menus.last;
      final k = menu.keys.firstWhere(
        (k) => menu[k].toString().startsWith('b · '),
      );
      final op = menu[k.replaceFirst('aiLabel', 'aiAction')] as String;
      await Future.wait([tray.select(op), tray.select(op)]);
      await tray.select(op);
      expect(writes, 1);
      expect(menus.last.values, contains('✓  b · Test'));
      final before = reads;
      session.stream.add(events.first);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(reads, before);
      alerts.add({'id': 'synthetic', 'kind': 'failures', 'at': 123});
      session.stream.add(events.last);
      await delivered.future.timeout(const Duration(seconds: 3));
      session.stream.add(events.last);
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(notices, 1);
      session.disconnect();
      await Future<void>.delayed(Duration.zero);
      expect(menus.last.containsKey('aiTitle'), false);
      await tray.select(op);
      expect(writes, 1);
    },
  );
}
