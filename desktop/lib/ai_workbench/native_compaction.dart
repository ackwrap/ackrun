import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'agent_endpoints.dart';
import 'ai_client_integrator.dart';
import 'ai_local_sessions.dart';

enum CompactState {
  checking,
  waiting,
  busy,
  unavailable,
  authorizationRequired,
  mismatch,
  pending,
  completed,
  failed,
  timedOut,
}

typedef NativeWindow = ({int used, int limit, int compactions});

/// Only the running client's own protocol is allowed to modify history.
/// Commands, host and paths are fixed here, never supplied by a transcript.
class NativeCompaction {
  NativeCompaction({
    required this.integrator,
    this.codexPort = 0,
    this.openCodePort = 0,
    this.command = _run,
    Future<List<String>> Function()? codexListeners,
  }) : _endpoints = AgentEndpoints(
         integrator,
         command,
         codexListeners: codexListeners,
       );

  final AgentEndpoints _endpoints;
  final AiClientIntegrator integrator;
  final int codexPort, openCodePort;
  final AgentCommand command;
  static final _uuid = RegExp(
    r'^[0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$',
  );
  static final _openCodeId = RegExp(r'^ses_[a-zA-Z0-9_-]{1,128}$');

  static bool supports(AiLocalSessionEntry e) {
    if (e.fromBackend || e.partial || e.metadataOnly) return false;
    return switch (e.client) {
      'opencode' => _openCodeId.hasMatch(e.sessionId),
      'codex' || 'agy' || 'claude-code' => _uuid.hasMatch(e.sessionId),
      _ => false,
    };
  }

  Future<CompactState> compact(
    AiLocalSessionEntry e, {
    required bool Function() current,
    int? minimumPercent,
  }) async {
    if (!supports(e) || !current()) return CompactState.unavailable;
    if (minimumPercent != null &&
        e.client != 'codex' &&
        e.client != 'opencode') {
      return CompactState.unavailable;
    }
    try {
      return await switch (e.client) {
        'opencode' || 'codex' => _withOwner(e, current, minimumPercent),
        _ => _cli(e, current),
      };
    } on TimeoutException {
      return CompactState.timedOut;
    } on SocketException {
      return CompactState.unavailable;
    } on ProcessException {
      return CompactState.unavailable;
    } catch (_) {
      // Never forward native stderr, prompts or protocol payloads to the UI.
      return CompactState.failed;
    }
  }

  static Future<String> _run(String binary, List<String> args) async {
    final process = await Process.start(binary, args, runInShell: false);
    final errors = process.stderr.drain<void>();
    try {
      await process.stdin.close();
      final output = await _bounded(process.stdout).timeout(
        Duration(
          seconds: switch (args.first) {
            'agents' || 'conversations' => 12,
            '--resume' || '-r' => 150,
            _ => 5,
          },
        ),
      );
      if (await process.exitCode.timeout(const Duration(seconds: 5)) != 0) {
        throw const FormatException();
      }
      await errors;
      return output;
    } catch (_) {
      process.kill();
      rethrow;
    }
  }

  static Future<String> _bounded(Stream<List<int>> stream) async {
    var size = 0;
    return utf8.decoder
        .bind(
          stream.map((part) {
            size += part.length;
            if (size > 4 << 20) throw const FormatException();
            return part;
          }),
        )
        .join();
  }

