import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ackwrap_desktop/ackwrap_api.dart';
import 'package:ackwrap_desktop/desktop_settings_api.dart';
import 'package:flutter_test/flutter_test.dart';

const _token = 'synthetic-api-token+/%';
const _time = 1700000000123;
const _runtime = {
  'status': 'running',
  'version': 'synthetic-version',
  'core_mode': 'embedded',
  'platform': 'windows',
  'proxy_port': 7890,
  'core_uptime_seconds': 25,
  'uptime_seconds': 3600,
};

void main() {
  test('accepts only loopback HTTP origins and normalizes localhost', () {
    expect(
      AckwrapApi.parseBaseUri(' HTTP://localhost:8080/ ').toString(),
      'http://127.0.0.1:8080',
    );
    expect(AckwrapApi.parseBaseUri('http://127.1.2.3').port, 80);
    expect(
      AckwrapApi.parseBaseUri('http://[0:0:0:0:0:0:0:1]:8080').host,
      '::1',
    );
    for (final input in [
      'https://127.0.0.1:8080',
      '127.0.0.1:8080',
      'http://127.0.0.1.remote.invalid',
      'http://192.0.2.1',
      'http://127.1',
      'http://0.0.0.0',
      'http://[::ffff:127.0.0.1]',
      'http://[::2]',
      'http://localhost.',
      'http://synthetic-user:synthetic-password@127.0.0.1',
      'http://@127.0.0.1',
      'http://127.0.0.1?',
      'http://127.0.0.1#',
      'http://127.0.0.1/api/v1',
      'http://127.0.0.1/temp/..',
      'http://127.0.0.1//',
      'http://127.0.0.1:0',
      'http://127.0.0.1:65536',
    ]) {
      expect(
        () => AckwrapApi.parseBaseUri(input),
        throwsA(isA<ApiException>()),
        reason: input,
      );
    }
    expect(
      () => AckwrapApi(baseUri: Uri.parse('http://192.0.2.1')),
      throwsA(isA<ApiException>()),
    );
    expect(
      () => AckwrapApi(
        baseUri: Uri.parse('http://127.0.0.1'),
        token: 'synthetic\r\nheader',
      ),
      throwsA(isA<ApiException>()),
    );
  });

  test('reads runtime and config metadata with header-only auth', () async {
    final calls = <String>[];
    final base = await _serve((request) {
      calls.add('${request.method} ${request.uri}');
      expect(
        request.headers.value(HttpHeaders.authorizationHeader),
        'Bearer $_token',
      );
      expect(request.headers.value(HttpHeaders.cookieHeader), isNull);
      request.response.cookies.add(Cookie('ackwrap_api_token', 'synthetic'));
      return _json(
        request,
        request.uri.path.endsWith('/runtime')
            ? _runtime
            : {'has_config': true, 'file_name': 'active.json'},
      );
    });
    final api = _api(base, token: _token);
    final runtime = await api.getRuntime();
    expect(runtime.status, 'running');
    expect(runtime.isRunning, isTrue);
    expect(runtime.version, 'synthetic-version');
    expect(runtime.coreMode, 'embedded');
    expect(runtime.platform, 'windows');
    expect(runtime.proxyPort, 7890);
    expect(runtime.coreUptimeSeconds, 25);
    expect(runtime.uptimeSeconds, 3600);
    final config = await api.getConfig();
    expect(config.hasConfig, isTrue);
    expect(config.fileName, 'active.json');
    expect(calls, [
      'GET /api/v1/runtime',
      'GET /api/v1/config/status?validate=false',
    ]);
  });

  test(
    'managed requests follow a new port and never fall back to a stale one',
    () async {
      final calls = <int>[];
      Future<Uri> serveRuntime(int generation) => _serve((request) {
        calls.add(generation);
        expect(
          request.headers.value(HttpHeaders.authorizationHeader),
          'Bearer $_token',
        );
        return _json(request, {..._runtime, 'version': 'instance-$generation'});
      });
      final first = await serveRuntime(1);
      final second = await serveRuntime(2);
      int? port = first.port;
      final api = AckwrapApi.managed(
        readConnection: () async {
          final currentPort = port;
          return currentPort == null
              ? null
              : (port: currentPort, token: _token);
        },
      );
      addTearDown(api.close);

      expect((await api.getRuntime()).version, 'instance-1');
      expect(api.resolvedEndpoint, first);
      await api.handOffSshWorkbench((endpoint, token) async {
        expect(endpoint, isNull);
        expect(token, isNull);
      });
      port = second.port;
      expect((await api.getRuntime()).version, 'instance-2');
      expect(api.resolvedEndpoint, second);
      port = null;
      await expectLater(
        api.getRuntime(),
        throwsA(isA<ManagedServiceUnavailable>()),
      );
      expect(api.resolvedEndpoint, isNull);
      expect(calls, [1, 2]);
    },
  );

  test('Unix managed HTTP and WebSocket never fall back to TCP', () async {
    final directory = await Directory.systemTemp.createTemp('ack-panel-');
    addTearDown(() => directory.delete(recursive: true));
    final path = '${directory.path}/management.sock';
    final address = InternetAddress(path, type: InternetAddressType.unix);
    final server = await HttpServer.bind(address, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      expect(
        request.headers.value(HttpHeaders.authorizationHeader),
        'Bearer $_token',
      );
      if (request.uri.path == '/api/v1/realtime/ws') {
        final socket = await WebSocketTransformer.upgrade(request);
        socket.listen((_) {});
        socket.add(jsonEncode({'type': 'runtime.status', 'data': _runtime}));
        await socket.close();
        return;
      }
      await _json(request, _runtime);
    });

    var tcpRequests = 0;
    final tcp = await _serve((request) async {
      tcpRequests++;
      await _json(request, _runtime);
    });
    final api = AckwrapApi.managed(
      readConnection: () async => (port: tcp.port, token: _token),
      socketPath: path,
    );
    addTearDown(api.close);
    expect((await api.getRuntime()).version, 'synthetic-version');
    expect((await api.events().first).runtimeStatus, _runtime['status']);
    await server.close(force: true);
    await expectLater(api.getRuntime(), throwsA(isA<ApiException>()));
    await expectLater(api.events().first, throwsA(isA<ApiException>()));
    expect(tcpRequests, 0);
  }, skip: !(Platform.isLinux || Platform.isMacOS));

  test(
    'recognizes Ackwrap runtime state without requiring a version',
    () async {
      final responses = <Object>[
        {'status': 'no_config', 'core_mode': 'embedded', 'platform': 'windows'},
        {..._runtime, 'status': 'stopped', 'version': ''},
        {'status': 'running', 'platform': 'windows'},
        {..._runtime, 'core_mode': 'external'},
        {..._runtime, 'status': 'ok'},
        {..._runtime, 'platform': ' '},
        {..._runtime, 'proxy_port': '7890'},
        'not an Ackwrap server',
      ];
      var index = 0;
      final base = await _serve((request) {
        expect(request.headers.value(HttpHeaders.authorizationHeader), isNull);
        return _json(request, responses[index++]);
      });
      final api = _api(base, token: '  ');
      final missingVersion = await api.getRuntime();
      expect(missingVersion.status, 'no_config');
      expect(missingVersion.isRunning, isFalse);
      expect(missingVersion.version, '');
      expect(missingVersion.proxyPort, isNull);
      expect(missingVersion.coreUptimeSeconds, isNull);
      expect((await api.getRuntime()).version, '');
      for (var i = 2; i < responses.length; i++) {
        await expectLater(api.getRuntime(), throwsA(isA<ApiException>()));
      }
    },
  );

  test('posts core actions and PUTs a group name encoded once', () async {
    const group = '策略 / Proxy+#?%2F';
    const member = 'synthetic-node / 节点';
    final calls = <String>[];
    final base = await _serve((request) async {
      calls.add('${request.method} ${request.uri}');
      switch (request.method) {
        case 'GET':
          if (request.uri.pathSegments.length == 6 &&
              request.uri.pathSegments[3] == 'proxies' &&
              request.uri.pathSegments.last == 'delay') {
            expect(request.uri.pathSegments[4], member);
            await _json(request, {'delay': 108});
            return;
          }
          if (request.uri.pathSegments.length == 6 &&
              request.uri.pathSegments[3] == 'group' &&
              request.uri.pathSegments.last == 'delay') {
            expect(request.uri.pathSegments[4], group);
            await _json(request, {member: 108});
            return;
          }
          await _json(request, {
            'proxies': {
              group: {
                'type': 'Selector',
                'all': [member, 'DIRECT'],
                'now': 'DIRECT',
              },
              'Auto': {
                'type': 'URLTest',
                'all': [member],
                'now': '',
              },
              member: {
                'type': 'VLESS',
                'udp': true,
                'history': [
                  {'time': '2026-12-04T00:00:00Z', 'delay': 108},
                ],
              },
              'DIRECT': {'type': 'Direct'},
            },
          });
        case 'PUT':
          expect(request.uri.pathSegments.last, group);
          expect(request.uri.pathSegments.length, 5);
          expect(request.headers.contentType?.mimeType, 'application/json');
          expect(jsonDecode(await utf8.decoder.bind(request).join()), {
            'name': member,
          });
          request.response.statusCode = HttpStatus.noContent;
          await request.response.close();
        default:
          expect(await utf8.decoder.bind(request).join(), isEmpty);
          await _json(request, {'success': true, 'message': 'ignored'});
      }
    });
    final api = _api(base);
    for (final action in CoreAction.values) {
      await api.runCoreAction(action);
    }
    final groups = await api.getGroups();
    expect(groups.map((group) => group.name), [group, 'Auto']);
    expect(groups.first.members, [member, 'DIRECT']);
    expect(groups.first.selected, 'DIRECT');
    expect(groups.first.isSelectable, isTrue);
    expect(groups.first.isPolicyGroup, isTrue);
    expect(groups.first.memberDetails[member]?.protocolLabel, 'vless / udp');
    expect(groups.first.memberDetails[member]?.delayMs, 108);
    expect(groups.last.selected, isNull);
    expect(groups.last.isSelectable, isFalse);
    expect(groups.last.isPolicyGroup, isFalse);
    await api.selectProxy(group, member);
    expect(await api.testProxyDelay(member), 108);
    expect(await api.testGroupDelay(group), {member: 108});
    await expectLater(
      api.selectProxy('..', member),
      throwsA(isA<ApiException>()),
    );
    await expectLater(
      api.testProxyDelay('..'),
      throwsA(isA<ApiException>()),
    );
    await expectLater(
      api.testGroupDelay('.'),
      throwsA(isA<ApiException>()),
    );
    expect(calls, [
      'POST /api/v1/core/start',
      'POST /api/v1/core/stop',
      'POST /api/v1/core/reload-config',
      'POST /api/v1/core/restart',
      'GET /api/v1/clash/proxies',
      'PUT /api/v1/clash/proxies/${Uri.encodeComponent(group)}',
      'GET /api/v1/clash/proxies/${Uri.encodeComponent(member)}/delay?timeout=5000',
      'GET /api/v1/clash/group/${Uri.encodeComponent(group)}/delay?timeout=6000',
    ]);
  });

  test(
    'preserves HTTP error status without exposing server messages',
    () async {
      var status = HttpStatus.unauthorized;
      final base = await _serve(
        (request) => _json(request, {
          'error': {'message': 'Bearer $_token'},
        }, status: status),
      );
      final api = _api(base, token: _token);
      for (final code in [401, 403, 404, 502]) {
        status = code;
        await expectLater(api.getRuntime(), throwsA(_httpFailure(code)));
      }
      status = 401;
      await expectLater(api.events().toList(), throwsA(_httpFailure(401)));
      await expectLater(api.traffic().toList(), throwsA(_httpFailure(401)));
    },
  );

  test('missing nodes use a local message for initial configuration', () async {
    var code = 'NO_ENABLED_NODES';
    final base = await _serve(
      (request) => _json(request, {
        'error': {'code': code, 'message': 'Bearer $_token'},
      }, status: HttpStatus.conflict),
    );
    final api = _api(base, token: _token);
    final missing = isA<ApiException>()
        .having((e) => e.code, 'code', 'NO_ENABLED_NODES')
        .having((e) => e.message, 'message', isNot(contains(_token)));
    await expectLater(api.generateDefaultConfig(), throwsA(missing));
    await expectLater(api.runCoreAction(CoreAction.start), throwsA(missing));
    code = 'CONFIG_CONFIRMATION_REQUIRED';
    final review = isA<ApiException>()
        .having((e) => e.code, 'code', code)
        .having((e) => e.message, 'message', isNot(contains(_token)));
    await expectLater(api.runCoreAction(CoreAction.start), throwsA(review));
    await expectLater(api.runCoreAction(CoreAction.reload), throwsA(review));
    code = 'OTHER_CONFLICT';
    await expectLater(api.generateDefaultConfig(), throwsA(_httpFailure(409)));
  });

  test('does not report success for unconfirmed action responses', () async {
    final base = await _serve(
      (request) =>
          _json(request, {'success': false, 'message': 'Bearer $_token'}),
    );
    final api = _api(base, token: _token);
    await expectLater(
      api.runCoreAction(CoreAction.stop),
      throwsA(_httpFailure(null)),
    );
    await expectLater(
      api.selectProxy('Group', 'Node'),
      throwsA(_httpFailure(null)),
    );
  });

  test(
    'Geo source sends one partial HTTP PUT and preserves other settings',
    () async {
      var source = 'sagernet';
      final calls = <String>[];
      final base = await _serve((request) async {
        expect(request.uri.toString(), '/api/v1/settings/general');
        expect(
          request.headers.value(HttpHeaders.authorizationHeader),
          'Bearer $_token',
        );
        calls.add(request.method);
        if (request.method == 'GET') {
          await _json(request, {
            'auto_start_core': false,
            'geo_source': source,
          });
        } else {
          expect(request.method, 'PUT');
          final data = jsonDecode(await utf8.decoder.bind(request).join());
          expect(data, {'geo_source': 'loyalsoldier'});
          source = 'loyalsoldier';
          await _json(request, {'success': true});
        }
      });
      final settings = DesktopSettingsApi(
        _api(base, token: _token).workspaceRequest,
      );
      expect(await settings.getCoreAndGeoSettings(), (
        autoStart: false,
        source: GeoDataSource.sagernet,
      ));
      await settings.setGeoDataSource(GeoDataSource.loyalsoldier);
      expect(await settings.getCoreAndGeoSettings(), (
        autoStart: false,
        source: GeoDataSource.loyalsoldier,
      ));
      expect(calls, ['GET', 'PUT', 'GET']);
    },
  );

  test('installation pins the confirmed version and preserves the conflict code only', () async {
    final base = await _serve((request) async {
      expect(request.method, 'POST');
      expect(request.uri.path, '/api/v1/app/update');
      expect(jsonDecode(await utf8.decoder.bind(request).join()), {
        'expected_version': '1.6.4',
      });
      await _json(request, {
        'error': {
          'code': 'APP_UPDATE_VERSION_CHANGED',
          'message': 'private fixture',
        },
      }, status: HttpStatus.conflict);
    });
    final api = DesktopSettingsApi(_api(base, token: _token).workspaceRequest);
    await expectLater(
      api.installAppUpdate('1.6.4'),
      throwsA(
        isA<ApiException>()
            .having((e) => e.code, 'code', 'APP_UPDATE_VERSION_CHANGED')
            .having(
              (e) => e.message,
              'message',
              isNot(contains('private fixture')),
            ),
      ),
    );
  });

  test('never follows HTTP or WebSocket redirects', () async {
    var redirectHits = 0;
    final target = await _serve((request) {
      redirectHits++;
      return _json(request, _runtime);
    });
    final base = await _serve((request) async {
      request.response.statusCode = HttpStatus.temporaryRedirect;
      request.response.headers.set(
        HttpHeaders.locationHeader,
        target.replace(path: '/redirect-target').toString(),
      );
      await request.response.close();
    });
    final api = _api(base, token: _token);
    await expectLater(api.getRuntime(), throwsA(_httpFailure(307)));
    await expectLater(api.events().toList(), throwsA(_httpFailure(307)));
    await expectLater(api.traffic().toList(), throwsA(_httpFailure(307)));
    expect(redirectHits, 0);
  });

  test('rejects oversized chunked bodies and closes active requests', () async {
    final received = Completer<void>();
    final base = await _serve((request) async {
      if (request.uri.path.endsWith('/runtime')) {
        received.complete();
        return;
      }
      request.response.headers.chunkedTransferEncoding = true;
      request.response.add(Uint8List(2 * 1024 * 1024 + 1));
      try {
        await request.response.close();
      } on IOException {
        // The client can close before the mock finishes writing.
      }
    });
    final api = _api(base);
    await expectLater(
      api.getConfig(),
      throwsA(
        isA<ApiException>().having(
          (error) => error.message,
          'message',
          contains('过大'),
        ),
      ),
    );
    final pending = api.getRuntime();
    final failure = expectLater(pending, throwsA(isA<ApiException>()));
    await received.future;
    api.close();
    await failure.timeout(const Duration(seconds: 2));
    await expectLater(api.getRuntime(), throwsA(isA<ApiException>()));
  });

  test(
    'maps both log histories and hides credentials in text and tags',
    () async {
      final calls = <String>[];
      final base = await _serve((request) {
        calls.add('${request.method} ${request.uri}');
        return _json(request, [
          if (request.uri.path.endsWith('/core'))
            {
              'id': 1,
              'time': _time,
              'level': 'info',
              'line':
                  'connected via vless://synthetic-uuid@node.invalid and $_token',
            }
          else
            {
              'id': 2,
              'time': _time + 1,
              'level': 'warn',
              'message':
                  r'Bearer synthetic-other password="synthetic \"pass\"" ready',
              'tag': 'config.token=$_token',
            },
        ]);
      });
      final api = _api(base, token: _token);
      final core = (await api.getLogs(LogSource.core)).single;
      final app = (await api.getLogs(LogSource.app, limit: 17)).single;
      expect(core.id, 1);
      expect(core.time.millisecondsSinceEpoch, _time);
      expect(core.level, 'info');
      expect(core.message, 'connected via [REDACTED] and [REDACTED]');
      expect(core.tag, isNull);
      expect(app.id, 2);
      expect(app.time.millisecondsSinceEpoch, _time + 1);
      expect(app.level, 'warn');
      expect(app.message, 'Bearer [REDACTED] password=[REDACTED] ready');
      expect(app.tag, 'config.token=[REDACTED]');
      expect(calls, [
        'GET /api/v1/logs/core?limit=200',
        'GET /api/v1/logs/tool?limit=17',
      ]);
    },
  );

  test('one live socket follows the active log source', () async {
    final peer = Completer<WebSocket>();
    final base = await _serve((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      socket.listen((_) {});
      peer.complete(socket);
    });
    final api = _api(base, token: _token);
    LogSource? source;
    final events = StreamIterator(api.events(logSource: () => source));
    addTearDown(events.cancel);
    final first = events.moveNext();
    final socket = await peer.future;
    addTearDown(socket.close);
    void sendLogs() {
      for (final type in ['core.log', 'tool.log']) {
        socket.add(jsonEncode({
          'type': type,
          'data': {
            'id': 1,
            'time': _time,
            'level': 'info',
            'line': 'core',
            'message': 'access_token=$_token',
          },
        }));
      }
      socket.add(jsonEncode({'type': 'runtime.status', 'data': _runtime}));
    }

    sendLogs();
    expect(await first, isTrue);
    expect(events.current.type, 'runtime.status');
    for (final active in [LogSource.app, LogSource.core]) {
      source = active;
      sendLogs();
      expect(await events.moveNext(), isTrue);
      expect(events.current.log?.message,
          active == LogSource.app ? 'access_token=[REDACTED]' : 'core');
      expect(await events.moveNext(), isTrue);
      expect(events.current.type, 'runtime.status');
    }
    await events.cancel();
  });

  test(
    'streams status and sanitized logs; cancellation allows a fresh socket',
    () async {
      var connections = 0;
      final firstClosed = Completer<void>();
      final secondClosed = Completer<void>();
      final base = await _serve((request) async {
        expect(request.method, 'GET');
        expect(request.uri.toString(), '/api/v1/realtime/ws');
        expect(
          request.headers.value(HttpHeaders.authorizationHeader),
          'Bearer $_token',
        );
        final socket = await WebSocketTransformer.upgrade(request);
        addTearDown(() => socket.close());
        final closed = connections++ == 0 ? firstClosed : secondClosed;
        socket.listen((_) {}, onDone: closed.complete);
        socket.add('{bad-json');
        socket.add([0, 1]);
        socket.add(jsonEncode({'type': 'unrelated', 'data': null}));
        socket.add(jsonEncode({'type': 'core.log', 'data': 'malformed data'}));
        socket.add(
          jsonEncode({'type': 'core.status', 'data': 'x' * (1024 * 1024)}),
        );
        socket.add(jsonEncode({'type': 'runtime.status', 'data': _runtime}));
        socket.add(
          jsonEncode({
            'type': 'core.status',
            'data': {'status': 'stopping'},
          }),
        );
        socket.add(
          jsonEncode({
            'type': 'config.status',
            'data': {'has_config': true},
          }),
        );
        socket.add(
          jsonEncode({
            'type': 'core.log',
            'data': {
              'id': 1,
              'time': _time,
              'level': 'info',
              'line': 'connected',
            },
          }),
        );
        socket.add(
          jsonEncode({
            'type': 'tool.log',
            'data': {
              'id': 2,
              'time': _time + 1,
              'level': 'warn',
              'message': 'access_token=$_token',
              'tag': 'runtime.check',
            },
          }),
        );
        socket.add(
          jsonEncode({
            'type': 'subscription.sync',
            'data': {'status': 'syncing', 'progress': 50},
          }),
        );
        socket.add(jsonEncode({'type': 'subscription.sync_all'}));
        socket.add(
          jsonEncode({
            'type': 'route_rule_subscription.sync',
            'data': {'id': 1, 'status': 'failed', 'error': 'token=$_token'},
          }),
        );
        socket.add(
          jsonEncode({
            'type': 'route_rule_subscription.sync_all',
            'data': {'status': 'completed', 'total': 1, 'failed': 1},
          }),
        );
        socket.add(
          jsonEncode({
            'type': 'node_group.updated',
            'data': {'created': 1},
          }),
        );
        socket.add(
          jsonEncode({
            'type': 'node.traceroute',
            'data': {
              'trace_id': 'fixture-trace',
              'uid': '0000000000000001',
              'status': 'hop',
              'resolved_ip': '192.0.2.1',
              'hop': {
                'ttl': 1,
                'attempts': [
                  {'success': true, 'ip': '198.51.100.5', 'rtt_ms': 1.25},
                ],
              },
            },
          }),
        );
      });
      final api = _api(base, token: _token);
      final first = await api.events().take(11).toList();
      expect(first.map((event) => event.type), [
        'runtime.status',
        'core.status',
        'config.status',
        'core.log',
        'tool.log',
        'subscription.sync',
        'subscription.sync_all',
        'route_rule_subscription.sync',
        'route_rule_subscription.sync_all',
        'node_group.updated',
        'node.traceroute',
      ]);
      expect(first.first.log, isNull);
      expect(first.first.runtimeStatus, 'running');
      expect(first[1].runtimeStatus, 'stopping');
      expect(first[2].runtimeStatus, isNull);
      expect(first[3].log?.message, 'connected');
      expect(first[4].log?.message, 'access_token=[REDACTED]');
      expect(first[4].log?.tag, 'runtime.check');
      expect(first[5].subscriptionStatus, 'syncing');
      expect(first[7].log, isNull);
      expect(first[7].subscriptionStatus, isNull);
      expect(first.last.trace?.hop?.rtt, 1.25);
      await firstClosed.future.timeout(const Duration(seconds: 2));

      final second = StreamIterator(api.events());
      addTearDown(second.cancel);
      expect(await second.moveNext(), isTrue);
      expect(second.current.type, 'runtime.status');
      api.close();
      await secondClosed.future.timeout(const Duration(seconds: 2));
      expect(connections, 2);
      expect(await api.events().isEmpty, isTrue);
    },
  );
}

Future<Uri> _serve(Future<void> Function(HttpRequest) handle) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() => server.close(force: true));
  server.listen(handle);
  return Uri(scheme: 'http', host: '127.0.0.1', port: server.port);
}

AckwrapApi _api(Uri base, {String? token}) {
  final api = AckwrapApi(baseUri: base, token: token);
  addTearDown(api.close);
  return api;
}

Future<void> _json(
  HttpRequest request,
  Object? data, {
  int status = HttpStatus.ok,
}) async {
  request.response.statusCode = status;
  request.response.headers.contentType = ContentType.json;
  request.response.write(jsonEncode(data));
  await request.response.close();
}

Matcher _httpFailure(int? status) => isA<ApiException>()
    .having((error) => error.statusCode, 'statusCode', status)
    .having(
      (error) => error.toString(),
      'description',
      isNot(contains(_token)),
    );
