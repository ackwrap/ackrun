part of 'ackwrap_api.dart';

typedef ManagementContent = ({String mediaType, Uint8List bytes});
typedef SshTerminalSend = void Function(String type, Map<String, Object?> data);

/// A validated JSON document that must retain its original number tokens.
class ManagementJsonSource {
  const ManagementJsonSource(this.text);

  final String text;
}

/// Direct access to registered `/api/v1` routes. Existing feature APIs still
/// own their form validation and DTOs; this facade owns the wire protocol.
extension AckwrapManagementRoutes on AckwrapApi {
  static ApiException get _badCall =>
      ApiException(strings.managementInterfaceNotValidForCall);
  static const _sshTextLimit = 13 << 20;
  static const _uploadLimit = 512 << 20;
  static const _contentLimit = 32 << 20;
  static const _transferTimeout = Duration(minutes: 15);

  Future<Object?> callManagement(
    ManagementRoute route, {
    Map<String, Object> path = const {},
    Map<String, String>? query,
    Object? body,
    String? sshSessionToken,
  }) async {
    if (route.wire != ManagementWire.json &&
            route.wire != ManagementWire.jsonOrWebSocket &&
            route.wire != ManagementWire.noContent ||
        route.method == 'GET' && body != null) {
      throw _badCall;
    }
    final segments = _managementPath(route, path, query);
    final sessionToken = _sessionToken(route, sshSessionToken);
    final backup = route == ManagementRoute.postAiBackup;
    final isText = switch (route) {
      ManagementRoute.getAdvancedSshSessionsBySessionIdSftpText ||
      ManagementRoute.putAdvancedSshSessionsBySessionIdSftpText => true,
      _ => false,
    };
    return _request(
      route.method,
      segments,
      query: query,
      body: body,
      timeout: AckwrapApi._workspaceTimeout(route.method, segments, body),
      expectNoContent: route.wire == ManagementWire.noContent,
      sshSessionToken: sessionToken,
      maxRequestBytes: backup
          ? 12 << 20
          : isText
          ? _sshTextLimit
          : AckwrapApi._maxRequestBytes,
      maxResponseBytes: backup
          ? 12 << 20
          : isText
          ? _sshTextLimit
          : AckwrapApi._maxResponseBytes,
    );
  }

  Stream<Map<String, Object?>> watchManagement(
    ManagementRoute route, {
    Map<String, String>? query,
  }) {
    if (route.wire != ManagementWire.websocket &&
        route.wire != ManagementWire.jsonOrWebSocket) {
      throw _badCall;
    }
    final parameters = query == null
        ? null
        : Map<String, String>.unmodifiable(query);
    return _webSocketStream(
      _managementPath(route, const {}, parameters),
      (message) => message is Map<String, Object?> ? message : null,
      query: parameters,
      maxFrameChars: route == ManagementRoute.getClashTraffic
          ? AckwrapApi._maxTrafficChars
          : AckwrapApi._maxRealtimeChars,
      pingInterval: route == ManagementRoute.getRealtimeWs
          ? const Duration(seconds: 20)
          : null,
    );
  }

  /// A separate authenticated socket owns each terminal session.
  Stream<Map<String, Object?>> sshTerminalEvents(
    void Function(SshTerminalSend send) onReady,
  ) => _webSocketStream(
    ManagementRoute.getRealtimeWs.bind(const {}),
    (message) => message is Map<String, Object?> ? message : null,
    pingInterval: const Duration(seconds: 20),
    onConnected: (socket) => onReady((type, data) {
      if (socket.readyState != WebSocket.open) {
        throw AckwrapApi._transportError;
      }
      socket.add(jsonEncode({'type': type, 'data': data}));
    }),
  );

  /// JSON and binary rule-set content share the Go content endpoints.
  Future<ManagementContent> readManagementContent(
    ManagementRoute route, {
    required Map<String, Object> path,
    Map<String, String>? query,
  }) async {
    if (route.wire != ManagementWire.content) throw _badCall;
    final segments = _managementPath(route, path, query);
    return _withClient(
      AckwrapApi._workspaceTimeout(route.method, segments, null),
      (client) async {
        final request = await _openAuthorized(
          client,
          route.method,
          segments,
          query: query,
          accept: '*/*',
        );
        final response = await AckwrapApi._checkedResponse(
          request,
          path: segments,
        );
        final bytes = await AckwrapApi._readResponseBytes(
          response,
          _contentLimit,
        );
        return (
          mediaType:
              response.headers.contentType?.mimeType ??
              'application/octet-stream',
          bytes: bytes,
        );
      },
    );
  }