  Future<CompactState> _cli(
    AiLocalSessionEntry e,
    bool Function() current,
  ) async {
    final claude = e.client == 'claude-code';
    final binary = await integrator.localExecutable(
      claude ? AiCliClient.claudeCode : AiCliClient.antigravity,
    );
    if (binary == null || !File(binary).isAbsolute || !current()) {
      return CompactState.unavailable;
    }
    final id = e.sessionId;
    final file = File(e.filePath);
    final before = await file.stat();
    if (before.type != FileSystemEntityType.file ||
        (claude &&
            (file.uri.pathSegments.last != '$id.jsonl' ||
                (e.fileBytes > 0 && e.fileBytes != before.size)))) {
      return CompactState.mismatch;
    }
    if (claude) {
      // Even an idle interactive process owns its history. A second process
      // must not resume it. Older CLIs without agents --json fail closed.
      final active = jsonDecode(await command(binary, ['agents', '--json']));
      if (active is! List) return CompactState.unavailable;
      for (final item in active) {
        if (item is! Map ||
            item['sessionId'] is! String ||
            (item['sessionId'] as String).isEmpty) {
          return CompactState.unavailable;
        }
        if (item['sessionId'] == id) {
          return CompactState.busy;
        }
      }
    } else {
      final list = await command(binary, [
        'conversations',
        'list',
        '--limit',
        '0',
      ]);
      final row = const LineSplitter()
          .convert(list)
          .map((s) => s.trim().split(RegExp(r'\s+')))
          .where((parts) => parts.first == id)
          .singleOrNull;
      // ID  81.3 MB  2026-11-20 14:30  idle  Title
      if (row == null || row.length < 6) return CompactState.mismatch;
      if (row[5] != 'idle') return CompactState.busy;
    }
    final now = await file.stat();
    if (!current() ||
        now.size != before.size ||
        now.modified != before.modified) {
      return CompactState.mismatch;
    }
    if (!claude) {
      await command(binary, ['-r', id, '-p', '/compact']);
      return CompactState.pending;
    }
    final stream = await command(binary, [
      '--resume',
      id,
      '-p',
      '/compact',
      '--output-format',
      'stream-json',
      '--verbose',
      '--strict-mcp-config',
      '--tools',
      '',
    ]);
    var completed = false;
    for (final line in const LineSplitter().convert(stream)) {
      if (line.trim().isEmpty) continue;
      final event = jsonDecode(line);
      if (event is! Map) continue;
      if (event['session_id'] != null && event['session_id'] != id) {
        return CompactState.mismatch;
      }
      if (event['is_error'] == true) return CompactState.failed;
      if (event['type'] == 'system' &&
          event['subtype'] == 'compact_boundary' &&
          event['session_id'] == id) {
        completed = true;
      }
    }
    return completed ? CompactState.completed : CompactState.pending;
  }

  Future<CompactState> _withOwner(
    AiLocalSessionEntry e,
    bool Function() current,
    int? minimumPercent,
  ) async {
    final codex = e.client == 'codex';
    final agent = codex ? AiCliClient.codex : AiCliClient.openCode;
    final port = codex ? codexPort : openCodePort;
    var state = CompactState.unavailable;
    await for (final uri in _endpoints.candidates(agent, port)) {
      if (!current()) return CompactState.mismatch;
      var selected = false;
      void select() {
        selected = true;
        _endpoints.remember(agent, uri);
      }

      try {
        state = codex
            ? await _codex(e, current, minimumPercent, uri, select)
            : await _openCode(e, current, minimumPercent, uri, select);
        if (selected || state == CompactState.busy) return state;
      } catch (error) {
        // Only retry discovery while checking ownership. A lost reply after
        // resume or submission must never cause a second compaction.
        if (selected) {
          return error is TimeoutException
              ? CompactState.timedOut
              : CompactState.failed;
        }
        if (port != 0) rethrow;
        state = error is TimeoutException
            ? CompactState.timedOut
            : CompactState.unavailable;
      }
    }
    return state;
  }

  HttpClient _client(Uri endpoint) => HttpClient()
    ..connectionTimeout = const Duration(seconds: 3)
    ..connectionFactory = (uri, host, proxyPort) {
      final unix = endpoint.isScheme('file');
      final expectedHost = unix ? '127.0.0.1' : endpoint.host;
      final port = unix ? 80 : endpoint.port;
      if (uri.host != expectedHost || uri.port != port || host != null) {
        throw const SocketException('Unexpected local endpoint');
      }
      if (unix) {
        final socket = InternetAddress(
          endpoint.toFilePath(),
          type: InternetAddressType.unix,
        );
        return Socket.startConnect(socket, 0);
      }
      return Socket.startConnect(
        uri.host == '::1'
            ? InternetAddress.loopbackIPv6
            : InternetAddress.loopbackIPv4,
        port,
      );
    }
    ..findProxy = (_) => 'DIRECT';

