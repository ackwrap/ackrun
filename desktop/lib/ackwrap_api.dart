import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

enum CoreAction { start, stop, reload }

enum LogSource { core, app }

class RuntimeInfo {
  const RuntimeInfo({
    required this.status,
    required this.version,
    required this.coreMode,
    required this.platform,
    this.proxyPort,
    this.coreUptimeSeconds,
  });

  final String status;
  final String version;
  final String coreMode;
  final String platform;
  final int? proxyPort;
  final int? coreUptimeSeconds;

  bool get isRunning => status == 'running';
}

class ConfigInfo {
  const ConfigInfo({required this.hasConfig, this.fileName});

  final bool hasConfig;
  final String? fileName;
}

class ProxyGroup {
  const ProxyGroup({
    required this.name,
    required this.type,
    required this.members,
    this.selected,
  });

  final String name;
  final String type;
  final List<String> members;
  final String? selected;

  bool get isSelectable => type == 'Selector';
}

class LogEntry {
  const LogEntry({
    required this.id,
    required this.time,
    required this.level,
    required this.message,
    this.tag,
  });

  final int id;
  final DateTime time;
  final String level;
  final String message;
  final String? tag;
}

class RealtimeEvent {
  const RealtimeEvent({required this.type, this.log});

  final String type;
  final LogEntry? log;
}

abstract interface class DesktopApi {
  Future<RuntimeInfo> getRuntime();
  Future<ConfigInfo> getConfig();
  Future<void> runCoreAction(CoreAction action);
  Future<List<ProxyGroup>> getGroups();
  Future<void> selectProxy(String group, String member);
  Future<List<LogEntry>> getLogs(LogSource source, {int limit = 200});
  Stream<RealtimeEvent> events();
  void close();
}

class ApiException implements Exception {
  const ApiException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

class AckwrapApi implements DesktopApi {
  AckwrapApi({required Uri baseUri, String? token})
    : _baseUri = parseBaseUri(baseUri.toString()),
      _token = _parseToken(token);

  static const _requestTimeout = Duration(seconds: 8);
  // Reload can use the 60-second readiness budget for both the new core and
  // a rollback, in addition to stopping the previous instance.
  static const _coreActionTimeout = Duration(seconds: 150);
  static const _maxResponseBytes = 2 * 1024 * 1024;
  static const _maxRealtimeChars = 1024 * 1024;
  static const _maxLogEntries = 1000;
  static const _runtimeStates = {
    'running',
    'stopped',
    'no_config',
    'not_installed',
    'error',
  };

  static const _invalidBase = ApiException(
    '请输入 HTTP 环回地址，例如 http://127.0.0.1:8080。',
  );
  static const _invalidResponse = ApiException('响应不符合 Ackwrap API 格式。');
  static const _transportError = ApiException('无法连接本地 Ackwrap API。');
  static const _closedClient = ApiException('Ackwrap API 客户端已关闭。');

  // Check the original string as Uri.parse normalizes away some forbidden
  // inputs, such as dot segments or empty user info.
  static final _basePattern = RegExp(
    r'^http://(?:localhost|(?:[0-9]{1,3}\.){3}[0-9]{1,3}|\[[0-9a-f:.]+\])'
    r'(?::[0-9]{1,5})?/?$',
    caseSensitive: false,
  );
  static final _tokenPattern = RegExp(r'^[!-~]+$');
  // Start only at the beginning of a URL scheme candidate; otherwise a long
  // dotted word can make the regex rescan the same suffix many times.
  static final _logUrl = RegExp(
    r'''(?<![a-z0-9+.-])[a-z0-9+.-]+://[^\s"'<>]+''',
    caseSensitive: false,
  );
  static final _logAuth = RegExp(
    r'''(\b(?:Bearer|Basic)[ \t]+)[^\s"'<>]+''',
    caseSensitive: false,
  );
  static final _logCredential = RegExp(
    r'''\b((?:access[_-]?token|(?:ackwrap[_-]?)?api[_-]?(?:token|key)|token|'''
    r'''secret|password|passwd|private[_-]?key|psk|uuid)["']?\s*[:=]\s*)'''
    r'''(?:"(?:[^"\\]|\\[\s\S])*(?:"|$)|'(?:[^'\\]|\\[\s\S])*(?:'|$)|[^\s"'&,;<>]+)''',
    caseSensitive: false,
  );

