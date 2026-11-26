import 'dart:async';
import 'dart:convert';
import 'dart:io';

// Used by native widget tests and by Chrome serving a local static WebUI copy.
// There is no upstream, DNS lookup, asset update, or core in this fixture.
class GeoRuleFixture {
  GeoRuleFixture._(this._server, this._webui);

  static const token = 'synthetic-geo-rule';
  static const siteTag = 'geolocation-!cn';
  static const customTag = 'fixture-video@cn';
  static const groupName = '合成节点组';
  static const privateError = 'https://example.invalid/?token=synthetic-only';

  final HttpServer _server;
  final Directory? _webui;
  final calls = <Map<String, Object?>>[];
  final unexpected = <String>[];
  final rules = <int, Map<String, Object?>>{};
  final _sockets = <WebSocket>{};
  final slowTagRelease = Completer<void>();

  Uri get base => Uri.parse('http://127.0.0.1:${_server.port}');
  List<Map<String, Object?>> get writes =>
      calls.where((row) => row['method'] != 'GET').toList();

  Map<String, Object?> get receipt => {
    'calls': calls,
    'rules': rules.values.toList(),
    'unexpected': unexpected,
  };

  static Future<GeoRuleFixture> start({Directory? webui}) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final fixture = GeoRuleFixture._(server, webui);
    server.listen(fixture._handle);
    return fixture;
  }

  Future<void> close() async {
    if (!slowTagRelease.isCompleted) slowTagRelease.complete();
    for (final socket in _sockets.toList()) {
      unawaited(socket.close());
    }
    await _server.close(force: true);
  }

  Future<void> _handle(HttpRequest request) async {
    final path = request.uri.path, method = request.method;
    final response = request.response;
    if (!path.startsWith('/api/v1/')) {
      await _static(request);
      return;
    }
    if (path == '/api/v1/realtime/ws' &&
        _webui != null &&
        WebSocketTransformer.isUpgradeRequest(request)) {
      final socket = await WebSocketTransformer.upgrade(request);
      _sockets.add(socket);
      socket.listen((_) {}, onDone: () => _sockets.remove(socket));
      return;
    }
    response.headers.contentType = ContentType.json;
    final call = <String, Object?>{'method': method, 'path': path};
    try {
      if (request.headers.value(HttpHeaders.authorizationHeader) !=
          'Bearer $token') {
        response.statusCode = 401;
        unexpected.add('$method $path (authorization)');
        return;
      }
      final query = request.uri.queryParameters;
      if (query.isNotEmpty) call['query'] = query;
      calls.add(call);
      Object? body;
      if (method != 'GET') {
        body = jsonDecode(await utf8.decoder.bind(request).join());
        call['body'] = body;
      }
      final itemPath = RegExp(r'^/api/v1/rules/(\d+)$').firstMatch(path);
      final result = switch ((method, path)) {
        ('GET', '/api/v1/rules') => rules.values.toList(),
        ('GET', '/api/v1/rules/subscriptions') ||
        ('GET', '/api/v1/rules/geo') => [],
        ('GET', '/api/v1/rules/geo/tags') => await _tags(query),
        ('GET', '/api/v1/node-groups') => [_group],
        ('GET', '/api/v1/settings/connectivity') => {
          'test_url': 'http://127.0.0.1:1/fixture-ignored',
          'interval_seconds': 300,
        },
        ('POST', '/api/v1/rules') => _save(null, body),
        ('PUT', _) when itemPath != null => _save(
          int.parse(itemPath[1]!),
          body,
        ),
        _ => throw StateError('Unexpected fixture request'),
      };
      response.write(jsonEncode(result));
    } on _FixtureError catch (error) {
      response.statusCode = error.status;
      response.write(
        jsonEncode({
          'error': {'message': error.message},
        }),
      );
    } catch (_) {
      unexpected.add('$method $path');
      response.statusCode = 500;
      response.write('{}');
    } finally {
      call['status'] = response.statusCode;
      await response.close();
    }
  }

  Future<Object> _tags(Map<String, String> query) async {
    final kind = query['type'], text = query['q']?.toLowerCase() ?? '';
    final catalog = _catalog[kind];
    if (catalog == null || query['limit'] != '100') {
      throw StateError('Tag query contract mismatch');
    }
    if (text == 'slow') await slowTagRelease.future;
    if (text == 'search-failure') throw const _FixtureError(500, privateError);
    final ready = text != 'missing-db';
    return {
      'type': kind,
      'ready': ready,
      'total': ready ? catalog.length : 0,
      'tags': [
        if (ready)
          for (final tag in catalog)
            if (tag.contains(text)) tag,
      ],
      'message': ready ? '查询完成' : '$kind 数据库未就绪',
    };
  }

  Object _save(int? id, Object? body) {
    final draft = Map<String, Object?>.of(body as Map<String, Object?>);
    final catalog = _catalog[draft['rule_type']];
    final values = draft['values'] as List;
    if (catalog == null ||
        values.isEmpty ||
        values.any(
          (value) => !catalog.contains(
            (value as String).toLowerCase().replaceFirst(
              '${draft['rule_type']}-',
              '',
            ),
          ),
        )) {
      throw const _FixtureError(400, '无此合成分类');
    }
    final strategy = draft.remove('strategy');
    if (id == null && draft['outbound'] == 'proxy' && strategy == null) {
      throw StateError('Missing nested strategy');
    }
    if (id != null && !rules.containsKey(id)) {
      throw const _FixtureError(404, '规则不存在');
    }
    final nextId = id ?? 100 + rules.length;
    return rules[nextId] = {
      ...draft,
      'id': nextId,
      'is_system': false,
      'priority': rules[nextId]?['priority'] ?? (nextId - 99) * 10,
    };
  }

  Future<void> _static(HttpRequest request) async {
    final response = request.response;
    final root = _webui, path = request.uri.path;
    if (root != null && request.method == 'GET') {
      if (path == '/_fixture/receipt') {
        response.headers.contentType = ContentType.json;
        response.write(jsonEncode(receipt));
        await response.close();
        return;
      }
      final name = switch (path) {
        '/' || '/rules' => 'index.html',
        _ when _asset.hasMatch(path) => path.substring(1),
        _ => null,
      };
      if (name != null) {
        final file = File('${root.path}/$name');
        if (await file.exists()) {
          response.headers.contentType = ContentType.parse(
            _mimes[name.split('.').last]!,
          );
          response.headers.set(
            'Content-Security-Policy',
            "connect-src 'self' ws://${base.authority}",
          );
          await response.addStream(file.openRead());
          await response.close();
          return;
        }
      }
    }
    response.statusCode = 404;
    unexpected.add('${request.method} $path');
    await response.close();
  }
}

