import 'dart:io';

import 'package:ackwrap_desktop/ai_workbench/ai_client_integrator.dart';
import 'package:ackwrap_desktop/ai_workbench/jsonc_editor.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Phase 16: JSONC lossless editor', () {
    test('preserves line comments, block comments, URLs, and 4-space indent', () {
      const original = '''
// Top user comment about https://example.com
{
    /* Multi-line block comment
       about custom settings */
    "theme": "dark", // keep inline comment
    "endpoint": "https://api.example.com/v1",
    "model": "old-model",
}
''';
      final parsed = JsoncEditor.parseObjectOrEmpty(original);
      expect(parsed['theme'], 'dark');
      expect(parsed['endpoint'], 'https://api.example.com/v1');

      final patched = JsoncEditor.patchTopLevel(
        original,
        {'model': 'new-model', 'apiKey': 'sk-test-123'},
      );
      expect(patched, contains('// Top user comment about https://example.com'));
      expect(patched, contains('/* Multi-line block comment'));
      expect(patched, contains('// keep inline comment'));
      expect(patched, contains('    "theme": "dark"'));

      final reparsed = JsoncEditor.parseObjectOrEmpty(patched);
      expect(reparsed['model'], 'new-model');
      expect(reparsed['apiKey'], 'sk-test-123');
      expect(reparsed['endpoint'], 'https://api.example.com/v1');

      final removed = JsoncEditor.patchTopLevel(
        patched,
        const {},
        removeKeys: {'apiKey', 'model'},
      );
      expect(removed, contains('// Top user comment about https://example.com'));
      final reparsed2 = JsoncEditor.parseObjectOrEmpty(removed);
      expect(reparsed2.containsKey('apiKey'), isFalse);
      expect(reparsed2.containsKey('model'), isFalse);
      expect(reparsed2['theme'], 'dark');
    });
  });

  group('Phase 16: Claude Desktop, Cursor CLI, Copilot CLI & OpenCode JSONC', () {
    test('OpenCode .jsonc preserves comments across apply and restore', () async {
      final home = Directory.systemTemp.createTempSync('ackwrap_p16_oc_');
      addTearDown(() => home.deleteSync(recursive: true));
      final sep = Platform.pathSeparator;
      final ocFile = File(
        '${home.path}$sep.config${sep}opencode${sep}opencode.jsonc',
      );
      ocFile.parent.createSync(recursive: true);
      ocFile.writeAsStringSync('''
// User OpenCode JSONC config
{
  "theme": "solarized", // keep me
  "model": "openai/gpt-4o"
}
''');

      final integrator = AiClientIntegrator(homeDirectoryOverride: home);
      final plan = await integrator.preview(
        const AiClientApplyRequest(
          client: AiCliClient.openCode,
          mode: AiClientMode.gateway,
          gatewayRunning: true,
          gatewayPort: 3426,
          gatewayProtocol: 'openai',
          gatewayAccessKey: 'gw-secret-key-9999',
          model: 'gpt-5',
        ),
      );
      expect(plan.canApply, isTrue);
      expect(plan.files.single.afterRedacted, isNot(contains('gw-secret-key-9999')));
      await integrator.apply(plan);

      final written = ocFile.readAsStringSync();
      expect(written, contains('// User OpenCode JSONC config'));
      expect(written, contains('// keep me'));
      final parsed = JsoncEditor.parseObjectOrEmpty(written);
      expect(parsed['model'], 'ackwrap_gateway/gpt-5');

      expect(await integrator.restore(AiCliClient.openCode), isTrue);
      expect(ocFile.readAsStringSync(), contains('"openai/gpt-4o"'));
    });

    test('Claude Desktop, Cursor CLI, and Copilot CLI full preview/apply/restore', () async {
      final home = Directory.systemTemp.createTempSync('ackwrap_p16_clients_');
      addTearDown(() => home.deleteSync(recursive: true));
      final integrator = AiClientIntegrator(homeDirectoryOverride: home);

      for (final client in const [
        AiCliClient.claudeDesktop,
        AiCliClient.cursorCli,
        AiCliClient.copilotCli,
      ]) {
        final before = await integrator.inspect(client, gatewayPort: 3426);
        expect(before.detectedMode, AiClientDetectedMode.unconfigured);

        final plan = await integrator.preview(
          AiClientApplyRequest(
            client: client,
            mode: AiClientMode.gateway,
            gatewayRunning: true,
            gatewayPort: 3426,
            gatewayProtocol: 'openai',
            gatewayAccessKey: 'gw-token-abcdef1234',
            model: 'gpt-5',
          ),
        );
        expect(plan.canApply, isTrue);
        expect(plan.files.single.afterRedacted, isNot(contains('gw-token-abcdef1234')));
        await integrator.apply(plan);

        final after = await integrator.inspect(client, gatewayPort: 3426);
        expect(after.detectedMode, AiClientDetectedMode.gateway);
        expect(after.managedByAckwrap, isTrue);
        expect(after.activeModel, 'gpt-5');

        expect(await integrator.restore(client), isTrue);
        final restored = await integrator.inspect(client, gatewayPort: 3426);
        expect(restored.configExists, isFalse);
      }
    });
  });
}
