import 'dart:convert';
import 'dart:io';

import 'package:ackwrap_desktop/ai_workbench/ai_profile_manager.dart';
import 'package:ackwrap_desktop/ai_workbench/ai_usage_ledger.dart';
import 'package:ackwrap_desktop/mcp_client_installer.dart';
import 'package:ackwrap_desktop/ui/ai_workbench/ai_workbench_page.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('usage ledger aggregates Antigravity, Claude, and Codex logs and flags high context', () async {
    final home = await Directory.systemTemp.createTemp('ackwrap_ai_ledger_');
    addTearDown(() async {
      if (await home.exists()) await home.delete(recursive: true);
    });
    final sep = Platform.pathSeparator;
    final now = DateTime(2026, 12, 12, 18, 0).toUtc();

    // 1. Antigravity transcript.jsonl with 220k context (critical alert >= 200k).
    final agFile = File(
      '${home.path}$sep.gemini${sep}antigravity${sep}brain${sep}session-ag-1$sep.system_generated${sep}logs${sep}transcript.jsonl',
    );
    await agFile.parent.create(recursive: true);
    await agFile.writeAsString([
      jsonEncode({
        'step_index': 1,
        'type': 'PLANNER_RESPONSE',
        'created_at': now.toIso8601String(),
        'model': 'gemini-4-pro',
        'input_tokens': 20000,
        'cache_read_tokens': 200000,
        'output_tokens': 1500,
        'content': 'synthetic-prompt-never-stored',
      }),
    ].join('\n'));

    // 2. Claude Code project jsonl with duplicate streaming message.id chunks.
    final claudeFile = File(
      '${home.path}$sep.claude${sep}projects${sep}demo${sep}chat1.jsonl',
    );
    await claudeFile.parent.create(recursive: true);
    await claudeFile.writeAsString([
      jsonEncode({
        'sessionId': 'claude-sess-1',
        'timestamp': now.toIso8601String(),
        'message': {
          'id': 'msg_01',
          'model': 'claude-sonnet-4-5',
          'usage': {
            'input_tokens': 1000,
            'cache_read_input_tokens': 9000,
            'cache_creation_input_tokens': 500,
            'output_tokens': 40,
          },
        },
      }),
      jsonEncode({
        'sessionId': 'claude-sess-1',
        'timestamp': now.toIso8601String(),
        'message': {
          'id': 'msg_01',
          'model': 'claude-sonnet-4-5',
          'usage': {
            'input_tokens': 1000,
            'cache_read_input_tokens': 9000,
            'cache_creation_input_tokens': 500,
            'output_tokens': 400,
          },
        },
      }),
    ].join('\n'));

    // 3. Codex CLI rollout jsonl (input_tokens includes cached_input_tokens).
    final codexFile = File(
      '${home.path}$sep.codex${sep}sessions${sep}2026${sep}12${sep}rollout-1.jsonl',
    );
    await codexFile.parent.create(recursive: true);
    await codexFile.writeAsString([
      jsonEncode({
        'timestamp': now.toIso8601String(),
        'type': 'turn_context',
        'payload': {'model': 'gpt-5-codex'},
      }),
      jsonEncode({
        'timestamp': now.toIso8601String(),
        'type': 'event_msg',
        'payload': {
          'type': 'token_count',
          'info': {
            'last_token_usage': {
              'input_tokens': 5000,
              'cached_input_tokens': 4000,
              'output_tokens': 600,
            },
          },
        },
      }),
    ].join('\n'));

    final ledger = AiUsageLedger(
      homeDirectoryOverride: home,
      clock: () => now.toLocal(),
    );
    final snap = await ledger.summarize(window: AiUsageWindow.days7);

    expect(snap.scannedFiles, 3);
    // Deduplicated Claude msg_01 => 1 turn each = 3 turns total.
    expect(snap.totals.turns, 3);
    // Uncached input: 20000 (AG) + 1000 (Claude) + (5000 - 4000) (Codex) = 22000
    expect(snap.totals.uncachedInputTokens, 22000);
    // Cache read: 200000 + 9000 + 4000 = 213000
    expect(snap.totals.cacheReadTokens, 213000);
    // Output: 1500 + 400 + 600 = 2500
    expect(snap.totals.outputTokens, 2500);
    expect(snap.byClient, hasLength(3));
    expect(snap.highContextSessions, hasLength(1));
    expect(snap.highContextSessions.first.sessionId, 'session-ag-1');
    expect(
      snap.highContextSessions.first.level,
      AiContextAlertLevel.critical,
    );

    // Verify chunked streaming across > 64 KiB line and CRLF boundaries.
    final bigFile = File(
      '${home.path}$sep.codex${sep}sessions${sep}2026${sep}big.jsonl',
    );
    final pad = 'x' * 70000;
    await bigFile.writeAsString(
      '{"type":"ignored","pad":"$pad"}\r\n'
      '{"timestamp":"2026-12-11T12:00:00Z","type":"event_msg","payload":'
      '{"type":"token_count","info":{"last_token_usage":'
      '{"input_tokens":500,"cached_input_tokens":100,"output_tokens":50},'
      '"model_context_window":200000}}}\r\n',
    );
    final streamed = await ledger.summarize(window: AiUsageWindow.days7);
    expect(streamed.totals.turns, 4);
    expect(streamed.totals.uncachedInputTokens, 22400);
    expect(streamed.totals.cacheReadTokens, 213100);
    expect(streamed.totals.outputTokens, 2550);
  });

  test('Codex metadata updates do not bill the previous turn again', () async {
    final home = await Directory.systemTemp.createTemp('ackwrap_ledger_codex_');
    addTearDown(() => home.delete(recursive: true));
    final file = File('${home.path}/.codex/sessions/turns.jsonl');
    await file.parent.create(recursive: true);
    String event(int total, int remaining) => jsonEncode({
      'type': 'event_msg',
      'payload': {
        'type': 'token_count',
        'info': {
          'total_token_usage': {'total_tokens': total},
          'last_token_usage': {'input_tokens': 100, 'output_tokens': 10},
        },
        'rate_limits': {'remaining': remaining},
      },
    });
    // Two distinct turns can have identical last_token_usage. The middle
    // update repeats the cumulative counter while changing only rate limits.
    await file.writeAsString(
      [event(110, 80), event(110, 79), event(220, 78)].join('\n'),
    );
    final snapshot = await AiUsageLedger(homeDirectoryOverride: home)
        .summarize();
    expect(snapshot.totals.turns, 2);
    expect(snapshot.totals.uncachedInputTokens, 200);
    expect(snapshot.totals.outputTokens, 20);
  });

  test('usage ledger handles CR, LF, split CRLF and split UTF-8', () async {
    final home = await Directory.systemTemp.createTemp('ackwrap_ledger_lines_');
    addTearDown(() => home.delete(recursive: true));
    final file = File('${home.path}/.codex/sessions/lines.jsonl');
    await file.parent.create(recursive: true);
    const record = '{"usage":{"input_tokens":123}}';
    const chunk = 64 * 1024;
    // End the first block with CR and split a multibyte character in the next.
    const prefix = '{"model":"';
    await file.writeAsString(
      '${' ' * (chunk - record.length - 1)}$record\r\n'
      '${' ' * (chunk - prefix.length - 2)}$prefix'
      '测试","usage":{"input_tokens":5}}\r'
      '$record\r$record\n$record',
    );
    final ledger = AiUsageLedger(homeDirectoryOverride: home);
    final snapshot = await ledger.summarize();
    expect(snapshot.totals.turns, 5);
    expect(snapshot.totals.uncachedInputTokens, 4 * 123 + 5);
    expect(snapshot.byModel.map((model) => model.key), contains('测试'));
  });

  test('Claude preview and inspection agree when no account is configured', () async {
    final home = await Directory.systemTemp.createTemp('ackwrap_claude_');
    addTearDown(() => home.delete(recursive: true));
    final manager = AiProfileManager(homeDirectoryOverride: home);
    const profile = AiApiProfile(
      id: 'official',
      name: 'Official',
      cli: AiProfileTargetCli.claudeCode,
      mode: AiProfileMode.officialAccount,
    );
    for (final text in ['{}', '{"oauthAccount":null}', '{']) {
      await File('${home.path}/.claude.json').writeAsString(text);
      expect((await manager.inspectCli(profile.cli)).hasOfficialOAuthLogin, isFalse);
      expect((await manager.planApply(profile)).preservesOfficialOAuth, isFalse);
    }
  });

  test('profile manager redacts diff, preserves OAuth, applies atomically, and restores baseline', () async {
    final home = await Directory.systemTemp.createTemp('ackwrap_ai_profile_');
    addTearDown(() async {
      if (await home.exists()) await home.delete(recursive: true);
    });
    final sep = Platform.pathSeparator;
    final storeFile = File('${home.path}${sep}profiles.json');

    // Seed official Claude OAuth login + existing settings.json.
    final oauthFile = File('${home.path}$sep.claude.json');
    await oauthFile.writeAsString(
      jsonEncode({'oauthAccount': {'email': 'dev@example.invalid'}}),
    );
    final settingsFile = File('${home.path}$sep.claude${sep}settings.json');
    await settingsFile.parent.create(recursive: true);
    await settingsFile.writeAsString(
      jsonEncode({'permissions': {'allow': ['Read']}}),
    );

    Uri? probedUri;
    Map<String, String>? probedHeaders;
    final manager = AiProfileManager(
      homeDirectoryOverride: home,
      profilesFileOverride: storeFile,
      httpProbe: (uri, headers, _) async {
        probedUri = uri;
        probedHeaders = headers;
        return (statusCode: 200, body: '{}');
      },
    );

    const profile = AiApiProfile(
      id: 'p1',
      name: 'Relay Claude',
      cli: AiProfileTargetCli.claudeCode,
      mode: AiProfileMode.apiEndpoint,
      baseUrl: 'https://relay.example.invalid',
      apiKey: 'sk-ant-synthetic-secret-123456',
      defaultModel: 'claude-sonnet-4-5',
      priceMultiplier: 0.5,
    );

    final check = await manager.validateProfile(profile);
    expect(check.ok, isTrue);
    expect(check.code, AiProfileValidationCode.httpOk);
    expect(probedUri.toString(), 'https://relay.example.invalid/v1/models');
    expect(
      probedHeaders?['Authorization'],
      'Bearer sk-ant-synthetic-secret-123456',
    );
    expect(probedHeaders?.containsKey('x-api-key'), isFalse);

    final plan = await manager.planApply(profile);
    expect(plan.preservesOfficialOAuth, isTrue);
    expect(plan.diffs, hasLength(1));
    expect(
      plan.diffs.first.afterRedacted,
      isNot(contains('sk-ant-synthetic-secret-123456')),
    );
    expect(plan.diffs.first.afterRedacted, contains('sk-a****3456'));

    await manager.applyProfile(profile);
    final written =
        jsonDecode(await settingsFile.readAsString()) as Map<String, Object?>;
    expect((written['permissions'] as Map)['allow'], ['Read']);
    expect(
      (written['env'] as Map)['ANTHROPIC_AUTH_TOKEN'],
      'sk-ant-synthetic-secret-123456',
    );
    expect((written['env'] as Map).containsKey('ANTHROPIC_API_KEY'), isFalse);
    // OAuth file untouched.
    expect(await oauthFile.readAsString(), contains('oauthAccount'));

    // Official Anthropic API (empty baseUrl) uses x-api-key and ANTHROPIC_API_KEY.
    const officialApiProfile = AiApiProfile(
      id: 'p2',
      name: 'Official Claude API',
      cli: AiProfileTargetCli.claudeCode,
      mode: AiProfileMode.apiEndpoint,
      baseUrl: '',
      apiKey: 'sk-ant-official-key-999999',
    );
    final officialCheck = await manager.validateProfile(officialApiProfile);
    expect(officialCheck.ok, isTrue);
    expect(probedUri.toString(), 'https://api.anthropic.com/v1/models');
    expect(probedHeaders?['x-api-key'], 'sk-ant-official-key-999999');
    expect(probedHeaders?.containsKey('Authorization'), isFalse);

    await manager.applyProfile(officialApiProfile);
    final writtenOfficial =
        jsonDecode(await settingsFile.readAsString()) as Map<String, Object?>;
    expect(
      (writtenOfficial['env'] as Map)['ANTHROPIC_API_KEY'],
      'sk-ant-official-key-999999',
    );
    expect(
      (writtenOfficial['env'] as Map).containsKey('ANTHROPIC_AUTH_TOKEN'),
      isFalse,
    );
    expect(
      (writtenOfficial['env'] as Map).containsKey('ANTHROPIC_BASE_URL'),
      isFalse,
    );

    final inspected = await manager.inspectCli(AiProfileTargetCli.claudeCode);
    expect(inspected.baselineBackupExists, isTrue);
    expect(inspected.hasOfficialOAuthLogin, isTrue);
    expect(inspected.activeMaskedKey, 'sk-a****9999');

    expect(await manager.restoreBaseline(AiProfileTargetCli.claudeCode), isTrue);
    final restored =
        jsonDecode(await settingsFile.readAsString()) as Map<String, Object?>;
    expect(restored.containsKey('env'), isFalse);
    expect((restored['permissions'] as Map)['allow'], ['Read']);
  });

  test('Codex TOML parser preserves commented headers, rejects injection, and reads active provider base_url', () async {
    final home = await Directory.systemTemp.createTemp('ackwrap_codex_toml_');
    addTearDown(() async {
      if (await home.exists()) await home.delete(recursive: true);
    });
    final sep = Platform.pathSeparator;
    final configFile = File('${home.path}$sep.codex${sep}config.toml');
    await configFile.parent.create(recursive: true);
    await configFile.writeAsString(
      '\uFEFFmodel_provider = "ackwrap_profile" # managed\n'
      'model = "old-model"\n\n'
      '[model_providers."ackwrap_profile"] # comment on ackwrap header\n'
      'name = "Ackwrap Profile"\n'
      'base_url = "https://stale.example.invalid/v1"\n'
      'wire_api = "responses"\n\n'
      '[mcp_servers.other] # keep this section\n'
      'base_url = "https://mcp.example.invalid"\n'
      'enabled = true\n\n'
      '[[mcp_servers.tools]] # array table\n'
      'name = "search"\n\n'
      '[model_providers.other] # unrelated provider\n'
      'base_url = \'https://other.example.invalid/v1\'\n',
    );

    final manager = AiProfileManager(
      homeDirectoryOverride: home,
      profilesFileOverride: File('${home.path}${sep}profiles.json'),
      httpProbe: (_, _, _) async => (statusCode: 200, body: '{}'),
    );

    // Reject multiline TOML injection and remote plaintext HTTP.
    const injectedModel = AiApiProfile(
      id: 'bad-model',
      name: 'Bad Model',
      cli: AiProfileTargetCli.codex,
      mode: AiProfileMode.apiEndpoint,
      baseUrl: 'https://relay.example.invalid/v1',
      apiKey: 'sk-synthetic-123456',
      defaultModel: 'gpt-5\n[evil]\nfoo = "bar"',
    );
    await expectLater(
      manager.planApply(injectedModel),
      throwsA(isA<FormatException>()),
    );
    await expectLater(
      manager.applyProfile(injectedModel),
      throwsA(isA<FormatException>()),
    );

    const insecureRemote = AiApiProfile(
      id: 'bad-http',
      name: 'Insecure HTTP',
      cli: AiProfileTargetCli.codex,
      mode: AiProfileMode.apiEndpoint,
      baseUrl: 'http://relay.example.invalid/v1',
      apiKey: 'sk-synthetic-123456',
    );
    final insecureCheck = await manager.validateProfile(insecureRemote);
    expect(insecureCheck.ok, isFalse);
    expect(insecureCheck.code, AiProfileValidationCode.insecureBaseUrl);
    await expectLater(
      manager.applyProfile(insecureRemote),
      throwsA(isA<FormatException>()),
    );

    // Loopback HTTP is permitted.
    const loopbackProfile = AiApiProfile(
      id: 'loopback',
      name: 'Local Proxy',
      cli: AiProfileTargetCli.codex,
      mode: AiProfileMode.apiEndpoint,
      baseUrl: 'http://127.0.0.1:8080/v1',
      apiKey: 'sk-loopback-123456',
      defaultModel: 'gpt-5-codex',
    );
    expect((await manager.validateProfile(loopbackProfile)).ok, isTrue);

    await manager.applyProfile(loopbackProfile);
    final updatedToml = await configFile.readAsString();
    expect(updatedToml, contains('[mcp_servers.other] # keep this section'));
    expect(updatedToml, contains('base_url = "https://mcp.example.invalid"'));
    expect(updatedToml, contains('[[mcp_servers.tools]] # array table'));
    expect(updatedToml, contains('[model_providers.other] # unrelated provider'));
    expect(updatedToml, contains('requires_openai_auth = true'));
    expect(updatedToml, isNot(contains('stale.example.invalid')));

    // inspectCli reads active provider base_url, not [mcp_servers.other].
    final inspected = await manager.inspectCli(AiProfileTargetCli.codex);
    expect(inspected.activeBaseUrl, 'http://127.0.0.1:8080/v1');
    expect(inspected.activeModel, 'gpt-5-codex');

    // Switching active provider to single-quoted section reads that provider's base_url.
    await configFile.writeAsString(
      'model_provider = "other"\n\n'
      '[mcp_servers.other]\n'
      'base_url = "https://mcp.example.invalid"\n\n'
      '[model_providers."other"] # active\n'
      'base_url = \'https://single-quoted.example.invalid/v1\'\n',
    );
    final inspectedSingle = await manager.inspectCli(AiProfileTargetCli.codex);
    expect(
      inspectedSingle.activeBaseUrl,
      'https://single-quoted.example.invalid/v1',
    );
  });

  group('Codex shared configuration', () {
    const cli = AiProfileTargetCli.codex;
    const format = McpClientFormat.codex;
    const profile = AiApiProfile(
      id: 'fixture',
      name: 'Fixture',
      cli: cli,
      mode: AiProfileMode.apiEndpoint,
      apiKey: 'fixture',
      defaultModel: 'test-model',
    );
    late AiProfileManager manager;
    late McpClientInstaller installer;
    late File config;
    late File auth;

    setUp(() async {
      final home = await Directory.systemTemp.createTemp('ackwrap_codex_');
      addTearDown(() => home.delete(recursive: true));
      manager = AiProfileManager(homeDirectoryOverride: home);
      installer = McpClientInstaller(homeDirectoryOverride: home);
      config = installer.resolveConfigFile(format)!;
      await config.parent.create(recursive: true);
      auth = File('${config.parent.path}/auth.json');
    });

    Future<void> install() => installer.install(
      format: format,
      clientName: 'ackrun',
      address: 'http://127.0.0.1:8080/mcp',
      token: 'fixture-new',
    );

    test('multiline examples are data; dotted keys are editable', () async {
      const example =
          'developer_instructions = """\r\n'
          '[mcp_servers.ackrun] # example\r\n'
          '[model_providers.ackwrap_profile] # example\r\n'
          'model = "sample"\r\n"""\r\n';
      const other = 'mcp_servers.other.url = "keep"  # unrelated\r\n';
      await config.writeAsString(example);
      expect(
        (await installer.inspect(format, 'ackrun'))!.entryConfigured,
        isFalse,
      );
      await config.writeAsString(
        '$example$other'
        'model_provider = "ackwrap_profile"\r\n'
        'model_providers."ackwrap_profile".base_url = "old-provider"\r\n'
        'mcp_servers.ackrun.url = "old-server"\r\n'
        'mcp_servers.ackrun.http_headers.Authorization = "Bearer fixture-old"\r\n',
      );
      expect(
        (await installer.inspect(format, 'ackrun'))!.entryConfigured,
        isTrue,
      );
      expect((await manager.inspectCli(cli)).activeBaseUrl, 'old-provider');
      await install();
      expect(
        await File('${config.path}.ackwrap.bak').readAsString(),
        isNot(contains('fixture-old')),
      );
      await manager.applyProfile(profile);
      final result = await config.readAsString();
      expect(result, contains('$example$other'));
      expect(result, isNot(contains('old-server')));
      expect(result, isNot(contains('old-provider')));
      expect(result, contains('fixture-new'));
      expect((await manager.inspectCli(cli)).activeModel, 'test-model');
      expect(
        await installer.uninstall(format: format, clientName: 'ackrun'),
        isTrue,
      );
      expect(await config.readAsString(), contains('$example$other'));
      expect(
        (await installer.inspect(format, 'ackrun'))!.entryConfigured,
        isFalse,
      );
    });

    test(
      'invalid TOML never touches the original or creates backups',
      () async {
        for (final bad in [
          'model = """unfinished',
          'x = { a = 1 }\n[x]\nb = 2\n',
        ]) {
          await config.writeAsString(bad);
          await expectLater(manager.planApply(profile), throwsFormatException);
          await expectLater(
            manager.applyProfile(profile),
            throwsFormatException,
          );
          await expectLater(install(), throwsFormatException);
          expect(config.parent.listSync().single.path, config.path);
          expect(await config.readAsString(), bad);
        }
      },
    );

    test(
      'failed second write rolls back live files and backup metadata',
      () async {
        const before = 'model = "original"\n';
        await config.writeAsString(before);
        final previous = File('${config.path}.ackwrap.bak');
        await previous.writeAsString('previous');
        final obstacle = await Directory(auth.path).create();
        await expectLater(
          manager.applyProfile(profile),
          throwsA(isA<FileSystemException>()),
        );
        expect(await config.readAsString(), before);
        expect(await previous.readAsString(), 'previous');
        expect(config.parent.listSync(), hasLength(3));
        await obstacle.delete();
        await auth.writeAsString('{}');
        expect(await manager.restoreBaseline(cli), isFalse);
        expect(await auth.readAsString(), '{}');
      },
    );

    test('migrate legacy backups but protect later MCP changes', () async {
      const table = '[other]\nnotes = """line 1\n\nline 2"""\n';
      const before = '# user settings\nmodel = "old"\nkeep = true\n$table';
      await File('${config.path}.ackwrap.baseline.bak').writeAsString(before);
      await File('${auth.path}.ackwrap.baseline.absent')
          .writeAsString('absent\r\n');
      await config.writeAsString(
        '# user settings\nkeep = true\nmodel_provider = "ackwrap_profile"\n'
        'model = "test-model"\n\n$table\n[model_providers.ackwrap_profile]\n'
        'name = "Ackwrap Profile"\nwire_api = "responses"\n',
      );
      await auth.writeAsString('{"OPENAI_API_KEY":"fixture"}');
      expect(await manager.restoreBaseline(cli), isTrue);
      expect(await config.readAsString(), before);
      expect(auth.existsSync(), isFalse);
      await manager.applyProfile(profile);
      for (final file in [config, auth]) {
        await File('${file.path}.ackwrap.baseline.sha256').delete();
      }
      await install();
      await manager.applyProfile(profile);
      await expectLater(
        manager.restoreBaseline(cli),
        throwsA(isA<AiProfileRestoreConflict>()),
      );
      expect(
        (await installer.inspect(format, 'ackrun'))!.entryConfigured,
        isTrue,
      );
    });

    test('ambiguous backups block restore only', () async {
      final orphan = File('${config.path}.ackwrap.baseline.sha256');
      final backup = File('${auth.path}.ackwrap.baseline.bak');
      await orphan.writeAsString('orphan');
      await backup.writeAsString('{}');
      await File('${auth.path}.ackwrap.baseline.absent')
          .writeAsString('absent\n');
      await manager.applyProfile(profile);
      expect((await manager.inspectCli(cli)).activeModel, 'test-model');
      expect(await orphan.readAsString(), 'orphan');
      expect(await backup.readAsString(), '{}');
      await expectLater(
        manager.restoreBaseline(cli),
        throwsA(isA<AiProfileRestoreConflict>()),
      );
    });

    test('preview and apply both reject a linked target', () async {
      final target = File('${config.path}.other')
        ..writeAsStringSync('model = "other"\n');
      Link(config.path).createSync(target.path);
      final inspected = await manager.inspectCli(cli);
      expect(inspected.configExists, isFalse);
      expect(inspected.activeModel, isEmpty);
      await expectLater(
        manager.planApply(profile),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(
        manager.applyProfile(profile),
        throwsA(isA<FileSystemException>()),
      );
      expect(await target.readAsString(), 'model = "other"\n');
    }, skip: Platform.isWindows);

    test('keeps the header and replaces a managed table in place', () async {
      await config.writeAsString(
        '# header\nmodel = "old"\n# provider\n[model_providers.ackwrap_profile]\n'
        '# inside managed section\nname = "previous"\n# other\n[other]\nx = 1\n',
      );
      await manager.applyProfile(profile);
      final text = await config.readAsString();
      expect(text, startsWith('# header\nmodel = "test-model"\n'));
      expect(text, contains('# provider\n[model_providers.ackwrap_profile]\n'));
      expect(text, isNot(contains('# inside managed section')));
      expect(
        text.indexOf('name = "Ackwrap Profile"'),
        lessThan(text.indexOf('# other')),
      );
      expect(text, endsWith('# other\n[other]\nx = 1\n'));
      await manager.applyProfile(
        const AiApiProfile(
          id: 'official',
          name: 'Official',
          cli: cli,
          mode: AiProfileMode.officialAccount,
        ),
      );
      final removed = await config.readAsString();
      expect(removed, isNot(contains('# inside managed section')));
      expect(removed, endsWith('# other\n[other]\nx = 1\n'));
    });

    test('preserves commented-out sections after the last managed table', () async {
      const tail = '\r\n# [projects.demo]\r\n# trust_level = "trusted"';
      await config.writeAsString(
        '[model_providers.ackwrap_profile]\r\nname = "previous"\r\n$tail',
      );
      await manager.applyProfile(profile);
      expect(await config.readAsString(), endsWith(tail));
      await manager.applyProfile(
        const AiApiProfile(
          id: 'official',
          name: 'Official',
          cli: cli,
          mode: AiProfileMode.officialAccount,
        ),
      );
      expect(await config.readAsString(), endsWith(tail));
    });

    test('verify both backups before restoring either file', () async {
      await config.writeAsString('model = "old"\n');
      await auth.writeAsString('{}');
      await manager.applyProfile(profile);
      final applied = await config.readAsString();
      final appliedAuth = await auth.readAsString();
      final backup = File('${auth.path}.ackwrap.baseline.bak');
      await backup.writeAsBytes([0xff]);
      await expectLater(
        manager.restoreBaseline(cli),
        throwsA(isA<FileSystemException>()),
      );
      await backup.writeAsString('{"changed":true}');
      await expectLater(
        manager.restoreBaseline(cli),
        throwsA(isA<AiProfileRestoreConflict>()),
      );
      expect(await config.readAsString(), applied);
      expect(await auth.readAsString(), appliedAuth);
    });

    test(
      'restore protects a later MCP install even after reapplying',
      () async {
        await manager.applyProfile(profile);
        await install();
        await manager.applyProfile(profile);
        final applied = await config.readAsString();
        await expectLater(
          manager.restoreBaseline(cli),
          throwsA(isA<AiProfileRestoreConflict>()),
        );
        expect(await config.readAsString(), applied);
        expect(
          (await installer.inspect(format, 'ackrun'))!.entryConfigured,
          isTrue,
        );
        expect(auth.existsSync(), isTrue);
      },
    );

    test('a completed restore cannot remove a later replacement', () async {
      await manager.applyProfile(profile);
      final applied = await config.readAsString();
      expect(await manager.restoreBaseline(cli), isTrue);
      expect(config.existsSync(), isFalse);
      expect(auth.existsSync(), isFalse);
      await config.writeAsString(applied);
      await expectLater(
        manager.restoreBaseline(cli),
        throwsA(isA<AiProfileRestoreConflict>()),
      );
      expect(await config.readAsString(), applied);
    });
  });

  test('fresh Codex install records absent baseline and restoreBaseline removes created config.toml', () async {
    final home = await Directory.systemTemp.createTemp('ackwrap_codex_fresh_');
    addTearDown(() async {
      if (await home.exists()) await home.delete(recursive: true);
    });
    final sep = Platform.pathSeparator;
    final configFile = File('${home.path}$sep.codex${sep}config.toml');
    final authFile = File('${home.path}$sep.codex${sep}auth.json');

    // Seed auth.json with OAuth tokens, but NO config.toml yet (fresh Codex install).
    await authFile.parent.create(recursive: true);
    await authFile.writeAsString(
      jsonEncode({'tokens': {'access_token': 'oauth-tok'}}),
    );

    final manager = AiProfileManager(
      homeDirectoryOverride: home,
      profilesFileOverride: File('${home.path}${sep}profiles.json'),
    );

    const profile = AiApiProfile(
      id: 'codex-relay',
      name: 'Codex Relay',
      cli: AiProfileTargetCli.codex,
      mode: AiProfileMode.apiEndpoint,
      baseUrl: 'https://relay.example.invalid/v1',
      apiKey: 'sk-proj-fresh-123456',
    );

    await manager.applyProfile(profile);
    expect(configFile.existsSync(), isTrue);
    expect(
      File('${configFile.path}.ackwrap.baseline.absent').existsSync(),
      isTrue,
    );
    final inspected = await manager.inspectCli(AiProfileTargetCli.codex);
    expect(inspected.baselineBackupExists, isTrue);

    expect(await manager.restoreBaseline(AiProfileTargetCli.codex), isTrue);
    expect(configFile.existsSync(), isFalse);
    final restoredAuth =
        jsonDecode(await authFile.readAsString()) as Map<String, Object?>;
    expect(restoredAuth.containsKey('OPENAI_API_KEY'), isFalse);
    expect(restoredAuth['tokens'], isNotNull);
  });

  test('Codex officialAccount mode clears OPENAI_API_KEY even without prior OAuth tokens', () async {
    final home = await Directory.systemTemp.createTemp('ackwrap_codex_off_');
    addTearDown(() async {
      if (await home.exists()) await home.delete(recursive: true);
    });
    final sep = Platform.pathSeparator;
    final configFile = File('${home.path}$sep.codex${sep}config.toml');
    final authFile = File('${home.path}$sep.codex${sep}auth.json');
    await authFile.parent.create(recursive: true);
    await authFile.writeAsString(
      jsonEncode({'OPENAI_API_KEY': 'sk-relay-no-oauth-123456'}),
    );
    await configFile.writeAsString(
      'model_provider = "ackwrap_profile"\n\n'
      '[model_providers.ackwrap_profile]\n'
      'base_url = "https://relay.example.invalid/v1"\n',
    );

    final manager = AiProfileManager(
      homeDirectoryOverride: home,
      profilesFileOverride: File('${home.path}${sep}profiles.json'),
    );

    const officialProfile = AiApiProfile(
      id: 'codex-official',
      name: 'Codex Official',
      cli: AiProfileTargetCli.codex,
      mode: AiProfileMode.officialAccount,
    );

    await manager.applyProfile(officialProfile);
    final updatedAuth =
        jsonDecode(await authFile.readAsString()) as Map<String, Object?>;
    expect(updatedAuth.containsKey('OPENAI_API_KEY'), isFalse);
    expect(await configFile.readAsString(), isEmpty);
  });

  test('diff preview redacts Codex config.toml secrets and unrelated Claude settings.json secrets', () async {
    final home = await Directory.systemTemp.createTemp('ackwrap_redact_');
    addTearDown(() async {
      if (await home.exists()) await home.delete(recursive: true);
    });
    final sep = Platform.pathSeparator;

    final claudeSettings = File('${home.path}$sep.claude${sep}settings.json');
    await claudeSettings.parent.create(recursive: true);
    await claudeSettings.writeAsString(
      jsonEncode({
        'permissions': {'allow': ['Read']},
        'env': {
          'GITHUB_TOKEN': 'ghp_secret_unrelated_token_9999',
          'CUSTOM_SECRET': 'my-super-secret-value-8888',
        },
        'headers': {'Authorization': 'Bearer hdr-secret-7777'},
      }),
    );

    final codexConfig = File('${home.path}$sep.codex${sep}config.toml');
    await codexConfig.parent.create(recursive: true);
    await codexConfig.writeAsString(
      '[model_providers.custom]\n'
      'base_url = "https://alice:proxypass123@proxy.example.invalid/v1"\n'
      'api_key = "sk-toml-secret-1111"\n'
      'http_headers = { "Authorization" = "Bearer sk-inline-secret-2222", "X-Api-Key" = "xkey-inline-3333" }\n\n'
      '[model_providers.other.http_headers]\n'
      'X-Custom = "table-hdr-secret-4444"\n',
    );

    final manager = AiProfileManager(
      homeDirectoryOverride: home,
      profilesFileOverride: File('${home.path}${sep}profiles.json'),
    );

    final claudePlan = await manager.planApply(
      const AiApiProfile(
        id: 'c1',
        name: 'Claude Relay',
        cli: AiProfileTargetCli.claudeCode,
        mode: AiProfileMode.apiEndpoint,
        baseUrl: 'https://relay.example.invalid',
        apiKey: 'sk-ant-relay-5555',
      ),
    );
    final claudeAfter = claudePlan.diffs.first.afterRedacted;
    expect(claudeAfter, isNot(contains('ghp_secret_unrelated_token_9999')));
    expect(claudeAfter, isNot(contains('my-super-secret-value-8888')));
    expect(claudeAfter, isNot(contains('hdr-secret-7777')));
    expect(claudeAfter, isNot(contains('sk-ant-relay-5555')));
    expect(claudeAfter, contains('"Read"'));

    final codexPlan = await manager.planApply(
      const AiApiProfile(
        id: 'x1',
        name: 'Codex Relay',
        cli: AiProfileTargetCli.codex,
        mode: AiProfileMode.apiEndpoint,
        baseUrl: 'https://relay.example.invalid/v1',
        apiKey: 'sk-proj-codex-6666',
      ),
    );
    final tomlDiff = codexPlan.diffs.first;
    for (final text in [tomlDiff.beforeRedacted, tomlDiff.afterRedacted]) {
      expect(text, isNot(contains('proxypass123')));
      expect(text, isNot(contains('sk-toml-secret-1111')));
      expect(text, isNot(contains('sk-inline-secret-2222')));
      expect(text, isNot(contains('xkey-inline-3333')));
      expect(text, isNot(contains('table-hdr-secret-4444')));
    }
    expect(tomlDiff.afterRedacted, contains('requires_openai_auth = true'));
  });

  test('usage ledger tolerates malformed UTF-8, nanosecond timestamps, negative strings, and evicts stale cache in Isolate.run', () async {
    final home = await Directory.systemTemp.createTemp('ackwrap_ledger_hard_');
    addTearDown(() async {
      if (await home.exists()) await home.delete(recursive: true);
    });
    final sep = Platform.pathSeparator;
    final now = DateTime.now().toUtc();
    final nanos = now.microsecondsSinceEpoch * 1000;

    final agFile = File(
      '${home.path}$sep.gemini${sep}antigravity${sep}brain${sep}sess-hard$sep.system_generated${sep}logs${sep}transcript.jsonl',
    );
    await agFile.parent.create(recursive: true);
    final goodLine1 = jsonEncode({
      'created_at': nanos,
      'model': 'gemini-4-pro',
      'input_tokens': '-500',
      'cache_read_tokens': '2500',
      'output_tokens': 300,
    });
    final goodLine2 = jsonEncode({
      'created_at': 1e25, // out-of-range timestamp falls back cleanly to mtime
      'model': 'gemini-4-pro',
      'input_tokens': 1000,
      'output_tokens': 200,
    });
    // Mix valid UTF-8 lines with an invalid UTF-8 byte sequence line.
    final rawBytes = <int>[
      ...utf8.encode('$goodLine1\n'),
      0xFF,
      0xFE,
      0x80,
      ...utf8.encode('corrupt-partial-line\n$goodLine2\n'),
    ];
    await agFile.writeAsBytes(rawBytes, flush: true);

    final ledger = AiUsageLedger(
      homeDirectoryOverride: home,
      clock: () => now.toLocal(),
    );
    final snap = await ledger.summarize(window: AiUsageWindow.days7);
    expect(snap.scannedFiles, 1);
    expect(snap.totals.turns, 2);
    // Negative string "-500" clamped to 0 + 1000 = 1000.
    expect(snap.totals.uncachedInputTokens, 1000);
    expect(snap.totals.cacheReadTokens, 2500);
    expect(snap.totals.outputTokens, 500);

    // Delete file and confirm stale cache entry is evicted on next Isolate.run scan.
    await agFile.delete();
    final afterDelete = await ledger.summarize(window: AiUsageWindow.days7);
    expect(afterDelete.scannedFiles, 0);
    expect(afterDelete.totals.turns, 0);
  });

  testWidgets('AI Workbench UI renders usage alerts and applies profile via redacted diff dialog', (
    tester,
  ) async {
    final home = Directory.systemTemp.createTempSync('ackwrap_ai_ui_');
    addTearDown(() {
      if (home.existsSync()) home.deleteSync(recursive: true);
    });
    final sep = Platform.pathSeparator;
    final now = DateTime.now().toUtc();
    final agFile = File(
      '${home.path}$sep.gemini${sep}antigravity${sep}brain${sep}sess-ui$sep.system_generated${sep}logs${sep}transcript.jsonl',
    );
    agFile.parent.createSync(recursive: true);
    agFile.writeAsStringSync(
      jsonEncode({
        'created_at': now.toIso8601String(),
        'model': 'gemini-4-pro',
        'input_tokens': 15000,
        'cache_read_tokens': 130000,
        'output_tokens': 800,
      }),
    );

    final ledger = AiUsageLedger(homeDirectoryOverride: home);
    final manager = AiProfileManager(
      homeDirectoryOverride: home,
      profilesFileOverride: File('${home.path}${sep}profiles.json'),
      httpProbe: (_, _, _) async => (statusCode: 200, body: '{}'),
    );

    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(1280, 900);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(
      MaterialApp(
        theme: ackwrapTheme(Brightness.dark),
        builder: (_, child) => AckwrapToastHost(child: child!),
        home: Scaffold(
          body: AiWorkbenchPage(ledger: ledger, profileManager: manager),
        ),
      ),
    );
    // Wait for Isolate.run ledger scan to deliver snapshot to widget state.
    for (var i = 0; i < 40; i++) {
      await tester.pumpAndSettle();
      if (find.textContaining('Antigravity').evaluate().isNotEmpty) {
        break;
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
    }

    expect(find.textContaining('Antigravity'), findsWidgets);

    // Switch to API Profiles tab, create and apply a Codex profile.
    final profiles = find.byKey(const ValueKey('ai-tab-profiles'));
    tester.view.physicalSize = const Size(420, 840);
    await tester.pumpAndSettle();
    expect(tester.getSize(profiles).height, 32);
    await tester.tap(profiles);
    await tester.pumpAndSettle();
    expect(tester.widget<AckwrapChoice>(profiles).selected, isTrue);
    tester.view.physicalSize = const Size(1280, 900);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('ai-profile-add')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('ai-editor-cli-codex')));
    await tester.enterText(
      find.byKey(const ValueKey('ai-editor-name')),
      'Codex Relay',
    );
    await tester.enterText(
      find.byKey(const ValueKey('ai-editor-base-url')),
      'https://codex.example.invalid/v1',
    );
    await tester.enterText(
      find.byKey(const ValueKey('ai-editor-api-key')),
      'sk-proj-synthetic-secret-987654',
    );
    await tester.tap(find.byKey(const ValueKey('ai-editor-save')));
    await tester.pumpAndSettle();

    expect(find.text('Codex Relay'), findsOneWidget);

    final applyFinder = find.byWidgetPredicate(
      (w) =>
          w.key is ValueKey<String> &&
          (w.key as ValueKey<String>).value.startsWith('ai-profile-apply-'),
    );
    await tester.tap(applyFinder);
    await tester.pumpAndSettle();

    // Ensure redacted diff preview hides plaintext key.
    expect(find.textContaining('sk-proj-synthetic-secret-987654'), findsNothing);
    expect(find.textContaining('sk-p****7654'), findsWidgets);

    await tester.tap(find.byKey(const ValueKey('ai-profile-confirm-apply')));
    await tester.pumpAndSettle();

    final codexAuth = File('${home.path}$sep.codex${sep}auth.json');
    final codexConfig = File('${home.path}$sep.codex${sep}config.toml');
    expect(codexAuth.existsSync(), isTrue);
    expect(
      codexAuth.readAsStringSync(),
      contains('sk-proj-synthetic-secret-987654'),
    );
    expect(codexConfig.existsSync(), isTrue);
    expect(codexConfig.readAsStringSync(), contains('requires_openai_auth = true'));
  });
}
