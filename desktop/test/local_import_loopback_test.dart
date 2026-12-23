import 'dart:convert';
import 'dart:io';

import 'package:ackwrap_desktop/ackwrap_api.dart';
import 'package:ackwrap_desktop/library_options_api.dart';
import 'package:ackwrap_desktop/ui/source_subscriptions.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  testWidgets('native import drives preview, save and readback over loopback', (
    tester,
  ) async {
    final fixture = _ImportFixture();
    final server = (await tester.runAsync(() async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen(fixture.respond);
      return server;
    }))!;
    final client = AckwrapApi(
      baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
      token: _testToken,
    );
    try {
      final navigated = <int>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: ackwrapTheme(Brightness.dark),
          builder: (_, child) => AckwrapToastHost(child: child!),
          home: Scaffold(
            body: SourceSubscriptions(
              api: client,
              optionsApi: LibraryOptionsApi(client.workspaceRequest),
              active: true,
              refreshRevision: 0,
              onOpenNodes: navigated.add,
            ),
          ),
        ),
      );
      await _waitFor(tester, find.text('暂无订阅'));
      await _tap(tester, find.text('本地订阅导入'));
      await tester.enterText(_key('input'), _input);
      await tester.pump(const Duration(milliseconds: 700));
      await _waitFor(tester, find.text('已识别 1 个节点'));
      expect(fixture.writes, ['POST /api/v1/nodes/import/preview']);
      expect(find.text(_input), findsOneWidget);
      expect(
        find.descendant(
          of: _key('preview'),
          matching: find.textContaining(_address),
        ),
        findsNothing,
      );
      await _tap(tester, _key('submit'));
      await _waitFor(tester, find.textContaining('无法确认导入结果'));
      expect(find.text('已识别 1 个节点'), findsOneWidget);
      expect(find.textContaining(_private), findsNothing);
      expect(fixture.sourceReads, 1);
      await _tap(tester, _key('submit'));
      await _waitFor(tester, find.text('本地节点源'));
      expect(fixture.sourceReads, 2);
      expect(find.text('7'), findsOneWidget);
      await _tap(tester, find.byTooltip('查看本地节点'));
      expect(navigated, [8]);
      expect(fixture.writes, [
        'POST /api/v1/nodes/import/preview',
        'POST /api/v1/nodes/import',
        'POST /api/v1/nodes/import',
      ]);
      expect(fixture.unexpected, isEmpty);
      expect(tester.takeException(), isNull);
    } finally {
      client.close();
      await tester.runAsync(() => server.close(force: true));
    }
  });
}

const _testToken = 'synthetic-import-token';
const _address = '192.0.2.17';
const _input = 'socks5://$_address:18085#Fixture';
const _private = 'synthetic-private-preview';

Finder _key(String field) => find.byKey(ValueKey('local-import-$field'));

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pump();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _waitFor(WidgetTester tester, Finder target) async {
  for (var i = 0; i < 100; i++) {
    await tester.pump(const Duration(milliseconds: 16));
    if (target.evaluate().isNotEmpty) {
      await tester.pumpAndSettle();
      return;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  expect(target, findsOneWidget);
}

class _ImportFixture {
  var sourceReads = 0;
  var attempts = 0;
  final writes = <String>[];
  final unexpected = <String>[];

  Future<void> respond(HttpRequest request) async {
    final route = '${request.method} ${request.uri.path}';
    final response = request.response;
    response.headers.contentType = ContentType.json;
    try {
      final authorized =
          request.headers.value(HttpHeaders.authorizationHeader) ==
          'Bearer $_testToken';
      if (!authorized || request.uri.hasQuery) throw StateError('request');
      if (request.method != 'GET') {
        writes.add(route);
        final body = jsonDecode(await utf8.decoder.bind(request).join());
        if (body is! Map || body.length != 1 || body['content'] != _input) {
          throw StateError('payload');
        }
      }
      final Object result;
      switch (route) {
        case 'GET /api/v1/subscriptions':
          sourceReads++;
          result = attempts < 2 ? [] : [_localSource];
        case 'GET /api/v1/subscriptions/user-agents':
        case 'GET /api/v1/settings/node-filters':
          result = [];
        case 'POST /api/v1/nodes/import/preview':
          result = {
            'count': 1,
            'items': [
              {
                'name': 'Fixture',
                'type': 'socks',
                'server': _address,
                'raw_json': _private,
              },
            ],
          };
        case 'POST /api/v1/nodes/import':
          if (++attempts == 1) {
            response.statusCode = HttpStatus.badRequest;
            result = {
              'error': {'message': _private},
            };
          } else {
            result = {'imported': 1, 'subscription_id': 8};
          }
        default:
          throw StateError('route');
      }
      response.write(jsonEncode(result));
    } catch (_) {
      unexpected.add(route);
      response.statusCode = HttpStatus.internalServerError;
      response.write('{}');
    } finally {
      await response.close();
    }
  }
}

const _localSource = {
  'id': 8,
  'name': '手动导入',
  'url': 'manual://local',
  'user_agent': 'manual',
  'sync_mode': 'manual',
  'sync_time': '',
  'sync_weekday': 0,
  'sync_timeout_seconds': 0,
  'sync_status': 'updated',
  'sync_progress': 100,
  'node_count': 7,
  'last_sync_at': 0,
  'traffic_used_bytes': 0,
  'traffic_total_bytes': 0,
  'expire_at': 0,
};