  final Uri _baseUri;
  final String? _token;
  final _clients = <HttpClient>{};
  final _sockets = <WebSocket>{};
  bool _closed = false;

  /// Accepts only HTTP on numeric IPv4 (127/8) or IPv6 (::1) loopback.
  /// `localhost` is rewritten to `127.0.0.1` without a DNS lookup.
  /// Only an optional port and a single trailing slash are allowed.
  static Uri parseBaseUri(String value) {
    final input = value.trim();
    if (!_basePattern.hasMatch(input)) throw _invalidBase;
    try {
      final uri = Uri.parse(input);
      final address = uri.host == 'localhost'
          ? InternetAddress.loopbackIPv4
          : InternetAddress.tryParse(uri.host);
      if (address == null ||
          !address.isLoopback ||
          uri.port < 1 ||
          uri.port > 65535) {
        throw _invalidBase;
      }
      final host = address.type == InternetAddressType.IPv6
          ? InternetAddress.loopbackIPv6.address
          : address.rawAddress.join('.');
      return Uri(scheme: 'http', host: host, port: uri.port);
    } on FormatException {
      throw _invalidBase;
    }
  }

  static String? _parseToken(String? token) {
    final trimmed = token?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    if (!_tokenPattern.hasMatch(trimmed)) {
      throw const ApiException('API Token 只能包含非空白的 ASCII 字符。');
    }
    return trimmed;
  }

  @override
  Future<RuntimeInfo> getRuntime() async {
    final data = await _request('GET', ['runtime']);
    if (data case {
      'core_mode': 'embedded',
      'status': final String status,
      'platform': final String platform,
    } when _runtimeStates.contains(status) && platform.trim().isNotEmpty) {
      final version = data['version'];
      final port = data['proxy_port'];
      final uptime = data['core_uptime_seconds'];
      if ((version == null || version is String) &&
          (port == null || (port is int && port > 0 && port <= 65535)) &&
          (uptime == null || (uptime is int && uptime >= 0))) {
        return RuntimeInfo(
          status: status,
          version: version as String? ?? '',
          coreMode: 'embedded',
          platform: platform,
          proxyPort: port as int?,
          coreUptimeSeconds: uptime as int?,
        );
      }
    }
    throw _invalidResponse;
  }

  @override
  Future<ConfigInfo> getConfig() async {
    final data = await _request(
      'GET',
      ['config', 'status'],
      query: {'validate': 'false'},
    );
    if (data case {'has_config': final bool hasConfig}) {
      final fileName = data['file_name'];
      if (fileName == null || fileName is String) {
        return ConfigInfo(hasConfig: hasConfig, fileName: fileName as String?);
      }
    }
    throw _invalidResponse;
  }

  @override
  Future<void> runCoreAction(CoreAction action) async {
    final endpoint = switch (action) {
      CoreAction.start => 'start',
      CoreAction.stop => 'stop',
      CoreAction.reload => 'reload-config',
    };
    final data = await _request('POST', [
      'core',
      endpoint,
    ], timeout: _coreActionTimeout);
    if (data is! Map<String, Object?> || data['success'] != true) {
      throw const ApiException('Ackwrap 未确认核心操作成功。');
    }
  }

  @override
  Future<List<ProxyGroup>> getGroups() async {
    final data = await _request('GET', ['clash', 'proxies']);
    if (data case {'proxies': final Map<String, Object?> proxies}) {
      final groups = <ProxyGroup>[];
      for (final MapEntry(key: name, value: proxy) in proxies.entries) {
        if (proxy is! Map<String, Object?> || !proxy.containsKey('all')) {
          continue;
        }
        final all = proxy['all'];
        final type = proxy['type'];
        final now = proxy['now'];
        if (all is! List<Object?> ||
            all.any((member) => member is! String) ||
            type is! String ||
            (now != null && now is! String)) {
          throw _invalidResponse;
        }
        groups.add(
          ProxyGroup(
            name: name,
            type: type,
            members: List<String>.unmodifiable(all.cast<String>()),
            selected: now is String && now.isNotEmpty ? now : null,
          ),
        );
      }
      return List.unmodifiable(groups);
    }
    throw _invalidResponse;
  }

  @override
  Future<void> selectProxy(String group, String member) async {
    // Uri normalizes dot segments, so never substitute either for a name.
    if (group.isEmpty || group == '.' || group == '..' || member.isEmpty) {
      throw const ApiException('策略组或节点名称无效。');
    }
    await _request(
      'PUT',
      ['clash', 'proxies', group],
      body: {'name': member},
      expectNoContent: true,
    );
  }

