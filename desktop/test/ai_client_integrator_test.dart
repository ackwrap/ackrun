import 'dart:convert';
import 'dart:io';

import 'package:ackwrap_desktop/ai_workbench/ai_client_integrator.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory home;
  late AiClientIntegrator integrator;

  setUp(() async {
    home = await Directory.systemTemp.createTemp('ackwrap_ai_cli_');
    addTearDown(() => home.delete(recursive: true));
    integrator = AiClientIntegrator(homeDirectoryOverride: home);
  });

  File homeFile(String relative) => File(
    '${home.path}${Platform.pathSeparator}${relative.replaceAll('/', Platform.pathSeparator)}',
  );

  test('a rejected gateway update restores all confirmed CLI writes', () async {
    final original = homeFile('.codex/config.toml');
    await original.parent.create(recursive: true);
    await original.writeAsString('# keep this setting\n');
    final plans = <AiClientApplyPlan>[];
    for (final client in [AiCliClient.codex, AiCliClient.claudeCode]) {
      plans.add(
        await integrator.preview(
          AiClientApplyRequest(
            client: client,
            mode: AiClientMode.gateway,
            model: 'fixture-model',
            gatewayRunning: true,
            gatewayPort: 3426,
            gatewayProtocol: 'openai',
            gatewayAccessKey: 'fixture-only',
          ),
        ),
      );
    }
    var attempted = false;
    await expectLater(
      integrator.applyTogether(
        plans,
        commitWorkspace: () async {
          attempted = true;
          expect(integrator.matchesManagedFiles(AiCliClient.codex), isTrue);
          expect(
            integrator.matchesManagedFiles(AiCliClient.claudeCode),
            isTrue,
          );
          throw StateError('stale profile');
        },
      ),
      throwsStateError,
    );
    expect(attempted, isTrue);
    expect(await original.readAsString(), '# keep this setting\n');
    expect(integrator.matchesManagedFiles(AiCliClient.codex), isNull);
    expect(integrator.matchesManagedFiles(AiCliClient.claudeCode), isNull);
    expect(homeFile('.claude/settings.json').existsSync(), isFalse);
  });

  group('Codex CLI integration', () {
    test('gateway mode preserves comments, MCP sections and OAuth tokens, masks preview and restores cleanly', () async {
      final configFile = homeFile('.codex/config.toml');
      final authFile = homeFile('.codex/auth.json');
      await configFile.parent.create(recursive: true);

      const originalToml =
          '# user comment\n'
          'approval_policy = "on-request"\n\n'
          '[mcp_servers.ackrun]\n'
          'url = "http://127.0.0.1:8080/mcp"\n';
      final originalAuth = const JsonEncoder.withIndent('  ').convert({
        'tokens': {'access_token': 'oauth-secret-access', 'refresh_token': 'oauth-secret-refresh'},
      });
      await configFile.writeAsString(originalToml);
      await authFile.writeAsString('$originalAuth\n');

      final initial = await integrator.inspect(AiCliClient.codex, gatewayPort: 3426);
      expect(initial.hasOfficialOAuth, isTrue);
      expect(initial.detectedMode, AiClientDetectedMode.official);
      expect(initial.hasBackup, isFalse);
      expect(initial.dependsOnGateway(3426), isFalse);

      final plan = await integrator.preview(
        const AiClientApplyRequest(
          client: AiCliClient.codex,
          mode: AiClientMode.gateway,
          model: 'gpt-5-codex',
          gatewayRunning: true,
          gatewayProtocol: 'openai',
          gatewayPort: 3426,
          gatewayAccessKey: 'gw-secret-token-9999',
        ),
      );
      expect(plan.canApply, isTrue);
      expect(plan.hasChanges, isTrue);
      expect(plan.preservesOfficialOAuth, isTrue);
      expect(plan.conflicts, contains(AiClientConflictKind.oauthPreserved));
      for (final file in plan.files) {
        expect(file.beforeRedacted, isNot(contains('oauth-secret-access')));
        expect(file.afterRedacted, isNot(contains('oauth-secret-access')));
        expect(file.afterRedacted, isNot(contains('gw-secret-token-9999')));
      }
      expect(plan.files[1].afterRedacted, contains('<preserved-oauth-tokens>'));

      await integrator.apply(plan);

      final writtenToml = await configFile.readAsString();
      expect(writtenToml, contains('# user comment'));
      expect(writtenToml, contains('approval_policy = "on-request"'));
      expect(writtenToml, contains('[mcp_servers.ackrun]'));
      expect(writtenToml, contains('model_provider = "ackwrap_gateway"'));
      expect(writtenToml, contains('model = "gpt-5-codex"'));
      expect(writtenToml, contains('[model_providers.ackwrap_gateway]'));
      expect(writtenToml, contains('base_url = "http://127.0.0.1:3426/v1"'));

      final writtenAuth = jsonDecode(await authFile.readAsString()) as Map;
      expect(writtenAuth['OPENAI_API_KEY'], 'gw-secret-token-9999');
      expect((writtenAuth['tokens'] as Map)['access_token'], 'oauth-secret-access');

      final afterGateway = await integrator.inspect(AiCliClient.codex, gatewayPort: 3426);
      expect(afterGateway.detectedMode, AiClientDetectedMode.gateway);
      expect(afterGateway.managedByAckwrap, isTrue);
      expect(afterGateway.hasBackup, isTrue);
      expect(afterGateway.dependsOnGateway(3426), isTrue);
      expect(await integrator.dependentClients(3426), [AiCliClient.codex]);

      // Switch to official mode while preserving OAuth tokens.
      final officialPlan = await integrator.preview(
        const AiClientApplyRequest(
          client: AiCliClient.codex,
          mode: AiClientMode.official,
        ),
      );
      expect(officialPlan.canApply, isTrue);
      await integrator.apply(officialPlan);
      final afterOfficial = await integrator.inspect(AiCliClient.codex, gatewayPort: 3426);
      expect(afterOfficial.detectedMode, AiClientDetectedMode.official);
      expect(afterOfficial.dependsOnGateway(3426), isFalse);
      final officialAuth = jsonDecode(await authFile.readAsString()) as Map;
      expect(officialAuth.containsKey('OPENAI_API_KEY'), isFalse);
      expect((officialAuth['tokens'] as Map)['access_token'], 'oauth-secret-access');

      // Restore original snapshot cleanly.
      final restored = await integrator.restore(AiCliClient.codex);
      expect(restored, isTrue);
      expect(await configFile.readAsString(), originalToml);
      expect(await authFile.readAsString(), '$originalAuth\n');
      final afterRestore = await integrator.inspect(AiCliClient.codex, gatewayPort: 3426);
      expect(afterRestore.hasBackup, isFalse);
    });

    test('detects optimistic concurrency conflict between preview and apply', () async {
      final configFile = homeFile('.codex/config.toml');
      await configFile.parent.create(recursive: true);
      await configFile.writeAsString('model = "alpha"\n');

      final plan = await integrator.preview(
        const AiClientApplyRequest(
          client: AiCliClient.codex,
          mode: AiClientMode.direct,
          baseUrl: 'https://api.example.invalid/v1',
          apiKey: 'direct-secret-123456789',
        ),
      );
      expect(plan.canApply, isTrue);

      // External modification after preview.
      await configFile.writeAsString('model = "external-edit"\n');

      await expectLater(
        integrator.apply(plan),
        throwsA(
          isA<AiClientConflictException>().having(
            (e) => e.code,
            'code',
            AiClientConflictCode.changedSincePreview,
          ),
        ),
      );
      expect(await configFile.readAsString(), 'model = "external-edit"\n');
    });

    test('restore refuses to overwrite external edits unless forced', () async {
      final plan = await integrator.preview(
        const AiClientApplyRequest(
          client: AiCliClient.codex,
          mode: AiClientMode.direct,
          baseUrl: 'https://api.example.invalid/v1',
          apiKey: 'direct-secret-123456789',
        ),
      );
      await integrator.apply(plan);
      final configFile = homeFile('.codex/config.toml');
      expect(configFile.existsSync(), isTrue);

      await configFile.writeAsString('${await configFile.readAsString()}\n# manual tweak\n');

      await expectLater(
        integrator.restore(AiCliClient.codex),
        throwsA(
          isA<AiClientConflictException>().having(
            (e) => e.code,
            'code',
            AiClientConflictCode.modifiedExternally,
          ),
        ),
      );
      expect(configFile.existsSync(), isTrue);

      // Explicit forced restore deletes files that did not exist originally.
      final restored = await integrator.restore(AiCliClient.codex, force: true);
      expect(restored, isTrue);
      expect(configFile.existsSync(), isFalse);
      expect(homeFile('.codex/auth.json').existsSync(), isFalse);
    });

    test('leaves legacy ackwrap_profile untouched unless explicitly cleaned up', () async {
      final configFile = homeFile('.codex/config.toml');
      final legacyBak = homeFile('.codex/config.toml.ackwrap.baseline.bak');
      await configFile.parent.create(recursive: true);
      await configFile.writeAsString(
        'model_provider = "ackwrap_profile"\n\n'
        '[model_providers.ackwrap_profile]\n'
        'name = "Legacy"\n'
        'base_url = "https://legacy.invalid/v1"\n',
      );
      await legacyBak.writeAsString('legacy-backup');

      final status = await integrator.inspect(AiCliClient.codex);
      expect(status.hasLegacyConfig, isTrue);
      expect(status.detectedMode, AiClientDetectedMode.legacy);

      // Applying gateway mode leaves legacy section and legacy backup untouched.
      final gwPlan = await integrator.preview(
        const AiClientApplyRequest(
          client: AiCliClient.codex,
          mode: AiClientMode.gateway,
          gatewayRunning: true,
          gatewayProtocol: 'openai',
          gatewayPort: 3426,
          gatewayAccessKey: 'gw-secret-key-1234',
        ),
      );
      expect(gwPlan.conflicts, contains(AiClientConflictKind.legacyConfigDetected));
      expect(gwPlan.conflicts, contains(AiClientConflictKind.existingCustomConfig));
      await integrator.apply(gwPlan);
      expect(await configFile.readAsString(), contains('[model_providers.ackwrap_profile]'));
      expect(await legacyBak.readAsString(), 'legacy-backup');

      // Explicit cleanup removes only ackwrap_profile and preserves legacy backup.
      final cleanupPlan = await integrator.previewLegacyCodexCleanup();
      expect(cleanupPlan.canApply, isTrue);
      expect(cleanupPlan.hasChanges, isTrue);
      await integrator.apply(cleanupPlan);
      expect(await configFile.readAsString(), isNot(contains('[model_providers.ackwrap_profile]')));
      expect(await configFile.readAsString(), contains('[model_providers.ackwrap_gateway]'));
      expect(await legacyBak.readAsString(), 'legacy-backup');
    });
  });

  group('Claude Code integration', () {
    test('gateway, direct and official modes preserve unrelated settings and OAuth file', () async {
      final settingsFile = homeFile('.claude/settings.json');
      final oauthFile = homeFile('.claude.json');
      await settingsFile.parent.create(recursive: true);
      await oauthFile.writeAsString(jsonEncode({'oauthAccount': {'emailAddress': 'user@example.invalid'}}));
      await settingsFile.writeAsString(
        const JsonEncoder.withIndent('  ').convert({
          'permissions': {'allow': ['Read']},
          'env': {'EXISTING_FLAG': '1'},
        }),
      );

      // Unknown gateway protocol still blocks apply.
      final unknownMismatch = await integrator.preview(
        const AiClientApplyRequest(
          client: AiCliClient.codex,
          mode: AiClientMode.gateway,
          gatewayRunning: true,
          gatewayProtocol: 'unknown',
          gatewayPort: 3426,
          gatewayAccessKey: 'gw-token',
        ),
      );
      expect(unknownMismatch.canApply, isFalse);
      expect(unknownMismatch.blockingIssue, AiClientConflictKind.protocolMismatch);

      // Codex supports Anthropic gateways via Responses -> Messages translation.
      final codexAnthropic = await integrator.preview(
        const AiClientApplyRequest(
          client: AiCliClient.codex,
          mode: AiClientMode.gateway,
          gatewayRunning: true,
          gatewayProtocol: 'anthropic',
          gatewayPort: 3426,
          gatewayAccessKey: 'gw-token-anthropic',
        ),
      );
      expect(codexAnthropic.canApply, isTrue);
      expect(codexAnthropic.targetBaseUrl, 'http://127.0.0.1:3426/v1');

      // Claude Code supports OpenAI-compatible gateways via Messages -> Chat translation.
      final translatedOpenAI = await integrator.preview(
        const AiClientApplyRequest(
          client: AiCliClient.claudeCode,
          mode: AiClientMode.gateway,
          gatewayRunning: true,
          gatewayProtocol: 'openai',
          gatewayPort: 3426,
          gatewayAccessKey: 'gw-token-openai',
        ),
      );
      expect(translatedOpenAI.canApply, isTrue);
      expect(translatedOpenAI.targetBaseUrl, 'http://127.0.0.1:3426');

      // Missing key blocks apply.
      final missingKey = await integrator.preview(
        const AiClientApplyRequest(
          client: AiCliClient.claudeCode,
          mode: AiClientMode.gateway,
          gatewayRunning: true,
          gatewayProtocol: 'anthropic',
          gatewayPort: 3426,
        ),
      );
      expect(missingKey.canApply, isFalse);
      expect(missingKey.blockingIssue, AiClientConflictKind.missingGatewayKey);

      // Matching Anthropic gateway applies cleanly.
      final gwPlan = await integrator.preview(
        const AiClientApplyRequest(
          client: AiCliClient.claudeCode,
          mode: AiClientMode.gateway,
          model: 'claude-sonnet-4-5',
          gatewayRunning: true,
          gatewayProtocol: 'anthropic',
          gatewayPort: 3426,
          gatewayAccessKey: 'anthropic-gw-secret-key',
        ),
      );
      expect(gwPlan.canApply, isTrue);
      expect(gwPlan.preservesOfficialOAuth, isTrue);
      expect(gwPlan.files.single.afterRedacted, isNot(contains('anthropic-gw-secret-key')));
      await integrator.apply(gwPlan);

      final decoded = jsonDecode(await settingsFile.readAsString()) as Map;
      expect((decoded['permissions'] as Map)['allow'], ['Read']);
      final env = decoded['env'] as Map;
      expect(env['EXISTING_FLAG'], '1');
      expect(env['ANTHROPIC_BASE_URL'], 'http://127.0.0.1:3426');
      expect(env['ANTHROPIC_AUTH_TOKEN'], 'anthropic-gw-secret-key');
      expect(env['ANTHROPIC_MODEL'], 'claude-sonnet-4-5');

      final status = await integrator.inspect(AiCliClient.claudeCode, gatewayPort: 3426);
      expect(status.detectedMode, AiClientDetectedMode.gateway);
      expect(status.dependsOnGateway(3426), isTrue);
      expect(status.hasOfficialOAuth, isTrue);

      // Official mode removes only Anthropic overrides and leaves unrelated env + .claude.json intact.
      final offPlan = await integrator.preview(
        const AiClientApplyRequest(
          client: AiCliClient.claudeCode,
          mode: AiClientMode.official,
        ),
      );
      await integrator.apply(offPlan);
      final afterOff = jsonDecode(await settingsFile.readAsString()) as Map;
      expect((afterOff['env'] as Map)['EXISTING_FLAG'], '1');
      expect((afterOff['env'] as Map).containsKey('ANTHROPIC_BASE_URL'), isFalse);
      expect((afterOff['env'] as Map).containsKey('ANTHROPIC_AUTH_TOKEN'), isFalse);
      expect(oauthFile.existsSync(), isTrue);
    });

    test('official mode on absent config does not create empty files', () async {
      final plan = await integrator.preview(
        const AiClientApplyRequest(
          client: AiCliClient.claudeCode,
          mode: AiClientMode.official,
        ),
      );
      expect(plan.canApply, isTrue);
      expect(plan.hasChanges, isFalse);
      await integrator.apply(plan);
      expect(homeFile('.claude/settings.json').existsSync(), isFalse);
    });

    test('rejects insecure plaintext non-loopback direct URL', () async {
      await expectLater(
        integrator.preview(
          const AiClientApplyRequest(
            client: AiCliClient.claudeCode,
            mode: AiClientMode.direct,
            baseUrl: 'http://remote.example.invalid',
            apiKey: 'secret-123',
          ),
        ),
        throwsFormatException,
      );
    });
  });

  group('Antigravity CLI and OpenCode integration', () {
    test(
      'Antigravity uses a managed launch and never changes Google settings',
      () async {
        final settings = homeFile('.gemini/antigravity-cli/settings.json');
        await settings.parent.create(recursive: true);
        const existing = '{"model":"existing","other":true}';
        await settings.writeAsString(existing);
        final legacy = homeFile('.gemini/.env');
        await legacy.writeAsString('GEMINI_MODEL=obsolete');
        final client = AiCliClient.antigravity;
        expect(client.id, 'agy');
        final initial = await integrator.inspect(client, gatewayPort: 3426);
        expect(initial.detectedMode, AiClientDetectedMode.official);
        expect(initial.activeModel, 'existing');
        final plan = await integrator.preview(
          AiClientApplyRequest(
            client: client,
            mode: AiClientMode.gateway,
            model: 'gemini-2.5-pro',
            gatewayRunning: true,
            gatewayProtocol: 'openai',
            gatewayPort: 3426,
            gatewayAccessKey: 'fixture-credential',
          ),
        );
        expect(plan.canApply, isTrue);
        expect(
          plan.files.single.afterRedacted,
          isNot(contains('fixture-credential')),
        );
        await integrator.applyTogether([plan], gatewayInstance: 'start-1');
        final envFile = homeFile('.gemini/antigravity-cli/ackwrap-launch.env');
        final written = await envFile.readAsString();
        expect(
          written,
          contains('GOOGLE_GEMINI_BASE_URL=http://127.0.0.1:3426/agy'),
        );
        expect(written, contains('GEMINI_API_KEY=fixture-credential'));
        final after = await integrator.inspect(client, gatewayPort: 3426);
        expect(after.activeModel, 'gemini-2.5-pro');
        expect(after.dependsOnGateway(3426), isTrue);
        expect(integrator.matchesGateway(client, 'start-1'), isTrue);
        expect(integrator.matchesGateway(client, 'start-2'), isFalse);
        await integrator.apply(
          await integrator.preview(
            AiClientApplyRequest(client: client, mode: AiClientMode.official),
          ),
        );
        expect((await integrator.inspect(client)).activeModel, 'existing');
        expect(
          envFile.readAsStringSync(),
          isNot(contains('fixture-credential')),
        );
        expect(await integrator.restore(client), isTrue);
        expect(envFile.existsSync(), isFalse);
        expect(settings.readAsStringSync(), existing);
        expect(legacy.readAsStringSync(), 'GEMINI_MODEL=obsolete');
      },
    );

    test('OpenCode preserves unrelated providers, masks preview and restores cleanly', () async {
      final cfgFile = homeFile('.config/opencode/opencode.json');
      await cfgFile.parent.create(recursive: true);
      final orig = '${const JsonEncoder.withIndent('  ').convert({
        'theme': 'dark',
        'provider': {'existing': {'name': 'KeepMe'}},
      })}\n';
      await cfgFile.writeAsString(orig);

      final plan = await integrator.preview(
        const AiClientApplyRequest(
          client: AiCliClient.openCode,
          mode: AiClientMode.gateway,
          model: 'gpt-5',
          gatewayRunning: true,
          gatewayProtocol: 'gemini',
          gatewayPort: 3426,
          gatewayAccessKey: 'opencode-gw-secret-key',
        ),
      );
      expect(plan.canApply, isTrue);
      expect(plan.files.single.afterRedacted, isNot(contains('opencode-gw-secret-key')));
      await integrator.apply(plan);

      final decoded = jsonDecode(await cfgFile.readAsString()) as Map;
      expect(decoded['theme'], 'dark');
      expect((decoded['provider'] as Map)['existing'], isNotNull);
      expect(decoded['model'], 'ackwrap_gateway/gpt-5');

      final after = await integrator.inspect(AiCliClient.openCode, gatewayPort: 3426);
      expect(after.detectedMode, AiClientDetectedMode.gateway);
      expect(after.dependsOnGateway(3426), isTrue);

      expect(await integrator.restore(AiCliClient.openCode), isTrue);
      expect(await cfgFile.readAsString(), orig);
    });
  });

  group('Phase 2: reasoning effort, Claude slots and binary detection', () {
    test('Codex writes and clears model_reasoning_effort cleanly', () async {
      final plan = await integrator.preview(
        const AiClientApplyRequest(
          client: AiCliClient.codex,
          mode: AiClientMode.gateway,
          model: 'gpt-5',
          reasoningEffort: 'xhigh',
          gatewayRunning: true,
          gatewayProtocol: 'openai',
          gatewayPort: 3426,
          gatewayAccessKey: 'codex-effort-key',
        ),
      );
      expect(plan.canApply, isTrue);
      await integrator.apply(plan);

      final after = await integrator.inspect(AiCliClient.codex, gatewayPort: 3426);
      expect(after.reasoningEffort, 'xhigh');

      final offPlan = await integrator.preview(
        const AiClientApplyRequest(
          client: AiCliClient.codex,
          mode: AiClientMode.official,
        ),
      );
      await integrator.apply(offPlan);
      final afterOff = await integrator.inspect(AiCliClient.codex, gatewayPort: 3426);
      expect(afterOff.reasoningEffort, isEmpty);
    });

    test('Claude Code maps Opus/Sonnet/Haiku slots, effort, and reports binary probe', () async {
      final probed = AiClientIntegrator(
        homeDirectoryOverride: integrator.homeDirectoryOverride,
        binaryProbe: (c) async => (
          installed: c == AiCliClient.claudeCode,
          version: c == AiCliClient.claudeCode ? 'claude 2.1.0' : '',
        ),
      );
      final plan = await probed.preview(
        const AiClientApplyRequest(
          client: AiCliClient.claudeCode,
          mode: AiClientMode.gateway,
          model: 'claude-sonnet-4-5',
          reasoningEffort: 'high',
          slotModels: {
            'opus': 'claude-opus-4-1',
            'sonnet': 'claude-sonnet-4-5',
            'haiku': 'claude-haiku-4-5',
          },
          gatewayRunning: true,
          gatewayProtocol: 'anthropic',
          gatewayPort: 3426,
          gatewayAccessKey: 'claude-slots-key',
        ),
      );
      await probed.apply(plan);

      final status = await probed.inspect(AiCliClient.claudeCode, gatewayPort: 3426);
      expect(status.installed, isTrue);
      expect(status.version, 'claude 2.1.0');
      expect(status.reasoningEffort, 'high');
      expect(status.slotModels['opus'], 'claude-opus-4-1');
      expect(status.slotModels['sonnet'], 'claude-sonnet-4-5');
      expect(status.slotModels['haiku'], 'claude-haiku-4-5');
    });
  });
}
