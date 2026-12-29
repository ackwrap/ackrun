import 'dart:convert';
import 'dart:io';

import 'package:ackwrap_desktop/ai_workbench/ai_local_model_services.dart';
import 'package:ackwrap_desktop/ai_workbench/ai_local_sessions.dart';
import 'package:ackwrap_desktop/ai_workbench/ai_model_metadata.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Grok Build joins chunks and excludes copied fork history', () {
    final home = Directory.systemTemp.createTempSync('grok_index_');
    addTearDown(() => home.deleteSync(recursive: true));
    final file = File('${home.path}/.grok/sessions/%2Fdemo/fork/updates.jsonl');
    file.parent.createSync(recursive: true);
    File('${file.parent.path}/summary.json').writeAsStringSync(jsonEncode({
      'info': {'id': 'fork', 'cwd': '/demo'},
      'parent_session_id': 'original',
      'created_at': '2026-01-01T00:00:00.500Z',
      'current_model_id': 'grok',
    }));
    String event(int time, String kind, Map fields) => jsonEncode({
      'timestamp': time,
      'params': {'update': {'sessionUpdate': kind, ...fields}},
    });
    file.writeAsStringSync([
      event(1767225599, 'turn_completed', {'usage': {'inputTokens': 99000}}),
      for (final part in ['整理', '测试记录'])
        event(1767225600, 'user_message_chunk', {'content': {'type': 'text', 'text': part}}),
      event(1767225601, 'agent_message_chunk', {'content': {'type': 'text', 'text': '完成'}}),
      event(1767225601, 'usage_update', {'size': 10000, 'used': 8260}),
      event(1767225602, 'turn_completed', {'usage': {
        'inputTokens': 50000,
        'modelUsage': {
          'grok': {'inputTokens': 20000, 'cachedReadTokens': 4000, 'cacheCreationTokens': 1000},
          'mini': {'outputTokens': 500},
        },
      }}),
    ].join('\n'));
    final s = scanLocalNativeSessions(homeDirectoryOverride: home, query: 'Grok Build').single;
    expect(s.title, '整理测试记录');
    expect(s.turns, 1);
    expect(s.inputTokens, 15000);
    expect(s.totalTokens, 20500);
    expect(s.contextPercent, 83);
    final summary = summarizeLocalSessions([s], days: 0);
    expect(summary.turns, 1);
    expect(summary.activeProjects, 1);
    expect(s.priced({
      'grok': (input: 2, output: null, read: 1, write: 3),
      'mini': (input: null, output: 4, read: null, write: null),
    }).estimatedCostUsd, closeTo(.039, .00001));
    expect(loadLocalSessionPreview(s).map((m) => m.text), ['整理测试记录', '完成']);
  });

  test('Claude fallback keeps lifetime usage but clears compacted context', () {
    final home = Directory.systemTemp.createTempSync('claude_boundary_');
    addTearDown(() => home.deleteSync(recursive: true));
    final file = File('${home.path}/.claude/projects/demo/main.jsonl');
    file.parent.createSync(recursive: true);
    file.writeAsStringSync('''
{"type":"user","sessionId":"main","message":{"content":"first"}}
{"type":"assistant","message":{"id":"m1","model":"test","usage":{"input_tokens":8000,"cache_read_input_tokens":80000}}}
{"type":"system","subtype":"compact_boundary"}
''');
    AiLocalSessionEntry read() =>
        scanLocalNativeSessions(homeDirectoryOverride: home).single;
    final before = read();
    expect(before.compactions, 1);
    expect(before.lastInput, 0);
    expect(before.recentInputs, isEmpty);
    expect(before.peakInput, 88000);
    expect(before.cacheReadTokens, 80000);
    file.writeAsStringSync(
      '{"type":"assistant","message":{"id":"m2","model":"test","usage":{"input_tokens":5,"cache_creation_input_tokens":40}}}\n',
      mode: FileMode.append,
    );
    expect(read().recentInputs, [45]);
    expect(read().inputTokens, 8005);
  });

  test('Claude parent, fork and Cursor transcripts stay distinct', () {
    final home = Directory.systemTemp.createTempSync('local_sources_');
    addTearDown(() => home.deleteSync(recursive: true));
    void write(String path, String log) {
      final file = File('${home.path}/$path');
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(log);
    }

    write('.claude/projects/demo/main.jsonl', '''
{"type":"user","sessionId":"main","message":{"content":"first"}}
{"type":"ai-title","aiTitle":"Generated title"}
{"type":"assistant","message":{"id":"one","usage":{"input_tokens":50}}}
''');
    write('.claude/projects/demo/main/subagents/agent-a.jsonl', '''
{"type":"fork-context-ref"}
{"type":"assistant","sessionId":"main","message":{"id":"one","usage":{"input_tokens":50}}}
{"type":"user","isCompactSummary":true,"message":{"content":"ignore"}}
{"type":"user","message":{"content":"subtask"}}
{"type":"assistant","message":{"id":"two","usage":{"input_tokens":7}}}
{"type":"custom-title","customTitle":"Custom title"}
{"type":"ai-title","aiTitle":"Other title"}
''');
    const base = '.cursor/projects/demo/agent-transcripts';
    write('$base/c1/c1.jsonl', '''
{"role":"user","message":{"content":[{"type":"text","text":"<rules>private</rules><user_query>Fix search</user_query>"}]}}
{"role":"assistant","message":{"content":"Done","tokenCount":999}}
''');
    write('$base/c2.jsonl', '''
{"role":"user","content":"Other question"}
{"role":"assistant","message":{"content":"Done","model":"test","usage":{"input_tokens":4,"output_tokens":6}}}
''');
    write(
      '.cursor/projects/demo/ignore.jsonl',
      '{"role":"user","content":"ignore"}',
    );
    final items = scanLocalNativeSessions(homeDirectoryOverride: home);
    expect(items, hasLength(4));
    final byId = {for (final item in items) item.sessionId: item};
    expect(byId['main']!.title, 'Generated title');
    expect(byId['main/agent-a']!.title, 'Custom title');
    expect(byId['main/agent-a']!.turns, 1);
    final cursor = byId['c1']!;
    expect(cursor.title, 'Fix search');
    expect(cursor.projectName, 'demo');
    expect(cursor.costKnown, isFalse);
    expect(cursor.totalTokens, 0);
    expect(loadLocalSessionPreview(cursor).map((e) => e.text), [
      'Fix search',
      'Done',
    ]);
    expect(filterLocalSessions(items, 'cursor'), hasLength(2));
    expect(filterLocalSessions(items, 'Claude Code'), hasLength(2));
    expect(summarizeLocalSessions(items, days: 0).totalTokens, 67);
  });

  test('Codex renames, context wrappers, large records and missing titles', () {
    final home = Directory.systemTemp.createTempSync('title_index_');
    addTearDown(() => home.deleteSync(recursive: true));
    final dir = Directory('${home.path}/.codex/sessions')
      ..createSync(recursive: true);
    const id = '00000000-abcd-1234-5678-0123456789ab';
    File('${home.path}/.codex/session_index.jsonl').writeAsStringSync(
      [
        jsonEncode({'id': id, 'thread_name': 'old'}),
        jsonEncode({'id': id, 'thread_name': '设置页面排版'}),
        '{"id":',
      ].join('\n'),
    );
    void write(String name, List<Object> rows) {
      File('${dir.path}/rollout-2026-11-14T15-35-34-$name.jsonl')
          .writeAsStringSync(
            [
              {
                'type': 'session_meta',
                'payload': {'id': name, 'cwd': '/example/demo'},
              },
              ...rows,
            ].map(jsonEncode).join('\n'),
          );
    }

    write(id, [
      {
        'type': 'event_msg',
        'payload': {'type': 'user_message', 'message': 'ignore'},
      },
    ]);
    write('two', [
      {
        'role': 'user',
        'content': '<environment_context>not a title</environment_context>',
      },
      {
        'role': 'user',
        'content': '# AGENTS.md instructions for demo\n<INSTRUCTIONS>not a title</INSTRUCTIONS>',
      },
      {'role': 'developer', 'content': 'x' * 76000},
      {
        'type': 'event_msg',
        'payload': {
          'type': 'user_message',
          'message':
              '# Files mentioned by the user:\nabc.png\n## My request:\n修复标题显示',
        },
      },
    ]);
    write('three', [
      {'role': 'user', 'content': id},
    ]);
    final sessions = scanLocalNativeSessions(
      homeDirectoryOverride: home,
      untitled: '未命名会话',
    );
    expect(
      sessions.map((e) => e.title),
      unorderedEquals(['设置页面排版', '修复标题显示', '未命名会话']),
    );
    expect(filterLocalSessions(sessions, '排版').single.sessionId, id);
    expect(filterLocalSessions(sessions, 'environment_context'), isEmpty);
  });

  test('Phase 17: opt-in local native session indexer scans Codex, Claude, and OpenCode with keyword filter', () {
    final home = Directory.systemTemp.createTempSync('ackwrap_p17_sess_');
    addTearDown(() => home.deleteSync(recursive: true));
    final sep = Platform.pathSeparator;

    // 1. Codex session JSONL
    final codexFile = File(
      '${home.path}$sep.codex${sep}sessions${sep}2026${sep}12${sep}rollout-codex-1.jsonl',
    );
    codexFile.parent.createSync(recursive: true);
    codexFile.writeAsStringSync([
      jsonEncode({
        'type': 'session_meta',
        'payload': {
          'id': '11111111-2222-3333-4444-555555555555',
          'cwd': '/workspace/ackrun',
        },
      }),
      jsonEncode({
        'type': 'session_meta',
        'payload': {'id': 'copied-parent', 'cwd': '/workspace/parent'},
      }),
      jsonEncode({
        'type': 'response_item',
        'payload': {
          'role': 'user',
          'content': [
            {'type': 'input_text', 'text': 'Refactor AWS SigV4 signer in Go'},
          ],
        },
      }),
    ].join('\n'));

    // 2. Claude Code session JSONL
    final claudeFile = File(
      '${home.path}$sep.claude${sep}projects${sep}ackrun${sep}aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee.jsonl',
    );
    claudeFile.parent.createSync(recursive: true);
    claudeFile.writeAsStringSync(
      jsonEncode({
        'type': 'user',
        'cwd': 'H:\\tools\\ackrun',
        'sessionId': 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee',
        'message': {'role': 'user', 'content': 'Add JSONC lossless patcher'},
      }),
    );

    // 3. Modern Antigravity CLI transcript JSONL
    final agyFile = File(
      '${home.path}$sep.gemini${sep}antigravity-cli${sep}brain${sep}agy-abc12345$sep.system_generated${sep}logs${sep}transcript.jsonl',
    );
    agyFile.parent.createSync(recursive: true);
    agyFile.writeAsStringSync(
      jsonEncode({
        'role': 'user',
        'cwd': '/home/dev/frontend',
        'text': 'Optimize Flutter workbench layout',
      }),
    );
    File('${agyFile.parent.path}${sep}transcript_full.jsonl').writeAsStringSync([
      jsonEncode({
        'type': 'USER_INPUT',
        'source': 'USER_EXPLICIT',
        'step_index': 0,
        'content': '<USER_REQUEST>Check logs</USER_REQUEST><EXTRA>hidden</EXTRA>',
      }),
      for (final count in [10, 12])
        jsonEncode({
          'type': 'PLANNER_RESPONSE',
          'source': 'MODEL',
          'step_index': 1,
          'input_tokens': count,
          'cache_read_tokens': 20,
          'output_tokens': 4,
          'model': 'test-model',
          'tool_calls': [{'name': 'read'}],
          'content': 'Done',
        }),
    ].join('\n'));

    final all = scanLocalNativeSessions(homeDirectoryOverride: home);
    expect(all.length, 3);
    expect(all.map((e) => e.client).toSet(), {'codex', 'claude-code', 'agy'});
    final agy = all.firstWhere((e) => e.client == 'agy');
    expect(agy.title, 'Check logs');
    expect(agy.model, 'test-model');
    expect(agy.totalTokens, 36);
    expect(agy.toolCalls, 1);
    expect(agy.turns, 1);
    expect(agy.previewMessages.last.text, 'Done');

    final sigv4 = scanLocalNativeSessions(
      homeDirectoryOverride: home,
      query: 'SigV4',
    );
    expect(sigv4.length, 1);
    expect(sigv4.single.client, 'codex');
    expect(sigv4.single.projectName, 'ackrun');

    final jsonc = scanLocalNativeSessions(
      homeDirectoryOverride: home,
      query: 'JSONC',
    );
    expect(jsonc.length, 1);
    expect(jsonc.single.client, 'claude-code');
  });

  test('Local agent sessions extract git branch, tokens, cost, preview and summary', () {
    final home = Directory.systemTemp.createTempSync('local_usage_');
    addTearDown(() => home.deleteSync(recursive: true));

    // Create a fake git repository so fallback .git/HEAD detection works.
    final repoDir = Directory('${home.path}/repos/ackrun')
      ..createSync(recursive: true);
    final gitHead = File('${repoDir.path}/.git/HEAD');
    gitHead.parent.createSync(recursive: true);
    gitHead.writeAsStringSync('ref: refs/heads/feat/local-usage\n');

    final nowMs = DateTime.now().millisecondsSinceEpoch;

    // 1. Codex session with cumulative total_token_usage + git branch + tool calls
    final codexFile = File(
      '${home.path}/.codex/sessions/2026/05/01/rollout-codex-usage.jsonl',
    );
    codexFile.parent.createSync(recursive: true);
    codexFile.writeAsStringSync(
      [
        jsonEncode({
          'type': 'session_meta',
          'payload': {
            'id': 'codex-u1',
            'cwd': repoDir.path,
            'git': {'branch': 'devel'},
          },
        }),
        jsonEncode({
          'type': 'turn_context',
          'payload': {'model': 'gpt-5'},
        }),
        jsonEncode({
          'type': 'event_msg',
          'payload': {
            'type': 'user_message',
            'message': 'Analyze local branch token usage',
          },
        }),
        jsonEncode({
          'type': 'response_item',
          'payload': {'type': 'function_call', 'name': 'read_file'},
        }),
        jsonEncode({
          'type': 'event_msg',
          'payload': {
            'type': 'agent_message',
            'message': 'Implemented local parser with branch aggregation.',
          },
        }),
        jsonEncode({
          'type': 'event_msg',
          'payload': {
            'type': 'token_count',
            'info': {
              'total_token_usage': {
                'input_tokens': 10000,
                'cached_input_tokens': 4000,
                'output_tokens': 1000,
                'reasoning_output_tokens': 300,
              },
            },
          },
        }),
        // Second cumulative update should replace, not double-count.
        jsonEncode({
          'type': 'event_msg',
          'payload': {
            'type': 'token_count',
            'info': {
              'total_token_usage': {
                'input_tokens': 20000,
                'cached_input_tokens': 8000,
                'output_tokens': 2500,
                'reasoning_output_tokens': 600,
              },
            },
          },
        }),
      ].join('\n'),
    );

    // 2. Claude Code session with duplicate streaming message.id usage & gitBranch
    final claudeFile = File('${home.path}/.claude/projects/demo/claude-u1.jsonl');
    claudeFile.parent.createSync(recursive: true);
    claudeFile.writeAsStringSync(
      [
        jsonEncode({
          'sessionId': 'claude-u1',
          'cwd': repoDir.path,
          'gitBranch': 'feat/auto-models',
          'type': 'user',
          'message': {
            'role': 'user',
            'content': 'Auto fetch provider models without manual typing',
          },
        }),
        jsonEncode({
          'sessionId': 'claude-u1',
          'type': 'assistant',
          'message': {
            'id': 'msg_1',
            'model': 'claude-sonnet-4-5',
            'content': [
              {'type': 'tool_use', 'name': 'Edit'},
              {'type': 'text', 'text': 'Draft response'},
            ],
            'usage': {
              'input_tokens': 1000,
              'output_tokens': 200,
              'cache_read_input_tokens': 5000,
              'cache_creation_input_tokens': 500,
            },
          },
        }),
        // Final chunk for same msg_1 replaces previous usage snapshot.
        jsonEncode({
          'sessionId': 'claude-u1',
          'type': 'assistant',
          'message': {
            'id': 'msg_1',
            'model': 'claude-sonnet-4-5',
            'content': [
              {'type': 'text', 'text': 'Added one-click auto fetch in provider dialog.'},
            ],
            'usage': {
              'input_tokens': 1000,
              'output_tokens': 600,
              'cache_read_input_tokens': 5000,
              'cache_creation_input_tokens': 500,
            },
          },
        }),
      ].join('\n'),
    );

    // 3. Modern Antigravity CLI transcript + fallback .git/HEAD branch
    final agyTranscript = File(
      '${home.path}/.gemini/antigravity-cli/brain/agy-u1/.system_generated/logs/transcript.jsonl',
    );
    agyTranscript.parent.createSync(recursive: true);
    agyTranscript.writeAsStringSync(
      [
        jsonEncode({
          'role': 'user',
          'cwd': repoDir.path,
          'text': 'Check Antigravity project branch detection',
        }),
        jsonEncode({
          'role': 'assistant',
          'text': 'Detected branch from .git/HEAD successfully.',
        }),
      ].join('\n'),
    );

    // 4. Gemini CLI session
    final gemFile = File(
      '${home.path}/.gemini/tmp/hash1/chats/session-gem1.json',
    );
    gemFile.parent.createSync(recursive: true);
    gemFile.writeAsStringSync(
      jsonEncode({
        'sessionId': 'gem-u1',
        'cwd': repoDir.path,
        'startTime': DateTime.fromMillisecondsSinceEpoch(nowMs - 30000).toIso8601String(),
        'lastUpdated': DateTime.fromMillisecondsSinceEpoch(nowMs).toIso8601String(),
        'messages': [
          {'type': 'user', 'content': 'Summarize repo architecture'},
          {
            'type': 'gemini',
            'model': 'gemini-2.5-pro',
            'content': 'Here is the layered architecture summary.',
            'tokens': {
              'input': 5000,
              'output': 1200,
              'cached': 1000,
              'thoughts': 400,
            },
          },
        ],
      }),
    );

    final sessions = scanLocalNativeSessions(homeDirectoryOverride: home);
    expect(sessions.length, 4);

    final codex = sessions.firstWhere((e) => e.sessionId == 'codex-u1');
    expect(codex.gitBranch, 'devel');
    expect(codex.model, 'gpt-5');
    // input_tokens 20000 includes 8000 cached -> 12000 uncached + 8000 cacheRead + 2500 output = 22500
    expect(codex.inputTokens, 12000);
    expect(codex.cacheReadTokens, 8000);
    expect(codex.outputTokens, 2500);
    expect(codex.reasoningTokens, 600);
    expect(codex.totalTokens, 22500);
    expect(codex.toolCalls, 1);
    expect(codex.costKnown, isTrue);
    expect(codex.estimatedCostUsd, greaterThan(0));

    final claude = sessions.firstWhere((e) => e.sessionId == 'claude-u1');
    expect(claude.gitBranch, 'feat/auto-models');
    expect(claude.outputTokens, 600); // deduped msg_1
    expect(claude.cacheReadTokens, 5000);
    expect(claude.cacheWriteTokens, 500);
    expect(claude.toolCalls, 1);

    final agy = sessions.firstWhere((e) => e.sessionId == 'agy-u1');
    expect(agy.client, 'agy');
    expect(agy.gitBranch, 'feat/local-usage'); // detected from .git/HEAD
    expect(agy.turns, 1);

    final gem = sessions.firstWhere((e) => e.client == 'gemini-cli');
    expect(gem.model, 'gemini-2.5-pro');
    expect(gem.inputTokens, 4000);
    expect(gem.cacheReadTokens, 1000);
    expect(gem.reasoningTokens, 400);

    // Backend JSON deserialization for modern OpenCode SQLite session
    final backendOc = AiLocalSessionEntry.fromJson({
      'client': 'opencode',
      'session_id': 'ses_db1',
      'title': 'Modern OpenCode SQLite session',
      'project_name': 'Browser',
      'project_path': '/home/sunny/code/Browser',
      'git_branch': 'main',
      'model': 'deepseek-flash',
      'input_tokens': 275245,
      'output_tokens': 44907,
      'cache_read_tokens': 15191680,
      'reasoning_tokens': 54472,
      'estimated_cost_usd': 0.1465,
      'cost_known': true,
      'turns': 12,
      'tool_calls': 35,
      'updated_at_ms': nowMs,
      'file_path': '/home/sunny/.local/share/opencode/opencode.db',
    });
    expect(backendOc.fromBackend, isTrue);
    expect(backendOc.model, 'deepseek-flash');
    expect(backendOc.totalTokens, 275245 + 44907 + 15191680);

    // Preview loader returns user & assistant snippets
    final preview = loadLocalSessionPreview(codex);
    expect(preview.length, 2);
    expect(preview.first.role, 'user');
    expect(preview.last.role, 'assistant');

    // Multi-dimension summary aggregates across clients, projects, branches, models
    final summary = summarizeLocalSessions([...sessions, backendOc], days: 30);
    expect(summary.sessions, 5);
    expect(summary.activeProjects, 2);
    expect(summary.activeBranches, 4);
    expect(summary.byClient.length, 5);
    expect(summary.byBranch.map((b) => b.label).toSet(), {
      'devel',
      'feat/auto-models',
      'feat/local-usage',
      'main',
    });
    expect(summary.byModel.length, 4);
    expect(summary.totalTokens, greaterThan(15000000));
    expect(summary.pricedSessions, 4);

    // Filter matches branch and model as well
    expect(filterLocalSessions(sessions, 'feat/auto-models').length, 1);
    expect(filterLocalSessions([...sessions, backendOc], 'deepseek-flash').length, 1);
  });

  test('Model metadata enriches fetched models without overwriting custom specs', () {
    final enriched = enrichModelCatalogSpecs(
      ['gpt-5', 'anthropic/claude-sonnet-4-5', 'unknown-local-model'],
      existing: [
        {'id': 'gpt-5', 'alias': 'My GPT-5', 'input_price': 9.9},
      ],
    );
    expect(enriched.length, 2);
    final gpt = enriched.firstWhere((e) => e['id'] == 'gpt-5');
    expect(gpt['alias'], 'My GPT-5');
    expect(gpt['input_price'], 9.9);
    final claude = enriched.firstWhere(
      (e) => e['id'] == 'anthropic/claude-sonnet-4-5',
    );
    expect(claude['supports_vision'], isTrue);
    expect(claude['supports_reasoning'], isTrue);
    expect(claude['context_window'], 200000);
  });

  test('Local model service discovery probes loopback Ollama and LM Studio', () async {
    final ollama = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => ollama.close(force: true));
    ollama.listen((req) {
      if (req.uri.path == '/api/tags') {
        req.response
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode({
              'models': [
                {'name': 'qwen3:14b'},
                {'name': 'deepseek-r1:8b'},
              ],
            }),
          );
      } else {
        req.response.statusCode = 404;
      }
      req.response.close();
    });

    final lms = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => lms.close(force: true));
    lms.listen((req) {
      if (req.uri.path == '/v1/models') {
        req.response
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode({
              'data': [
                {'id': 'llama-3.3-70b'},
              ],
            }),
          );
      } else {
        req.response.statusCode = 404;
      }
      req.response.close();
    });

    final found = await discoverLocalModelServices(
      ollamaPort: ollama.port,
      lmStudioPort: lms.port,
      timeout: const Duration(seconds: 2),
    );
    expect(found.length, 2);
    final ollamaSvc = found.firstWhere((s) => s.id == 'ollama');
    expect(ollamaSvc.models, ['deepseek-r1:8b', 'qwen3:14b']);
    final lmsSvc = found.firstWhere((s) => s.id == 'lmstudio');
    expect(lmsSvc.models, ['llama-3.3-70b']);
  });
}