  Future<Object?> _request(
    Uri endpoint,
    String id,
    String suffix, {
    bool post = false,
  }) async {
    final http = _client(endpoint);
    final prefix = suffix.startsWith('/context/')
        ? '/api/experimental'
        : '/api';
    final url = endpoint.replace(path: '$prefix/session/$id$suffix');
    try {
      final req = await http.openUrl(post ? 'POST' : 'GET', url);
      req.followRedirects = false;
      if (post) {
        req.headers.contentType = ContentType.json;
        req.write('{}');
      }
      final resp = await req.close().timeout(const Duration(seconds: 6));
      if (resp.statusCode == 401 || resp.statusCode == 403) {
        return CompactState.authorizationRequired;
      }
      if (resp.statusCode == 409) return CompactState.busy;
      if (resp.statusCode != 200) return null;
      final json = jsonDecode(
        await _bounded(resp).timeout(const Duration(seconds: 6)),
      );
      return json is Map ? json['data'] : null;
    } finally {
      http.close(force: true);
    }
  }

  // OpenCode v2.6.7 packages/protocol/src/groups/session.ts. The usage
  // endpoint is experimental. Do not request verbatim context items.
  Future<NativeWindow?> window(AiLocalSessionEntry e) async {
    if (e.client != 'opencode' || !supports(e)) {
      return null;
    }
    const agent = AiCliClient.openCode;
    await for (final uri in _endpoints.candidates(
      agent,
      openCodePort,
      background: true,
    )) {
      try {
        final data = await _request(uri, e.sessionId, '/context/usage');
        // A reachable service can require authentication or lack this
        // optional API. Don't relaunch the CLI for each session in a batch.
        if (data == CompactState.authorizationRequired || data == null) {
          return null;
        }
        final usage = _parseWindow(data, e);
        if (usage != null) {
          _endpoints.remember(agent, uri);
          return usage;
        }
      } on Exception {
        // The local log remains useful without the optional usage API.
      }
    }
    return null;
  }

  NativeWindow? _parseWindow(Object? data, AiLocalSessionEntry e) {
    if (data
        case {
          'sessionID': final id,
          'window': {'measured': final int n, 'limit': final int size},
          'compactionCount': final int count,
        }
        when id == e.sessionId && n >= 0 && size > 0 && count >= 0) {
      return (used: n, limit: size, compactions: count);
    }
    return null;
  }

  Future<CompactState> _openCode(
    AiLocalSessionEntry e,
    bool Function() current,
    int? minimumPercent,
    Uri uri,
    void Function() select,
  ) async {
    final id = e.sessionId;
    if (minimumPercent != null) {
      final data = await _request(uri, id, '/context/usage');
      if (data is CompactState) return data;
      final usage = _parseWindow(data, e);
      if (usage == null || usage.used * 100 < usage.limit * minimumPercent) {
        return CompactState.mismatch;
      }
    }
    final inbox = await _request(uri, id, '/inbox');
    if (inbox is CompactState) return inbox;
    if (inbox is! List) return CompactState.unavailable;
    if (inbox.isNotEmpty) return CompactState.busy;
    final session = await _request(uri, id, '');
    if (session is CompactState) return session;
    if (session is! Map || session['id'] != id || session['time'] is! Map) {
      return CompactState.mismatch;
    }
    final time = session['time'] as Map;
    if (time['archived'] != null ||
        time['updated'] is! int ||
        time['updated'] != e.updatedAtMs) {
      return CompactState.mismatch;
    }
    select();
    if (time['busy'] != null &&
        (time['idle'] == null || time['busy'] > time['idle'])) {
      return CompactState.busy;
    }
    if (!current()) return CompactState.mismatch;
    final result = await _request(uri, id, '/compact', post: true);
    if (result is CompactState) return result;
    return result is Map &&
            result['type'] == 'compaction' &&
            result['sessionID'] == id
        ? CompactState.pending
        : CompactState.failed;
  }