  /// The caller supplies the exact byte count and opens the source itself.
  Future<int> uploadSftp({
    required String sessionId,
    required String sessionToken,
    required String remotePath,
    required int length,
    required Stream<List<int>> bytes,
    bool overwrite = false,
  }) async {
    if (length < 0 || length > _uploadLimit || remotePath.isEmpty) {
      throw _badCall;
    }
    const route = ManagementRoute.postAdvancedSshSessionsBySessionIdSftpUpload;
    final query = {'path': remotePath, 'overwrite': '$overwrite'};
    final path = _managementPath(route, {'sessionID': sessionId}, query);
    final token = _sessionToken(route, sessionToken);
    return _withClient(_transferTimeout, (client) async {
      final request = await _openAuthorized(
        client,
        route.method,
        path,
        query: query,
        sshSessionToken: token,
      );
      request.headers.contentType = ContentType.binary;
      request.contentLength = length;
      await request.addStream(_exactLength(bytes, length));
      final response = await AckwrapApi._checkedResponse(request, path: path);
      final data = AckwrapApi._decodeJson(
        await AckwrapApi._readResponseBytes(
          response,
          AckwrapApi._maxResponseBytes,
        ),
      );
      if (data case {
        'success': true,
        'bytes': final int written,
      } when written == length) {
        return written;
      }
      throw AckwrapApi._invalidResponse;
    });
  }

  /// The caller supplies the output consumer and owns its close and cleanup.
  Future<int> downloadSftp({
    required String sessionId,
    required String sessionToken,
    required String remotePath,
    required StreamConsumer<List<int>> destination,
    int maxBytes = _uploadLimit,
  }) async {
    if (maxBytes < 0 || remotePath.isEmpty) throw _badCall;
    const route = ManagementRoute.getAdvancedSshSessionsBySessionIdSftpDownload;
    final query = {'path': remotePath};
    final path = _managementPath(route, {'sessionID': sessionId}, query);
    final token = _sessionToken(route, sessionToken);
    return _withClient(_transferTimeout, (client) async {
      final request = await _openAuthorized(
        client,
        route.method,
        path,
        query: query,
        sshSessionToken: token,
        accept: 'application/octet-stream',
      );
      final response = await AckwrapApi._checkedResponse(request, path: path);
      final length = response.contentLength;
      if (length < 0 ||
          response.headers.contentType?.mimeType !=
              'application/octet-stream') {
        throw AckwrapApi._invalidResponse;
      }
      if (length > maxBytes) {
        throw ApiException(strings.sftpDownloadsMoreThanAllowed);
      }
      await destination.addStream(_exactLength(response, length));
      return length;
    });
  }

  static List<String> _managementPath(
    ManagementRoute route,
    Map<String, Object> arguments,
    Map<String, String>? query,
  ) {
    if (query?.keys.any(
          (key) => const {
            'access_token',
            'x-ssh-session-token',
          }.contains(key.toLowerCase()),
        ) ==
        true) {
      throw _badCall;
    }
    try {
      return route.bind(arguments);
    } on FormatException {
      throw _badCall;
    }
  }

  static String? _sessionToken(ManagementRoute route, String? input) {
    if (!route.needsSshSessionToken) {
      if (input != null) throw _badCall;
      return null;
    }
    if (input == null ||
        input.length > 1024 ||
        !AckwrapApi._tokenPattern.hasMatch(input)) {
      throw ApiException(strings.provideEffectiveSshSessionToToken);
    }
    return input;
  }

  static Stream<List<int>> _exactLength(
    Stream<List<int>> source,
    int length,
  ) async* {
    var remaining = length;
    await for (final chunk in source) {
      if (chunk.length > remaining) {
        throw ApiException(strings.sftpDataLengthDoesNotMatch);
      }
      remaining -= chunk.length;
      yield chunk;
    }
    if (remaining != 0) throw ApiException(strings.sftpDataLengthDoesNotMatch);
  }
}