  @override
  Future<List<LogEntry>> getLogs(LogSource source, {int limit = 200}) async {
    if (limit < 1 || limit > _maxLogEntries) {
      throw const ApiException('日志数量须介于 1 和 1000 之间。');
    }
    final data = await _request(
      'GET',
      ['logs', if (source == LogSource.core) 'core' else 'tool'],
      query: {'limit': '$limit'},
    );
    if (data is! List<Object?>) throw _invalidResponse;
    return List.unmodifiable(data.map((entry) => _parseLog(entry, source)));
  }

  @override
  Stream<RealtimeEvent> events() {
    late final StreamController<RealtimeEvent> stream;
    HttpClient? handshake;
    WebSocket? activeSocket;
    var canceled = false;

    Future<void> connect() async {
      try {
        if (_closed) return;
        final uri = _endpoint(['realtime', 'ws']);
        final socket = await _withClient(
          _requestTimeout,
          (client) {
            handshake = client;
            final token = _token;
            return WebSocket.connect(
              uri.replace(scheme: 'ws').toString(),
              headers: token == null
                  ? null
                  : {HttpHeaders.authorizationHeader: 'Bearer $token'},
              compression: CompressionOptions.compressionOff,
              customClient: _UpgradeHttpClient(client, uri),
            );
          },
          discardLateResult: (socket) => unawaited(_closeSocket(socket)),
        );
        if (_closed || canceled) {
          unawaited(_closeSocket(socket));
          return;
        }
        activeSocket = socket;
        _sockets.add(socket);
        socket.pingInterval = const Duration(seconds: 20);
        await stream.addStream(
          socket.transform(
            StreamTransformer<dynamic, RealtimeEvent>.fromHandlers(
              handleData: (frame, sink) {
                final event = _parseFrame(frame);
                if (event != null) sink.add(event);
              },
              handleError: (_, _, sink) => sink.addError(_transportError),
            ),
          ),
          cancelOnError: true,
        );
      } on ApiException catch (error) {
        if (!canceled && !_closed) stream.addError(error);
      } finally {
        if (activeSocket case final socket?) _closeActiveSocket(socket);
        unawaited(stream.close());
      }
    }

    stream = StreamController(
      onListen: () => unawaited(connect()),
      onCancel: () {
        canceled = true;
        if (handshake case final client?) _releaseClient(client);
        if (activeSocket case final socket?) _closeActiveSocket(socket);
      },
    );
    return stream.stream;
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    for (final client in _clients.toList()) {
      _releaseClient(client);
    }
    for (final socket in _sockets.toList()) {
      _closeActiveSocket(socket);
    }
  }

  Uri _endpoint(List<String> path, [Map<String, String>? query]) => Uri(
    scheme: 'http',
    host: _baseUri.host,
    port: _baseUri.port,
    path: '/api/v1/${path.map(Uri.encodeComponent).join('/')}',
    queryParameters: query,
  );

  Future<Object?> _request(
    String method,
    List<String> path, {
    Map<String, String>? query,
    Map<String, String>? body,
    Duration timeout = _requestTimeout,
    bool expectNoContent = false,
  }) => _withClient(timeout, (client) async {
    final request = await _openDirect(client, method, _endpoint(path, query));
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    if (_token case final token?) {
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    }
    if (body != null) {
      final bytes = utf8.encode(jsonEncode(body));
      request.headers.contentType = ContentType.json;
      request.contentLength = bytes.length;
      request.add(bytes);
    }
    final response = await request.close();
    final status = response.statusCode;
    if (status < 200 || status >= 300) throw _httpError(status);
    if (expectNoContent) {
      if (status != HttpStatus.noContent) throw _invalidResponse;
      return null;
    }

    const tooLarge = ApiException('Ackwrap API 响应过大。');
    if (response.contentLength > _maxResponseBytes) throw tooLarge;
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response) {
      if (chunk.length > _maxResponseBytes - bytes.length) throw tooLarge;
      bytes.add(chunk);
    }
    try {
      return jsonDecode(utf8.decode(bytes.takeBytes()));
    } on FormatException {
      throw _invalidResponse;
    }
  });

