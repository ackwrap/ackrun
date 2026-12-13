import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ackwrap_desktop/ackwrap_api.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'the client enumerates every registered Go management method and path',
    () {
      final directory = Directory('../backend/internal/api');
      final registrations = RegExp(
        r'\b(v1|group|router)\.(GET|POST|PUT|DELETE|PATCH|HEAD|OPTIONS)\("([^"]+)"',
      );
      final upstream = <String>{};
      for (final file in ['router.go', 'mcp.go', 'ssh_mcp.go']) {
        final source = File('${directory.path}/$file').readAsStringSync();
        for (final match in registrations.allMatches(source)) {
          final path = match[1] == 'router' ? match[3]! : '/api/v1${match[3]}';
          if (path.startsWith('/api/v1/')) {
            expect(upstream.add('${match[2]} $path'), isTrue);
          }
        }
      }
      final center = File('${directory.path}/acktier_center.go')
          .readAsStringSync();
      final centerGroup = RegExp(r'group := r\.Group\("([^"]+)"')
          .firstMatch(center)![1]!;
      final policyGroup = RegExp(r'policy := group\.Group\("([^"]+)"')
          .firstMatch(center)![1]!;
      final centerRoutes = RegExp(
        r'\b(group|policy)\.(GET|POST|PUT|DELETE)\("([^"]*)"',
      );
      for (final match in centerRoutes.allMatches(center)) {
        final prefix = match[1] == 'policy'
            ? '$centerGroup$policyGroup'
            : centerGroup;
        expect(upstream.add('${match[2]} $prefix${match[3]}'), isTrue);
      }
      final trusted = File('${directory.path}/acktier_trusted_node.go')
          .readAsStringSync();
      final trustedGroup = RegExp(r'group := r\.Group\("([^"]+)"')
          .firstMatch(trusted)![1]!;
      final trustedRoutes = RegExp(
        r'\bgroup\.(GET|POST|PUT|DELETE)\("([^"]*)"',
      );
      for (final match in trustedRoutes.allMatches(trusted)) {
        expect(upstream.add('${match[1]} $trustedGroup${match[2]}'), isTrue);
      }
      expect(upstream, isNotEmpty);
      final desktop = [
        for (final route in ManagementRoute.values)
          '${route.method} /api/v1/${route.template}',
      ];
      expect(desktop, hasLength(desktop.toSet().length));
      expect(desktop.toSet(), upstream);
    },
  );

  test('dispatches the entire management surface to the correct loopback transport', () async {
    const token = 'synthetic-management-token';
    const session = 'synthetic-session-token';
    const binary = [0, 255, 17, 19];
    const transferPath = '/synthetic path/数据 +%.txt';
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final handled = <ManagementRoute>{};
    final failures = <String>[];
    late ManagementRoute expectedRoute;
    late List<String> expectedSegments;
    late Map<String, String> expectedQuery;
    late Object? expectedBody;
    final serving = server.listen((request) async {
      final route = expectedRoute;
      final reply = request.response;
      try {
        expect(request.method, route.method);
        expect(request.uri.pathSegments, ['api', 'v1', ...expectedSegments]);
        expect(request.uri.queryParameters, expectedQuery);
        expect(request.headers.value('authorization'), 'Bearer $token');
        expect(
          request.headers.value('x-ssh-session-token'),
          route.needsSshSessionToken ? session : null,
        );
        expect(request.headers.value('cookie'), isNull);
        handled.add(route);

        if (WebSocketTransformer.isUpgradeRequest(request)) {
          final socket = await WebSocketTransformer.upgrade(request);
          socket.add(jsonEncode({'fixture': route.name}));
          unawaited(socket.close());
          return;
        }
        final bytes = await request.fold(
          BytesBuilder(),
          (buffer, data) => buffer..add(data),
        );
        if (route.wire == ManagementWire.upload) {
          expect(bytes.takeBytes(), binary);
          expect(
            request.headers.contentType?.mimeType,
            'application/octet-stream',
          );
          reply.headers.contentType = ContentType.json;
          reply.write(jsonEncode({'success': true, 'bytes': binary.length}));
        } else {
          final payload = bytes.length == 0
              ? null
              : jsonDecode(utf8.decode(bytes.takeBytes()));
          expect(payload, expectedBody);
          switch (route.wire) {
            case ManagementWire.noContent:
              reply.statusCode = HttpStatus.noContent;
            case ManagementWire.content:
            case ManagementWire.download:
              reply.headers.contentType = ContentType.binary;
              reply.contentLength = binary.length;
              reply.add(binary);
            case ManagementWire.json:
            case ManagementWire.jsonOrWebSocket:
              reply.headers.contentType = ContentType.json;
              reply.write(jsonEncode({'fixture': route.name}));
            default:
              fail('Expected the WebSocket upgrade for ${route.name}');
          }
        }
      } catch (_) {
        failures.add(route.name);
        reply.statusCode = HttpStatus.internalServerError;
      }
      await reply.close();
    });
    final api = AckwrapApi(
      baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
      token: token,
    );
    addTearDown(() async {
      api.close();
      await serving.cancel();
      await server.close(force: true);
    });

    for (final route in ManagementRoute.values) {
      expectedRoute = route;
      final args = <String, Object>{
        for (final key in route.pathParameters)
          key: switch (key) {
            'id' => 7,
            'sessionID' => 'fixture-session',
            'name' => '示例/选择+ %?#',
            'tag' => 'geo-!fixture',
            _ => 'fixture-$key',
          },
      };
      expectedSegments = [
        for (final segment in route.template.split('/'))
          if (segment.startsWith(':') || segment.startsWith('*'))
            '${args[segment.substring(1)]}'
          else
            segment,
      ];
      expectedQuery = {};
      expectedBody = null;
      switch (route.wire) {
        case ManagementWire.upload:
          expectedQuery = {'path': transferPath, 'overwrite': 'false'};
          expect(
            await api.uploadSftp(
              sessionId: 'fixture-session',
              sessionToken: session,
              remotePath: transferPath,
              length: binary.length,
              bytes: Stream.fromIterable([
                binary.take(2).toList(),
                binary.skip(2).toList(),
              ]),
            ),
            binary.length,
          );
        case ManagementWire.download:
          expectedQuery = {'path': transferPath};
          final destination = _DownloadBuffer();
          expect(
            await api.downloadSftp(
              sessionId: 'fixture-session',
              sessionToken: session,
              remotePath: transferPath,
              destination: destination,
            ),
            binary.length,
          );
          expect(destination.bytes.takeBytes(), binary);
          expect(destination.closed, isFalse);
        case ManagementWire.content:
          expectedQuery = {'format': 'binary'};
          final result = await api.readManagementContent(
            route,
            path: args,
            query: expectedQuery,
          );
          expect(result.mediaType, 'application/octet-stream');
          expect(result.bytes, binary);
        case ManagementWire.websocket:
          expect(await api.watchManagement(route).first, {
            'fixture': route.name,
          });
        case ManagementWire.json:
        case ManagementWire.jsonOrWebSocket:
        case ManagementWire.noContent:
          final body = route.method == 'GET' ? null : {'fixture': true};
          expectedBody = body;
          final response = await api.callManagement(
            route,
            path: args,
            body: body,
            sshSessionToken: route.needsSshSessionToken ? session : null,
          );
          expect(
            response,
            route.wire == ManagementWire.noContent
                ? null
                : {'fixture': route.name},
          );
          if (route.wire == ManagementWire.jsonOrWebSocket) {
            expectedQuery = {'interval': '1000'};
            expect(
              await api.watchManagement(route, query: expectedQuery).first,
              {'fixture': route.name},
            );
          }
      }
    }
    expect(failures, isEmpty);
    expect(handled, ManagementRoute.values.toSet());
  });

  test('refuses invalid arguments or transport kinds before sending', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var calls = 0;
    server.listen((request) async {
      calls++;
      request.response.statusCode = 500;
      await request.response.close();
    });
    final api = AckwrapApi(
      baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
    );
    addTearDown(() async {
      api.close();
      await server.close(force: true);
    });
    final invalid = throwsA(isA<ApiException>());
    await expectLater(
      api.callManagement(ManagementRoute.getRealtimeWs),
      invalid,
    );
    await expectLater(
      api.callManagement(ManagementRoute.getDnsServersById),
      invalid,
    );
    await expectLater(
      api.callManagement(
        ManagementRoute.getDnsServersById,
        path: {'id': '../bogus'},
      ),
      invalid,
    );
    await expectLater(
      api.callManagement(
        ManagementRoute.getDnsServersById,
        path: {'id': 7, 'extra': 9},
      ),
      invalid,
    );
    await expectLater(
      api.callManagement(
        ManagementRoute.getRuntime,
        query: {'access_token': 'synthetic'},
      ),
      invalid,
    );
    await expectLater(
      api.callManagement(
        ManagementRoute.getRuntime,
        sshSessionToken: 'synthetic',
      ),
      invalid,
    );
    await expectLater(
      api.callManagement(
        ManagementRoute.getAdvancedSshSessionsBySessionIdMonitor,
        path: {'sessionID': 'synthetic'},
      ),
      invalid,
    );
    expect(() => api.watchManagement(ManagementRoute.getRuntime), invalid);
    expect(calls, 0);
  });
}

class _DownloadBuffer implements StreamConsumer<List<int>> {
  final bytes = BytesBuilder();
  bool closed = false;

  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    await for (final chunk in stream) {
      bytes.add(chunk);
    }
  }

  @override
  Future<void> close() async {
    closed = true;
  }
}