class _FixtureError implements Exception {
  const _FixtureError(this.status, this.message);
  final int status;
  final String message;
}

final _asset = RegExp(
  r'^(?:/favicon\.(?:png|ico)|/assets/[A-Za-z0-9._-]+\.(?:js|css|png|svg|ico|woff2?))$',
);
const _mimes = {
  'html': 'text/html; charset=utf-8',
  'js': 'application/javascript; charset=utf-8',
  'css': 'text/css; charset=utf-8',
  'ico': 'image/x-icon',
  'png': 'image/png',
  'svg': 'image/svg+xml',
  'woff': 'font/woff',
  'woff2': 'font/woff2',
};

const _catalog = {
  'geoip': ['cn', 'private', 'us'],
  'geosite': [GeoRuleFixture.siteTag, GeoRuleFixture.customTag, 'slow-result'],
};

const _group = {
  'id': 7,
  'name': GeoRuleFixture.groupName,
  'type': 'selector',
  'filter_protocols': '',
  'filter_subscriptions': '',
  'node_uids': '[]',
  'filter_include': '',
  'filter_exclude': '',
  'matched_node_count': 3,
  'enabled': true,
  'priority': 10,
  'test_url': 'http://127.0.0.1:1/fixture-ignored',
  'test_interval': 300,
  'tolerance': 100,
};

Future<void> main(List<String> args) async {
  if (args.length != 1 || !File('${args.single}/index.html').existsSync()) {
    stderr.writeln(
      'Usage: dart test/support/geo_rule_fixture.dart <static WebUI directory>',
    );
    exitCode = 2;
    return;
  }
  final fixture = await GeoRuleFixture.start(webui: Directory(args.single));
  stdout.writeln(fixture.base);
}
