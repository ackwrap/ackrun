import 'dart:async';
import 'dart:convert';
import 'dart:io';

part 'rule_strategy_fixture.dart';

// Used by native widget tests and by Chrome serving a local static WebUI copy.
// There is no upstream, DNS lookup, asset update, or core in this fixture.
class GeoRuleFixture {
  GeoRuleFixture._(this._server, this._webui, this._sharing, this.strategies);

  static const token = 'synthetic-geo-rule';
  static const siteTag = 'geolocation-!cn';
  static const customTag = 'fixture-video@cn';
  static const groupName = '合成节点组';
  static const privateError = 'https://example.invalid/?token=synthetic-only';
  static const invalidRuleCode = 'not-a-base64-fixture!';
  static final importRuleCode = _wrappedCode(_encodeShare(_incoming, 'proxy'));

  final HttpServer _server;
  final Directory? _webui;
  final bool _sharing;
  final RuleStrategyFixture? strategies;
  final calls = <Map<String, Object?>>[];
  final unexpected = <String>[];
  final rules = <int, Map<String, Object?>>{};
  final mixedBindings = <String, Object?>{};
  final _sockets = <WebSocket>{};
  final slowTagRelease = Completer<void>();
  Completer<void>? holdImport;
  bool failImportReadback = false, _failNextRules = false;

  Uri get base => Uri.parse('http://127.0.0.1:${_server.port}');
  List<Map<String, Object?>> get writes => calls
      .where((row) => row['method'] != 'GET' && row['readOnly'] != true)
      .toList();

  Map<String, Object?> get receipt => {
    'calls': calls,
    'rules': rules.values.toList(),
    if (mixedBindings.isNotEmpty) 'mixedBindings': mixedBindings,
    if (strategies case final strategy?) 'collections': strategy.receipt,
    'unexpected': unexpected,
  };

  String get sharedRuleCode => _encodeShare(
    rules.values.where((row) => row['is_system'] != true).map(_shareItem),
    rules[4]!['outbound'] as String,
  );