  Future<T> _withClient<T>(
    Duration timeout,
    Future<T> Function(HttpClient) operation, {
    void Function(T)? discardLateResult,
  }) async {
    if (_closed) throw _closedClient;
    // Scope the client to one request so a deadline or close() can abort
    // a stalled response body without disrupting another request.
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 3)
      ..autoUncompress = false
      ..findProxy = (_) => 'DIRECT';
    _clients.add(client);
    try {
      final pending = operation(client);
      try {
        return await pending.timeout(timeout);
      } on TimeoutException {
        if (discardLateResult != null) {
          unawaited(pending.then<void>(discardLateResult, onError: (_, _) {}));
        }
        throw const ApiException('Ackwrap API 请求超时。');
      }
    } on ApiException {
      rethrow;
    } on WebSocketException catch (error) {
      final status = error.httpStatusCode;
      if (status != null && status >= 300) throw _httpError(status);
      throw const ApiException('无法建立 Ackwrap 实时连接。');
    } catch (_) {
      // Do not pass through server bodies, handshake details, or IO errors.
      throw _closed ? _closedClient : _transportError;
    } finally {
      _releaseClient(client);
    }
  }

  static ApiException _httpError(int status) => ApiException(switch (status) {
    HttpStatus.unauthorized => 'API Token 缺失或无效（HTTP 401）。',
    HttpStatus.forbidden => 'Ackwrap API 拒绝访问（HTTP 403）。',
    >= 300 && < 400 => 'Ackwrap API 不允许重定向（HTTP $status）。',
    _ => 'Ackwrap API 请求失败（HTTP $status）。',
  }, statusCode: status);

  LogEntry _parseLog(Object? data, LogSource source) {
    final messageKey = source == LogSource.core ? 'line' : 'message';
    if (data case {
      'id': final int id,
      'time': final int time,
      'level': final String level,
    } when time >= -8640000000000000 && time <= 8640000000000000) {
      final message = data[messageKey];
      final tag = source == LogSource.app ? data['tag'] : null;
      if (message is String && (tag == null || tag is String)) {
        return LogEntry(
          id: id,
          time: DateTime.fromMillisecondsSinceEpoch(time, isUtc: true),
          level: _redactLog(level),
          message: _redactLog(message),
          tag: tag is String ? _redactLog(tag) : null,
        );
      }
    }
    throw _invalidResponse;
  }

  RealtimeEvent? _parseFrame(Object? frame) {
    // dart:io delivers complete messages; cap work before decoding JSON.
    if (frame is! String || frame.length > _maxRealtimeChars) return null;
    try {
      final data = jsonDecode(frame);
      if (data case {'type': final String type}) {
        return switch (type) {
          'runtime.status' ||
          'core.status' ||
          'config.status' => RealtimeEvent(type: type),
          'core.log' || 'tool.log' => RealtimeEvent(
            type: type,
            log: _parseLog(
              data['data'],
              type == 'core.log' ? LogSource.core : LogSource.app,
            ),
          ),
          _ => null,
        };
      }
    } on FormatException {
      // Ignore a malformed frame without dropping the realtime connection.
    } on ApiException {
      // Ignore a malformed log entry, just as an unknown event is ignored.
    }
    return null;
  }

  String _redactLog(String value) {
    final redacted = value
        .replaceAll(_logUrl, '[REDACTED]')
        .replaceAllMapped(_logAuth, (match) => '${match[1]}[REDACTED]')
        .replaceAllMapped(_logCredential, (match) => '${match[1]}[REDACTED]');
    final token = _token;
    return token == null ? redacted : redacted.replaceAll(token, '[REDACTED]');
  }

  void _releaseClient(HttpClient client) {
    if (_clients.remove(client)) client.close(force: true);
  }

  void _closeActiveSocket(WebSocket socket) {
    if (_sockets.remove(socket)) unawaited(_closeSocket(socket));
  }

  static Future<void> _closeSocket(WebSocket socket) async {
    try {
      await socket.close(WebSocketStatus.goingAway);
    } catch (_) {
      // The socket may already have been disconnected by the peer.
    }
  }
}

Future<HttpClientRequest> _openDirect(
  HttpClient client,
  String method,
  Uri uri,
) async {
  final request = await client.openUrl(method, uri);
  request.followRedirects = false;
  request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
  return request;
}

// dart:io's WebSocket.connect uses openUrl on its custom client. Keep its
// handshake validation but use the fixed, validated URL and forbid redirects.
final class _UpgradeHttpClient implements HttpClient {
  _UpgradeHttpClient(this._client, this._uri);

  final HttpClient _client;
  final Uri _uri;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) =>
      _openDirect(_client, method, _uri);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