  // Attach only to a thread loaded in the configured local App Server.
  // Starting an independent server over the same file could fork live state.
  Future<CompactState> _codex(
    AiLocalSessionEntry e,
    bool Function() current,
    int? minimumPercent,
    Uri uri,
    void Function() select,
  ) async {
    final http = _client(uri);
    WebSocket? ws;
    StreamIterator<dynamic>? subscription;
    try {
      final socket = ws = await WebSocket.connect(
        // The explicit port keeps the WebSocket HTTP upgrade URI stable.
        // For a file endpoint the connection factory opens only the socket.
        uri.isScheme('file') ? 'ws://127.0.0.1:80/' : uri.toString(),
        customClient: http,
      ).timeout(const Duration(seconds: 5));
      final input = subscription = StreamIterator(socket);
      final early = <Map>[];
      var sequence = 0;
      Future<Map> next() async {
        if (!await input.moveNext()) throw const FormatException();
        return jsonDecode(input.current as String) as Map;
      }

      Future<Map> call(String method, Map params) async {
        final id = ++sequence;
        socket.add(jsonEncode({'id': id, 'method': method, 'params': params}));
        final deadline = DateTime.now().add(const Duration(seconds: 8));
        while (true) {
          final msg = await next().timeout(deadline.difference(DateTime.now()));
          if (msg['id'] != id) {
            if (method == 'thread/compact/start' &&
                (msg['method'] == 'item/completed' ||
                    msg['method'] == 'turn/completed') &&
                msg['params']?['threadId'] == e.sessionId &&
                early.length < 64) {
              early.add(msg);
            }
            continue;
          }
          return msg['result'] as Map;
        }
      }

      await call('initialize', {
        'clientInfo': {'name': 'ackwrap', 'version': '1'},
      });
      socket.add('{"method":"initialized"}');
      final target = {'threadId': e.sessionId};
      bool matches(Map t) =>
          t['id'] == e.sessionId &&
          t['path'] is String &&
          File(t['path'] as String).absolute.uri ==
              File(e.filePath).absolute.uri;
      final thread = (await call('thread/read', target))['thread'] as Map;
      if (!matches(thread)) return CompactState.mismatch;
      if (thread['status']?['type'] == 'notLoaded') {
        return CompactState.unavailable;
      }
      select();
      if (thread['status']?['type'] != 'idle') return CompactState.busy;
      if (!current()) return CompactState.mismatch;
      final loaded =
          (await call('thread/resume', {
                ...target,
                'excludeTurns': true,
              }))['thread']
              as Map;
      if (!matches(loaded) || !current()) return CompactState.mismatch;
      if (loaded['status']?['type'] != 'idle') return CompactState.busy;
      if (minimumPercent != null) {
        final stat = await File(e.filePath).stat();
        if (!current() ||
            e.contextWindow <= 0 ||
            e.lastInput * 100 < minimumPercent * e.contextWindow ||
            stat.type != FileSystemEntityType.file ||
            e.fileBytes <= 0 ||
            stat.size != e.fileBytes) {
          return CompactState.mismatch;
        }
      }
      await call('thread/compact/start', target);
      final deadline = DateTime.now().add(const Duration(minutes: 2));
      String? compactTurn;
      while (current()) {
        final msg = early.isEmpty
            ? await next().timeout(deadline.difference(DateTime.now()))
            : early.removeAt(0);
        final p = msg['params'];
        if (p is! Map || p['threadId'] != e.sessionId) continue;
        if (msg['method'] == 'item/completed' &&
            p['item']?['type'] == 'contextCompaction') {
          compactTurn = p['turnId'] as String?;
        }
        if (msg['method'] == 'turn/completed' &&
            p['turn']?['id'] == compactTurn &&
            compactTurn != null) {
          return p['turn']['status'] == 'completed'
              ? CompactState.completed
              : CompactState.failed;
        }
      }
      return CompactState.pending;
    } finally {
      unawaited(ws?.close());
      unawaited(subscription?.cancel());
      http.close(force: true);
    }
  }
}
