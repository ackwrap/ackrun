import 'dart:convert';
import 'dart:io';

import 'package:ackwrap_desktop/ai_workbench/ai_local_model_services.dart';
import 'package:ackwrap_desktop/ai_workbench/ai_local_sessions.dart';
import 'package:ackwrap_desktop/ai_workbench/ai_model_metadata.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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

    // 3. OpenCode session JSON
    final ocFile = File(
      '${home.path}$sep.config${sep}opencode${sep}sessions${sep}ses_abc12345.json',
    );
    ocFile.parent.createSync(recursive: true);
    ocFile.writeAsStringSync(
      jsonEncode({
        'id': 'ses_abc12345',
        'title': 'Optimize Flutter workbench layout',
        'directory': '/home/dev/frontend',
        'time': {'updated': DateTime.now().millisecondsSinceEpoch},
      }),
    );

    final all = scanLocalNativeSessions(homeDirectoryOverride: home);
    expect(all.length, 3);
    expect(all.map((e) => e.client).toSet(), {'codex', 'claude-code', 'opencode'});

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

    // 3. OpenCode session + storage/message/<id>/*.json + fallback .git/HEAD branch
    final ocSession = File(
      '${home.path}/.local/share/opencode/storage/session/proj/ses_oc1.json',
    );
    ocSession.parent.createSync(recursive: true);
    ocSession.writeAsStringSync(
      jsonEncode({
        'id': 'ses_oc1',
        'title': 'Check OpenCode usage metrics',
        'directory': repoDir.path,
        'time': {'created': nowMs - 60000, 'updated': nowMs},
      }),
    );
    final ocMsg = File(
      '${home.path}/.local/share/opencode/storage/message/ses_oc1/msg_01.json',
    );
    ocMsg.parent.createSync(recursive: true);
    ocMsg.writeAsStringSync(
      jsonEncode({
        'role': 'assistant',
        'modelID': 'deepseek-reasoner',
        'cost': 0.042,
        'tokens': {
          'input': 4000,
          'output': 1500,
          'reasoning': 800,
          'cache': {'read': 2000, 'write': 0},
        },
      }),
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

    final oc = sessions.firstWhere((e) => e.sessionId == 'ses_oc1');
    expect(oc.gitBranch, 'feat/local-usage'); // detected from .git/HEAD
    expect(oc.model, 'deepseek-reasoner');
    expect(oc.estimatedCostUsd, closeTo(0.042, 0.0001));

    final gem = sessions.firstWhere((e) => e.client == 'gemini-cli');
    expect(gem.model, 'gemini-2.5-pro');
    expect(gem.inputTokens, 4000);
    expect(gem.cacheReadTokens, 1000);
    expect(gem.reasoningTokens, 400);

    // Preview loader returns user & assistant snippets
    final preview = loadLocalSessionPreview(codex);
    expect(preview.length, 2);
    expect(preview.first.role, 'user');
    expect(preview.last.role, 'assistant');

    // Multi-dimension summary aggregates across clients, projects, branches, models
    final summary = summarizeLocalSessions(sessions, days: 30);
    expect(summary.sessions, 4);
    expect(summary.activeProjects, 1);
    expect(summary.activeBranches, 3);
    expect(summary.byClient.length, 4);
    expect(summary.byBranch.map((b) => b.label).toSet(), {
      'devel',
      'feat/auto-models',
      'feat/local-usage',
    });
    expect(summary.byModel.length, 4);
    expect(summary.totalTokens, greaterThan(30000));
    expect(summary.pricedSessions, 4);

    // Filter matches branch and model as well
    expect(filterLocalSessions(sessions, 'feat/auto-models').length, 1);
    expect(filterLocalSessions(sessions, 'deepseek-reasoner').length, 1);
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