  static Future<GeoRuleFixture> start({
    Directory? webui,
    bool sharing = false,
    bool strategy = false,
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final fixtures = strategy ? RuleStrategyFixture() : null;
    final fixture = GeoRuleFixture._(server, webui, sharing, fixtures);
    if (sharing) fixture.rules.addAll(_sharingRules);
    if (fixtures != null) fixture.rules.addAll(fixtures.rules);
    server.listen(fixture._handle);
    return fixture;
  }

  Future<void> close() async {
    if (!slowTagRelease.isCompleted) slowTagRelease.complete();
    if (holdImport case final gate? when !gate.isCompleted) gate.complete();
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
        if (method == 'POST' &&
            path == '/api/v1/nodes/flags' &&
            strategies != null) {
          // Vue resolves flags for picker labels; this is a synthetic read.
          call['readOnly'] = true;
        } else if (path != '/api/v1/rules/import') {
          call['body'] = body;
        }
      }
      final itemPath = RegExp(r'^/api/v1/rules/(\d+)$').firstMatch(path);
      final collectionPath = RegExp(
        r'^/api/v1/collections/(\d+)$',
      ).firstMatch(path);
      final strategy = strategies;
      final result = switch ((method, path)) {
        ('GET', final path)
            when strategy != null && _strategyPreviewReads.containsKey(path) =>
          _strategyPreviewReads[path],
        ('GET', '/api/v1/rules') => _listRules(),
        ('GET', '/api/v1/rules/strategies') when strategy != null =>
          strategy.read(),
        ('POST', '/api/v1/collections') when strategy != null => strategy.save(
          null,
          body,
        ),
        ('PUT', _) when strategy != null && collectionPath != null =>
          strategy.save(int.parse(collectionPath[1]!), body),
        ('GET', '/api/v1/nodes') when strategy != null => strategy.nodes(query),
        ('POST', '/api/v1/nodes/flags') when strategy != null => {'items': []},
        ('GET', '/api/v1/rules/share') when _sharing => {
          'code': sharedRuleCode,
          'rule_count': rules.values
              .where((row) => row['is_system'] != true)
              .length,
        },
        ('POST', '/api/v1/rules/import') when _sharing => await _importRules(
          body,
          call,
        ),
        ('GET', '/api/v1/rules/subscriptions') ||
        ('GET', '/api/v1/rules/geo') => [],
        ('GET', '/api/v1/rules/geo/tags') => await _tags(query),
        ('GET', '/api/v1/node-groups') => strategy?.groups ?? [_group],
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

  Object _listRules() {
    if (_failNextRules) {
      _failNextRules = false;
      throw const _FixtureError(500, privateError);
    }
    return rules.values.toList();
  }

  Future<Object> _importRules(Object? body, Map<String, Object?> call) async {
    if (body is! Map<String, Object?> ||
        body.length != 1 ||
        body['code'] is! String) {
      throw StateError('Import request body did not match {code}');
    }
    final code = body['code'] as String;
    call['body'] = {'code': '[redacted]'};
    call['fixtureCode'] = switch (code) {
      invalidRuleCode => 'invalid',
      _ when code == importRuleCode => 'valid',
      _ => 'unexpected',
    };
    call['codeBytes'] = utf8.encode(code).length;
    if (code == invalidRuleCode) {
      throw const _FixtureError(400, '规则分享码不是有效 Base64；$privateError');
    }
    if (code != importRuleCode) {
      throw StateError('Import must send exact fixture text');
    }
    await holdImport?.future;
    final updated = _sharingRule(3, 20, _incoming[0]);
    final created = _sharingRule(5, 30, _incoming[1]);
    final retained = {...rules[2]!, 'priority': 40};
    final last = {...rules[4]!, 'priority': 50, 'outbound': 'proxy'};
    rules
      ..removeWhere((id, _) => id != 1)
      ..addAll({3: updated, 5: created, 2: retained, 4: last});
    _failNextRules = failImportReadback;
    return {
      'success': true,
      'message': '规则分享码已导入',
      'created': 1,
      'updated': 1,
      'rule_count': 2,
    };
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
    final values = (draft['values'] as List).cast<String>();
    final mixed = draft['rule_type'] == 'mixed';
    final valid = switch (draft['rule_type']) {
      'domain' || 'domain_suffix' || 'domain_keyword' || 'ip_cidr' => true,
      'mixed' => values.every(_validMixedFixtureValue),
      final type =>
        catalog != null &&
          values.every(
            (value) => catalog.contains(
              value.toLowerCase().replaceFirst('$type-', ''),
            ),
          ),
    };
    if (values.isEmpty || !valid) {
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
    if (mixed && strategy != null) {
      if (id != null) throw StateError('Edit must preserve the mixed binding');
      mixedBindings['$nextId'] = strategy;
    }
    return rules[nextId] = {
      ...draft,
      'id': nextId,
      'is_system': false,
      'priority': rules[nextId]?['priority'] ?? (nextId - 99) * 10,
    };
  }

  bool _validMixedFixtureValue(String wire) {
    final colon = wire.indexOf(':');
    if (colon <= 0 || colon == wire.length - 1) return false;
    final type = wire.substring(0, colon);
    final value = wire.substring(colon + 1);
    return _catalog[type]?.contains(
          value.toLowerCase().replaceFirst('$type-', ''),
        ) ??
        true;
  }

  Future<void> _static(HttpRequest request) async {
    final response = request.response;
    final root = _webui, path = request.uri.path;
    if (root != null && request.method == 'GET') {
      if (_sharing && path == '/_fixture/import-input') {
        response.headers.contentType = ContentType.json;
        response.write(
          jsonEncode({
            'share': sharedRuleCode,
            'import': importRuleCode,
            'invalid': invalidRuleCode,
          }),
        );
        await response.close();
        return;
      }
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

Map<String, Object?> _shareItem(Map<String, Object?> rule) => {
  for (final field in [
    'name',
    'enabled',
    'rule_type',
    'values',
    'outbound',
    'invert',
  ])
    field: rule[field],
};

String _encodeShare(
  Iterable<Map<String, Object?>> items,
  String finalOutbound,
) => base64Encode(
  utf8.encode(
    jsonEncode({
      'format': 'ackwrap-route-rules',
      'version': 1,
      'final_outbound': finalOutbound,
      'rules': items.toList(),
    }),
  ),
);

String _wrappedCode(String code) =>
    ' ${code.substring(0, 40)}\n${code.substring(40)} ';

Map<String, Object?> _sharingRule(
  int id,
  int priority,
  Map<String, Object?> item, {
  String? systemKey,
}) => {
  ...item,
  'id': id,
  'priority': priority,
  'is_system': systemKey != null,
  'system_key': ?systemKey,
};

Map<String, Object?> _domainRule(
  String name,
  String value, {
  String outbound = 'direct',
}) => {
  'name': name,
  'enabled': true,
  'rule_type': 'domain_suffix',
  'values': [value],
  'outbound': outbound,
  'invert': false,
};

final _incoming = [
  _domainRule('合成更新规则', 'after.example.invalid'),
  _domainRule('合成新增规则', 'new.example.invalid', outbound: 'block'),
];

final _sharingRules = {
  1: _sharingRule(1, 10, {
    ..._domainRule('广告拦截', 'ad.example.invalid', outbound: 'block'),
    'rule_type': 'mixed',
    'values': ['domain_suffix:ad.example.invalid'],
  }, systemKey: 'ad_block'),
  2: _sharingRule(2, 20, _domainRule('合成保留规则', 'keep.example.invalid')),
  3: _sharingRule(3, 30, _domainRule('合成更新规则', 'before.example.invalid')),
  4: _sharingRule(4, 40, {
    ..._domainRule('最终策略', ''),
    'rule_type': 'fallback',
    'values': <String>[],
  }, systemKey: 'global_direct'),
};

Future<void> main(List<String> args) async {
  final sharing = args.length == 2 && args[1] == '--sharing';
  final strategy = args.length == 2 && args[1] == '--strategy';
  if ((!sharing && !strategy && args.length != 1) ||
      !File('${args.first}/index.html').existsSync()) {
    stderr.writeln(
      'Usage: dart test/support/geo_rule_fixture.dart <static WebUI directory> [--sharing|--strategy]',
    );
    exitCode = 2;
    return;
  }
  final fixture = await GeoRuleFixture.start(
    webui: Directory(args.first),
    sharing: sharing,
    strategy: strategy,
  );
  stdout.writeln(fixture.base);
}
