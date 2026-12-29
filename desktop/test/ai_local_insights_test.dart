import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ackwrap_desktop/ai_workbench/agent_endpoints.dart';
import 'package:ackwrap_desktop/ai_workbench/ai_client_integrator.dart';
import 'package:ackwrap_desktop/ai_workbench/ai_local_insights.dart';
import 'package:ackwrap_desktop/ai_workbench/ai_local_report.dart';
import 'package:ackwrap_desktop/ai_workbench/ai_local_sessions.dart';
import 'package:ackwrap_desktop/ai_workbench/native_compaction.dart';
import 'package:ackwrap_desktop/ai_workbench/session_monitor.dart';
import 'package:flutter_test/flutter_test.dart';

final clock = DateTime(2026, 11, 10, 14);
int ago(int days) =>
    clock.subtract(Duration(days: days)).millisecondsSinceEpoch;
AiLocalSessionEntry entry(
  String id, [
  Map<String, dynamic> extras = const {},
]) => AiLocalSessionEntry.fromJson({
  'client': 'codex',
  'session_id': id,
  'title': 'A synthetic task',
  'project_name': 'sample',
  'project_path': '/test/sample',
  'git_branch': 'work',
  'updated_at_ms': ago(0),
  'file_bytes': 128,
  'file_path': '/tmp/$id.jsonl',
  ...extras,
}, localReport: true);

const _session = '11111111-1111-4111-8111-111111111111';

class _TestClient extends NativeCompaction {
  _TestClient() : super(integrator: const AiClientIntegrator());
  int calls = 0;
  bool busy = false;
  final reply = Completer<CompactState>();

  @override
  Future<CompactState> compact(
    AiLocalSessionEntry e, {
    required bool Function() current,
    int? minimumPercent,
  }) {
    expect(current(), isTrue);
    expect(minimumPercent, 90);
    calls++;
    if (busy) return Future.value(CompactState.busy);
    return reply.future;
  }
}

