import 'dart:convert';
import 'dart:io';

import 'package:ackwrap_desktop/ai_workbench/ai_profile_manager.dart';
import 'package:ackwrap_desktop/ai_workbench/ai_usage_ledger.dart';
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
    final manager = AiProfileManager(
      homeDirectoryOverride: home,
      profilesFileOverride: storeFile,
      httpProbe: (uri, headers, _) async {
        probedUri = uri;
        expect(headers['x-api-key'], 'sk-ant-synthetic-secret-123456');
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
    expect(probedUri.toString(), 'https://relay.example.invalid/v1/models');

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
    // OAuth file untouched.
    expect(await oauthFile.readAsString(), contains('oauthAccount'));

    final inspected = await manager.inspectCli(AiProfileTargetCli.claudeCode);
    expect(inspected.baselineBackupExists, isTrue);
    expect(inspected.hasOfficialOAuthLogin, isTrue);
    expect(inspected.activeMaskedKey, 'sk-a****3456');

    expect(await manager.restoreBaseline(AiProfileTargetCli.claudeCode), isTrue);
    final restored =
        jsonDecode(await settingsFile.readAsString()) as Map<String, Object?>;
    expect(restored.containsKey('env'), isFalse);
    expect((restored['permissions'] as Map)['allow'], ['Read']);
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
    await tester.pumpAndSettle();

    expect(find.textContaining('Antigravity'), findsWidgets);

    // Switch to API Profiles tab, create and apply a Codex profile.
    await tester.tap(find.byKey(const ValueKey('ai-tab-profiles')));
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
    expect(codexAuth.existsSync(), isTrue);
    expect(
      codexAuth.readAsStringSync(),
      contains('sk-proj-synthetic-secret-987654'),
    );
  });
}
