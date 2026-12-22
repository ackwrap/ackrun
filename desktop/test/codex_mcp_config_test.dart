import 'dart:io';

import 'package:ackwrap_desktop/mcp_client_installer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Codex shared configuration', () {
    const format = McpClientFormat.codex;
    late McpClientInstaller installer;
    late File config;

    setUp(() async {
      final home = await Directory.systemTemp.createTemp('ackwrap_codex_');
      addTearDown(() => home.delete(recursive: true));
      installer = McpClientInstaller(homeDirectoryOverride: home);
      config = installer.resolveConfigFile(format)!;
      await config.parent.create(recursive: true);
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
      await install();
      expect(
        await File('${config.path}.ackwrap.bak').readAsString(),
        isNot(contains('fixture-old')),
      );
      final result = await config.readAsString();
      expect(result, contains('$example$other'));
      expect(result, isNot(contains('old-server')));
      expect(result, contains('old-provider'));
      expect(result, contains('fixture-new'));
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
          await expectLater(install(), throwsFormatException);
          expect(config.parent.listSync().single.path, config.path);
          expect(await config.readAsString(), bad);
        }
      },
    );
  });
}