void main() {
  test('Context uses recent samples, not lifetime or peak usage', () {
    final r = ContextReading(
      entry('new', {
        'context_window': 100000,
        'last_input': 80000,
        'recent_inputs': [50000, 70000, 80000],
        'peak_input': 99000,
        'input_tokens': 5000000,
      }),
    );
    expect(r.percent, 80);
    expect(r.remaining, 20000);
    expect(r.growth, 15000);
    expect(r.callsLeft, 2);
    final unknown = ContextReading(
      entry('old', {
        'recent_inputs': [100, 10, 50],
        'last_input': 50,
      }),
    );
    expect(unknown.callsLeft, isNull);
    expect(unknown.percent, isNull);
    expect(
      ContextReading(
        r.item,
        native: (used: 0, limit: 50, compactions: 1),
      ).percent,
      0,
    );
  });

  test('Monitoring ignores cached, stale and incomplete data and serializes actions', () async {
    final client = _TestClient();
    var alerts = 0, scans = 0;
    final monitor = SessionMonitor(
      changed: () {},
      refresh: () {
        scans++;
        return true;
      },
      alert: (n) => alerts += n,
    );
    addTearDown(monitor.reset);
    const options = MonitorOptions(enabled: true, autoClients: {'codex'});
    final tmp = Directory.systemTemp.createTempSync('monitor_prefs_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final file = File('${tmp.path}/preferences.json');
    await const LocalPreferences(monitor: options).write(file);
    final prefs = LocalPreferences.read(file);
    expect(prefs.monitor.toJson(), options.toJson());
    expect(const LocalPreferences().monitor.autoClients, isEmpty);
    AiLocalSessionEntry sample(
      int at,
      int n, {
      int compactions = 0,
      bool partial = false,
    }) => entry(_session, {
      'updated_at_ms': at,
      'last_input': n,
      'context_window': 100,
      'partial': partial,
      'compactions': compactions,
      'file_path': '',
    });
    void update(AiLocalSessionEntry e, {bool fresh = true}) => monitor.update(
      insights: LocalInsights.analyze([e], prefs),
      options: prefs.monitor,
      client: client,
      fresh: fresh,
    );
    final old = DateTime.now()
        .subtract(const Duration(days: 45))
        .millisecondsSinceEpoch;
    update(sample(old, 95), fresh: false);
    update(sample(old, 95));
    expect(alerts, 0);
    final now = DateTime.now().millisecondsSinceEpoch;
    await Future<void>.delayed(const Duration(milliseconds: 20));
    update(sample(now + 1, 96, partial: true));
    expect(client.calls, 0);
    final current = sample(now + 2, 97);
    update(current);
    expect(monitor.supportsCompaction(current), isTrue);
    await monitor.compact(current);
    expect(client.calls, 1);
    expect(alerts, 1);
    client.reply.complete(CompactState.pending);
    await Future<void>.delayed(Duration.zero);
    expect(scans, 1);
    final attempt = monitor.attempts[current.identity]!;
    expect(attempt.state, CompactState.pending);
    update(sample(now + 3, 98));
    expect(monitor.supportsCompaction(current), isFalse);
    expect(alerts, 1);
    expect(attempt.state, CompactState.pending);
    update(sample(now + 4, 0, compactions: 1));
    expect(attempt.state, CompactState.completed);
    expect(attempt.after, isNull);
    update(sample(now + 5, 10, compactions: 1));
    update(sample(now + 6, 95, compactions: 1));
    expect(attempt.after, 10);
    expect(client.calls, 1);
    monitor.reset();
    expect(monitor.supportsCompaction(current), isFalse);
    await monitor.compact(current);
    expect(client.calls, 1);
  });

  test('Manual compaction skips archived and snoozed sessions', () async {
    final monitor = SessionMonitor(
      changed: () {},
      refresh: () => false,
      alert: (_) {},
    );
    addTearDown(monitor.reset);
    final client = _TestClient();
    final item = entry(_session);
    for (final view in [LocalView.archived, LocalView.snoozed]) {
      final prefs = const LocalPreferences().mark(item, view, clock);
      monitor.update(
        insights: LocalInsights.analyze([item], prefs, now: clock),
        options: prefs.monitor,
        client: client,
        fresh: false,
      );
      expect(monitor.supportsCompaction(item), isFalse);
      await monitor.compact(item);
    }
    expect(client.calls, 0);
  });

  test('Busy automation waits for idle and stops when disabled', () async {
    final client = _TestClient()..busy = true;
    final refreshed = Completer<void>();
    final monitor = SessionMonitor(
      interval: const Duration(milliseconds: 20),
      changed: () {},
      refresh: () {
        refreshed.complete();
        return true;
      },
      alert: (_) {},
    );
    addTearDown(monitor.reset);
    const options = MonitorOptions(enabled: true, autoClients: {'codex'});
    final e = entry(_session, {
      'updated_at_ms': DateTime.now().millisecondsSinceEpoch,
      'file_path': '',
      'context_window': 100,
      'last_input': 95,
    });
    monitor.update(
      insights: LocalInsights.analyze([e], const LocalPreferences()),
      options: options,
      client: client,
      fresh: false,
    );
    expect(client.calls, 0);
    await monitor.compact(e, automatic: true);
    expect(monitor.attempts[e.identity]!.state, CompactState.waiting);
    client.busy = false;
    client.reply.complete(CompactState.completed);
    await refreshed.future.timeout(const Duration(seconds: 2));
    expect(client.calls, 2);
    expect(monitor.attempts[e.identity]!.state, CompactState.completed);
    expect(monitor.read(e).awaitingSample, isTrue);
    expect(monitor.read(e).percent, isNull);
    monitor.reset();
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(client.calls, 2);
    expect(monitor.attempts, isEmpty);
  });

  test(
    'Watch coalesces local log changes and releases subscriptions',
    () async {
      final tmp = Directory.systemTemp.createTempSync('monitor_watch_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final file = File('${tmp.path}/.claude/projects/demo/one.jsonl');
      file.parent.createSync(recursive: true);
      final refreshed = Completer<void>();
      var scans = 0;
      final monitor = SessionMonitor(
        interval: const Duration(milliseconds: 60),
        changed: () {},
        refresh: () {
          if (++scans == 1) refreshed.complete();
          return true;
        },
        alert: (_) {},
      );
      addTearDown(monitor.reset);
      monitor.update(
        insights: LocalInsights.analyze([
          entry('one', {'client': 'claude-code', 'file_path': file.path}),
        ], const LocalPreferences()),
        home: tmp,
        options: const MonitorOptions(enabled: true),
        client: _TestClient(),
        fresh: false,
      );
      expect(scans, 0);
      file.writeAsStringSync('{}');
      file.writeAsStringSync('{}', mode: FileMode.append);
      await refreshed.future.timeout(const Duration(seconds: 3));
      monitor.reset();
      file.writeAsStringSync('{}', mode: FileMode.append);
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(scans, 1);
    },
  );

  test('Claude and agy invoke only an idle exact session and verify events', () async {
    final dir = Directory.systemTemp.createTempSync('native_cli_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/$_session.jsonl')..writeAsStringSync('{}');
    final calls = <List<String>>[];
    var active = true;
    final client = NativeCompaction(
      integrator: AiClientIntegrator(
        homeDirectoryOverride: dir,
        inspectBinary: (c) async => (
          installed: true,
          version: 'mock',
          path: File('${dir.path}/${c.id}.exe').path,
        ),
      ),
      command: (path, args) async {
        calls.add(args);
        if (args.first == 'agents') {
          return active ? '[{"sessionId":"$_session"}]' : '[]';
        }
        if (args.first == 'conversations') {
          return '$_session  11.2 MB  2026-11-20 14:30  idle  Synthetic';
        }
        return '{"type":"system","subtype":"compact_boundary","session_id":"$_session"}';
      },
    );
    AiLocalSessionEntry cli(String name) => entry(_session, {
      'client': name,
      'file_path': file.path,
      'file_bytes': file.lengthSync(),
    });
    final claude = cli('claude-code');
    expect(
      await client.compact(claude, current: () => true),
      CompactState.busy,
    );
    expect(calls, [
      ['agents', '--json'],
    ]);
    active = false;
    expect(
      await client.compact(claude, current: () => true),
      CompactState.completed,
    );
    expect(calls.last.take(4), ['--resume', _session, '-p', '/compact']);
    expect(
      await client.compact(cli('agy'), current: () => true),
      CompactState.pending,
    );
    expect(calls.last, ['-r', _session, '-p', '/compact']);
    expect(NativeCompaction.supports(cli('cursor')), isFalse);
    expect(NativeCompaction.supports(entry('--resume')), isFalse);
    expect(
      NativeCompaction.supports(
        AiLocalSessionEntry.fromJson({
          'client': 'codex',
          'session_id': _session,
        }),
      ),
      isFalse,
    );
    file.writeAsStringSync('changed');
    expect(
      await client.compact(claude, current: () => true),
      CompactState.mismatch,
    );
    expect(calls.length, 5);
  });

  test('Auto-detect accepts only explicit local Codex listeners', () async {
    final home = Directory.systemTemp.createTempSync('listeners_');
    addTearDown(() => home.deleteSync(recursive: true));
    final discovery = AgentEndpoints(
      AiClientIntegrator(homeDirectoryOverride: home),
      (_, _) async => fail('no process lookup in tests'),
      codexListeners: () async => [
        for (final line in [
          'codex app-server --listen stdio://',
          'codex exec --listen ws://127.0.0.1:1000',
          'codex app-server --listen ws://example.invalid:5000',
          'codex app-server --listen ws://localhost:5000/unexpected',
          'codex app-server --listen ws://0.0.0.0:5000',
          'codex app-server --listen ws://localhost:0',
          'codex app-server --listen ws://127.0.0.1:70000',
          'codex app-server --listen ws://localhost:4411',
          '"/opt/bin/codex" app-server --listen=ws://127.0.0.1:4411',
          r'"C:\Program Files\app\codex.exe" app-server --listen "ws://127.0.0.1:4412"',
        ])
          ...AgentEndpoints.parseListeners(line),
      ],
    );
    expect(
      await discovery
          .candidates(AiCliClient.codex, 0)
          .map((e) => e.port)
          .toList(),
      [4411, 4412],
    );
    expect(
      (await discovery.candidates(AiCliClient.codex, 4413).single).port,
      4413,
    );
    expect(MonitorOptions.fromJson({'codexPort': 4413}).codexPort, 4413);
  });

  test('OpenCode re-discovers a moved service but never overrides a pinned port', () async {
    final home = Directory.systemTemp.createTempSync('oc_');
    addTearDown(() => home.deleteSync(recursive: true));
    final e = entry('ses_local', {'client': 'opencode'});
    final servers = <HttpServer>[];
    var requiresAuth = false;
    for (final n in [10, 20]) {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      servers.add(server);
      addTearDown(() => server.close(force: true));
      server.listen((r) async {
        if (!requiresAuth && r.uri.path.endsWith('/usage')) {
          r.response.write(
            jsonEncode({
              'data': {
                'sessionID': e.sessionId,
                'window': {'limit': 100, 'measured': n},
                'compactionCount': 0,
              },
            }),
          );
        } else {
          r.response.statusCode = 401;
        }
        await r.response.close();
      });
    }
    var calls = 0;
    final ports = servers.map((s) => s.port).toList();
    final integrator = AiClientIntegrator(
      homeDirectoryOverride: home,
      inspectBinary: (c) async =>
          (installed: true, version: '2', path: '${home.path}/opencode'),
    );
    Future<String> status(String binary, List<String> args) async {
      expect(args, ['service', 'status']);
      calls++;
      return 'http://example.invalid:443\nhttp://localhost:${ports[calls - 1]}\n';
    }

    final client = NativeCompaction(integrator: integrator, command: status);
    expect((await client.window(e))?.used, 10);
    expect((await client.window(e))?.used, 10);
    expect(calls, 1);
    await servers.first.close(force: true);
    expect((await client.window(e))?.used, 20);
    requiresAuth = true;
    expect(await client.window(e), isNull);
    expect(await client.window(e), isNull);
    expect(calls, 2);
    final pinned = NativeCompaction(
      integrator: integrator,
      openCodePort: ports.last,
      command: status,
    );
    expect(
      await pinned.compact(e, current: () => true),
      CompactState.authorizationRequired,
    );
    expect(calls, 2);
  });

  test(
    'OpenCode validates usage, inbox and identity before submitting',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final e = entry('ses_local', {'client': 'opencode'});
      var busy = true, measured = 92, posts = 0;
      server.listen((req) async {
        final Object data;
        switch (req.uri.path) {
          case '/api/experimental/session/ses_local/context/usage':
            data = {
              'sessionID': 'ses_local',
              'window': {'limit': 100, 'measured': measured},
              'compactionCount': 0,
            };
          case '/api/session/ses_local/inbox':
            data = busy ? ['pending'] : [];
          case '/api/session/ses_local':
            data = {
              'id': 'ses_local',
              'time': {'updated': e.updatedAtMs, 'busy': 1, 'idle': 2},
            };
          case '/api/session/ses_local/compact':
            expect(req.method, 'POST');
            expect(await utf8.decoder.bind(req).join(), '{}');
            posts++;
            data = {'type': 'compaction', 'sessionID': 'ses_local'};
          default:
            fail('unexpected path');
        }
        req.response.write(jsonEncode({'data': data}));
        await req.response.close();
      });
      final client = NativeCompaction(
        integrator: AiClientIntegrator(
          inspectBinary: (c) async => (
            installed: true,
            version: 'mock',
            path: File('fake-opencode').absolute.path,
          ),
        ),
        command: (binary, args) async => 'http://127.0.0.1:${server.port}',
      );
      Future<CompactState> request() =>
          client.compact(e, current: () => true, minimumPercent: 90);
      expect(await request(), CompactState.busy);
      busy = false;
      measured = 40;
      expect(await request(), CompactState.mismatch);
      measured = 92;
      expect(await request(), CompactState.pending);
      expect(posts, 1);
    },
  );

  test(
    'Codex requires an idle owned thread and matching compaction completion',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final e = entry(_session, {
        'file_path': File('example.jsonl').absolute.path,
      });
      var status = 'active', submitted = 0, loseReply = false;
      server.listen((request) async {
        final ws = await WebSocketTransformer.upgrade(request);
        ws.listen(
          (raw) {
            final msg = jsonDecode(raw as String) as Map;
            final method = msg['method'];
            if (method == 'initialized') return;
            final result = <String, Object>{};
            if (method == 'thread/read' || method == 'thread/resume') {
              result['thread'] = {
                'id': _session,
                'path': e.filePath,
                'status': {'type': status},
              };
            } else if (method == 'thread/compact/start') {
              expect(msg['params'], {'threadId': _session});
              submitted++;
              if (loseReply) {
                ws.close();
                return;
              }
              ws.add(
                jsonEncode({
                  'method': 'item/completed',
                  'params': {
                    'threadId': _session,
                    'turnId': 'turn',
                    'item': {'type': 'contextCompaction'},
                  },
                }),
              );
            }
            ws.add(jsonEncode({'id': msg['id'], 'result': result}));
            if (method == 'thread/compact/start') {
              for (final id in ['other', _session]) {
                ws.add(
                  jsonEncode({
                    'method': 'turn/completed',
                    'params': {
                      'threadId': id,
                      'turn': {
                        'id': 'turn',
                        'status': id == _session ? 'completed' : 'failed',
                      },
                    },
                  }),
                );
              }
            }
          },
          onDone: () {
            ws.close();
          },
        );
      });
      // macOS per-user temporary paths can exceed the socket path limit.
      final home = (Platform.isMacOS ? Directory('/tmp') : Directory.systemTemp)
          .createTempSync('cx');
      addTearDown(() => home.deleteSync(recursive: true));
      final wrong = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => wrong.close(force: true));
      var checked = 0;
      wrong.listen((r) async {
        final ws = await WebSocketTransformer.upgrade(r);
        ws.listen(
          (raw) {
            final msg = jsonDecode(raw as String) as Map;
            if (msg['method'] == 'initialized') return;
            expect(msg['method'], anyOf('initialize', 'thread/read'));
            if (msg['method'] == 'thread/read') checked++;
            ws.add(
              jsonEncode({
                'id': msg['id'],
                'result': {
                  'thread': {
                    'id': _session,
                    'path': 'wrong.jsonl',
                    'status': {'type': 'idle'},
                  },
                },
              }),
            );
          },
          onDone: () {
            ws.close();
          },
        );
      });
      final client = NativeCompaction(
        integrator: AiClientIntegrator(homeDirectoryOverride: home),
        codexListeners: () async => [
          'ws://127.0.0.1:${wrong.port}',
          'ws://127.0.0.1:${server.port}',
        ],
      );
      expect(await client.compact(e, current: () => true), CompactState.busy);
      expect(checked, 1);
      status = 'notLoaded';
      final pinned = NativeCompaction(
        integrator: const AiClientIntegrator(),
        codexPort: server.port,
      );
      expect(
        await pinned.compact(e, current: () => true),
        CompactState.unavailable,
      );
      status = 'idle';
      expect(
        await client.compact(e, current: () => true),
        CompactState.completed,
      );
      expect(submitted, 1);
      expect(checked, 1);
      loseReply = true;
      expect(await client.compact(e, current: () => true), CompactState.failed);
      expect(submitted, 2);
      expect(checked, 1, reason: 'Never rediscover after submitting a command');
      final socket = File(
        '${home.path}/.codex/app-server-control/app-server-control.sock',
      );
      socket.parent.createSync(recursive: true);
      final address = InternetAddress(
        socket.absolute.path,
        type: InternetAddressType.unix,
      );
      final local = await HttpServer.bind(address, 0);
      addTearDown(() => local.close(force: true));
      local.listen((request) async {
        final ws = await WebSocketTransformer.upgrade(request);
        ws.listen(
          (raw) {
            final msg = jsonDecode(raw as String) as Map;
            if (msg['method'] == 'initialized') return;
            ws.add(
              jsonEncode({
                'id': msg['id'],
                'result': {
                  'thread': {
                    'id': _session,
                    'path': e.filePath,
                    'status': {'type': 'active'},
                  },
                },
              }),
            );
          },
          onDone: () {
            ws.close();
          },
        );
      });
      final viaSocket = NativeCompaction(
        integrator: AiClientIntegrator(homeDirectoryOverride: home),
      );
      final path = await AgentEndpoints(
        viaSocket.integrator,
        viaSocket.command,
      ).candidates(AiCliClient.codex, 0).first;
      expect(path, socket.absolute.uri);
      expect(
        await viaSocket.compact(e, current: () => true),
        CompactState.busy,
      );
    },
  );

  test('reviewed prices revalue slices without changing the cached report', () {
    final original = entry('price', {
      'usage': [
        {'model': 'a', 'input_tokens': 1000000, 'cache_read_tokens': 250000},
        {'model': 'b', 'output_tokens': 500000},
      ],
    });
    final next = original.priced({
      'a': (input: 2.0, output: null, read: 0.4, write: null),
      'b': (input: null, output: 4.0, read: null, write: null),
    });
    expect(original.costKnown, isFalse);
    expect(next.estimatedCostUsd, closeTo(4.1, 0.000001));
    final summary = summarizeLocalSessions([next], days: 0);
    expect(summary.estimatedCostUsd, closeTo(4.1, 0.000001));
    expect(summary.byModel, hasLength(2));
    expect(original.priced({'a': null}), same(original));
    expect(
      original.priced({
        'a': (input: 0.0, output: 0.0, read: null, write: null),
      }),
      same(original),
    );
  });

  test(
    'A measured zero cache rate is different from missing cache metrics',
    () {
      const stats = {
        'input_tokens': 90000,
        'recent_inputs': [30000, 30000, 30000],
      };
      final unknown = entry('unknown', stats);
      final zero = entry('zero', {...stats, 'cache_reported': true});
      final results = LocalInsights.analyze(
        [unknown, zero],
        const LocalPreferences(),
        now: clock,
      );
      expect(results.pending.single.item, same(zero));
      expect(results.pending.single.signals, [LocalSignal.cache]);
    },
  );

  test(
    'Same project names and branch labels drill into only their own records',
    () {
      final first = entry('first', {
        'input_tokens': 15,
        'project_path': '/one/sample',
      });
      final second = entry('second', {
        'input_tokens': 10,
        'project_path': '/two/sample',
      });
      final summary = summarizeLocalSessions([first, second], now: clock);
      expect(summary.activeBranches, 2);
      expect(summary.activeProjects, 2);
      expect(summary.byBranch.first.members.single, same(first));
      expect(summary.byProject.last.members.single, same(second));
    },
  );

  test('future and invalid usage times do not inflate recent daily totals', () {
    final records = [
      entry('today', {'input_tokens': 6}),
      entry('tomorrow', {'input_tokens': 7, 'updated_at_ms': ago(-1)}),
      entry('invalid', {'input_tokens': 8, 'updated_at_ms': 9000000000000000}),
    ];
    expect(records.last.updatedAtMs, 0);
    final recent = summarizeLocalSessions(records, days: 1, now: clock);
    expect(recent.totalTokens, 6);
    expect(recent.undatedTokens, 8);
    expect(recent.days.single.totalTokens, 6);
    expect(
      summarizeLocalSessions(records, days: 0, now: clock).totalTokens,
      21,
    );
  });

  test('untitled and future sessions cannot label older work as duplicate', () {
    final records = [
      entry('older', {'turns': 1, 'title': '', 'updated_at_ms': ago(50)}),
      entry('newer', {'turns': 1, 'title': ''}),
      entry('old', {'turns': 1, 'updated_at_ms': ago(50)}),
      entry('future', {'turns': 1, 'updated_at_ms': ago(-1)}),
    ];
    final report = LocalInsights.analyze(
      records,
      const LocalPreferences(),
      now: clock,
    );
    for (final record in records) {
      expect(
        report.findings[record.identity]!.signals,
        isNot(contains(LocalSignal.duplicate)),
      );
    }
  });

  test('Day and model slices count a session once, exclude undated multi-day totals', () {
    final items = [
      entry('a', {
        'started_at_ms': ago(9),
        'input_tokens': 310,
        'usage': [
          {'at_ms': ago(8), 'model': 'older', 'input_tokens': 100},
          {'at_ms': ago(1), 'model': 'alpha', 'input_tokens': 50},
          {
            'at_ms': ago(0),
            'model': 'alpha',
            'input_tokens': 100,
            'estimated_cost_usd': .2,
            'cost_known': true,
          },
          {
            'at_ms': ago(0),
            'model': 'beta',
            'input_tokens': 60,
            'estimated_cost_usd': .1,
            'cost_known': true,
          },
        ],
      }),
      entry('b', {
        'started_at_ms': ago(9),
        'model': 'unknown',
        'input_tokens': 1000,
      }),
    ];
    final summary = summarizeLocalSessions(items, days: 7, now: clock);
    expect(summary.sessions, 1);
    expect(summary.pricedSessions, 1);
    expect(summary.estimatedCostUsd, closeTo(.3, .0001));
    expect(summary.byProject.single.sessions, 1);
    expect(summary.byClient.single.sessions, 1);
    expect(summary.byBranch.single.sessions, 1);
    expect(summary.byModel.first.totalTokens, 150);
    expect(summary.byModel.first.sessions, 1);
    expect(summary.byDate.first.sessions, 1);
    expect(summary.byDate.first.totalTokens, 160);
    expect(summary.totalTokens, 210);
    expect(summary.undatedTokens, 1000);
    expect(
      summarizeLocalSessions(items, days: 0, now: clock).totalTokens,
      1310,
    );
    expect(summarizeLocalSessions(items, days: 1, now: clock).totalTokens, 160);
    expect(filterLocalSessions(items, 'older').single.sessionId, 'a');
    expect(filterLocalSessions(items, '2026-11-09').single.sessionId, 'a');
  });

  test('OpenCode keeps unmatched totals out of daily and model usage', () {
    final item = entry('oc', {
      'client': 'opencode',
      'model': 'last',
      'shared_store': true,
      'started_at_ms': ago(0),
      'usage': [
        {'at_ms': 0, 'input_tokens': 9},
        {'at_ms': ago(0), 'model': 'first', 'input_tokens': 2},
        {
          'at_ms': ago(0),
          'model': 'last',
          'output_tokens': 8,
          'reasoning_tokens': 5,
        },
      ],
    });
    final all = summarizeLocalSessions([item], days: 0, now: clock);
    expect(all.totalTokens, 19);
    expect(all.undatedTokens, 9);
    expect(all.byModel.first.totalTokens, 8);
    expect(all.byDate.single.totalTokens, 10);
    final today = summarizeLocalSessions([item], days: 1, now: clock);
    expect(today.totalTokens, 10);
    expect(today.reasoningTokens, 5);
  });

  test('Advice uses a measured context, not a cumulative count, and excludes ambiguous cleanup', () {
    final records = [
      entry('huge', {'input_tokens': 3000000, 'context_window': 128000}),
      entry('now', {
        'context_window': 100000,
        'last_input': 83000,
        'recent_inputs': [21000, 30000, 83000],
        'input_tokens': 150000,
        'cache_read_tokens': 200,
        'repeated_tools': 4,
        'turns': 1,
      }),
      entry('idle', {
        'updated_at_ms': ago(40),
        'turns': 1,
        'file_bytes': 12 << 20,
      }),
      entry('empty', {'updated_at_ms': ago(30), 'metadata_only': true}),
      entry('incomplete', {
        'updated_at_ms': ago(60),
        'metadata_only': true,
        'partial': true,
      }),
      entry('db1', {
        'updated_at_ms': ago(60),
        'file_path': 'db',
        'shared_store': true,
        'file_bytes': 50 << 20,
      }),
      entry('db2', {
        'updated_at_ms': ago(60),
        'file_path': 'db',
        'shared_store': true,
        'file_bytes': 50 << 20,
      }),
    ];
    final a = LocalInsights.analyze(
      records,
      const LocalPreferences(),
      now: clock,
    );
    List<LocalSignal> signals(int i) =>
        a.findings[records[i].identity]!.signals;
    expect(signals(0), isEmpty);
    expect(signals(1), [
      LocalSignal.context,
      LocalSignal.growth,
      LocalSignal.largeInput,
      LocalSignal.tools,
      LocalSignal.cache,
    ]);
    expect(signals(2), [
      LocalSignal.duplicate,
      LocalSignal.largeFile,
      LocalSignal.idle,
    ]);
    expect(signals(3), [LocalSignal.empty, LocalSignal.idle]);
    expect(signals(4), isEmpty);
    expect(signals(5), [LocalSignal.idle]);
    expect(a.bytes, (62 << 20) + 4 * 128);
    expect(a.partial, 1);
    expect(a.pending.first.item.sessionId, 'now');
    final changed = LocalInsights.analyze(
      records,
      const LocalPreferences(
        policy: LocalPolicy(contextPercent: 90, idleDays: 90),
      ),
      now: clock,
    );
    expect(
      changed.pending.single.signals,
      isNot(contains(LocalSignal.context)),
    );
  });

  test('Archive, snooze, restore and reactivation preserve raw files and do not persist titles', () async {
    final home = Directory.systemTemp.createTempSync('ack-local-prefs-');
    addTearDown(() => home.deleteSync(recursive: true));
    final pref = File('${home.path}/prefs.json');
    final item = entry('private-id', {'updated_at_ms': ago(45)});
    const start = LocalPreferences(policy: LocalPolicy(idleDays: 14));
    final archived = start.mark(item, LocalView.archived, clock);
    await archived.write(pref);
    final saved = LocalPreferences.read(pref);
    expect(saved.policy.idleDays, 14);
    final text = pref.readAsStringSync();
    expect(text, isNot(contains(item.title)));
    expect(text, isNot(contains(item.sessionId)));
    expect(text, isNot(contains(item.filePath)));
    LocalView view(AiLocalSessionEntry e, LocalPreferences p, [int days = 0]) =>
        LocalInsights.analyze(
          [e],
          p,
          now: clock.add(Duration(days: days)),
        ).findings.values.single.view;
    expect(view(item, saved), LocalView.archived);
    expect(view(entry('private-id'), saved), LocalView.all);
    expect(
      view(item, saved.mark(item, LocalView.all, clock)),
      LocalView.attention,
    );
    final snoozed = saved.mark(item, LocalView.snoozed, clock);
    expect(view(item, snoozed), LocalView.snoozed);
    expect(view(item, snoozed, 8), LocalView.attention);
  });

  test('Each packaged panel resolves its paired executable only', () {
    expect(
      localAgentProgram(
        r'C:\Fixture\Panel\1.2.3\ackwrap_desktop.exe',
        'windows',
      ),
      r'C:\Fixture\ackwrap.exe',
    );
    expect(localAgentProgram(r'C:\dev\test.exe', 'windows'), isNull);
    expect(
      localAgentProgram('/usr/lib/ackwrap/panel/ackwrap_desktop', 'linux'),
      '/usr/bin/ackwrap',
    );
    expect(
      localAgentProgram(
        '/Applications/Ackwrap.app/Contents/MacOS/Ackwrap',
        'macos',
      ),
      '/Library/Ackwrap/ackwrap',
    );
    expect(localAgentProgram('/tmp/ackwrap_desktop', 'linux'), isNull);
  });
}
