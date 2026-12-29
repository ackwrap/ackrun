import 'dart:convert';
import 'dart:io';

import 'package:ackwrap_desktop/ai_workbench/ai_client_environment.dart';
import 'package:ackwrap_desktop/ai_workbench/ai_client_integrator.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Grok requires a program and reads only local model defaults', () async {
    final home = await Directory.systemTemp.createTemp('grok-cli-');
    addTearDown(() => home.delete(recursive: true));
    final client = AiClientIntegrator(homeDirectoryOverride: home);
    final config = File('${home.path}/.grok/config.toml');
    await config.parent.create(recursive: true);
    const text =
        '[models]\ndefault = "grok-4.7"\ndefault_reasoning_effort = "medium"\n';
    await config.writeAsString(text);
    expect((await client.inspectWorkbench(native: true)).$2, isNull);
    final bin = await Directory('${home.path}/.local/bin')
        .create(recursive: true);
    if (Platform.isWindows) {
      await File('${bin.path}/grok.exe').create();
    } else {
      await Link('${bin.path}/grok').create(Platform.resolvedExecutable);
    }
    expect((await client.inspectWorkbench(native: true)).$2, (
      model: 'grok-4.7',
      effort: 'medium',
    ));
    expect((await client.inspectWorkbench(native: false)).$2, isNull);
    expect(await config.readAsString(), text);
    await config.writeAsString('[');
    expect((await client.inspectWorkbench(native: true)).$2, (
      model: '',
      effort: '',
    ));
  });

  test('Antigravity override is scoped to a managed project launch', () {
    const request = AiProjectLaunch(
      environment: 'native',
      directory: r'C:\work\demo',
      executable: r'C:\tools\agy.exe',
      client: AiCliClient.antigravity,
      agyModel: 'test-model',
      model: 'ackwrap-project-demo',
    );
    expect(request.arguments.first, '--settings');
    final settings = jsonDecode(request.arguments[1]);
    expect(settings['modelProvider'], 'gemini');
    expect(
      settings['customModelsConfig']['customModels']['ackwrap-project-demo']['modelName'],
      'ackwrap-project-demo',
    );
    expect(request.arguments.last, 'ackwrap-project-demo');
    expect(request.windowsArguments().last, contains('ackwrap-launch.env'));
    expect(request.posixCommand, contains('/bin/sh'));
    const official = AiProjectLaunch(
      environment: 'native',
      directory: '/tmp/project',
      executable: '/usr/bin/agy',
      client: AiCliClient.antigravity,
    );
    expect(official.arguments, isEmpty);
    expect(official.posixCommand, ['/usr/bin/agy']);
  });

  test(
    'Manual WSL inventory accepts UTF-16LE or UTF-8, removing invalid names',
    () {
      const text = 'Ubuntu 24.04\r\nDebian\r\nDebian\r\n--exec\r\n../bad\r\n';
      for (final data in [
        [
          255,
          254,
          for (final c in text.codeUnits) ...[c, 0],
        ],
        utf8.encode(text),
      ]) {
        expect(AiClientPlatform.parseDistributions(data), [
          'Debian',
          'Ubuntu 24.04',
        ]);
      }
      expect(AiClientPlatform.parseDistributions([]), isEmpty);
    },
  );

  test('Resume arguments require the right client ID and project model', () {
    const uuid = '20262026-0000-4000-b000-000000000007';
    const alias = 'ackwrap-project-test';
    List<String> args(AiCliClient client, String id, {String model = alias}) =>
        AiProjectLaunch(
          environment: 'native',
          directory: '/demo',
          executable: '/usr/bin/demo',
          client: client,
          resumeID: id,
          model: model,
        ).arguments;
    expect(args(AiCliClient.codex, uuid), ['resume', uuid, '--model', alias]);
    expect(args(AiCliClient.claudeCode, uuid), [
      '--resume',
      uuid,
      '--model',
      alias,
    ]);
    expect(args(AiCliClient.openCode, 'ses_aAbBcCdD'), [
      '--session',
      'ses_aAbBcCdD',
      '--model',
      '${AiClientIntegrator.managedCodexProvider}/$alias',
    ]);
    for (final client in AiCliClient.values) {
      for (final invalid in [
        '--last',
        'a',
        '$uuid;exit',
        'ses_aAbBcCdD /tmp',
      ]) {
        expect(() => args(client, invalid), throwsFormatException);
      }
    }
    expect(
      () => args(AiCliClient.codex, uuid, model: ''),
      throwsFormatException,
    );
    expect(() => args(AiCliClient.antigravity, uuid), throwsFormatException);
    expect(() => args(AiCliClient.openCode, uuid), throwsFormatException);
    expect(
      () => args(AiCliClient.claudeCode, 'ses_aAbBcCdD'),
      throwsFormatException,
    );
  });

  test('Windows launches keep working directories out of shell arguments', () {
    const dir = r"C:\work\my & test's project";
    const request = AiProjectLaunch(
      environment: 'native',
      directory: dir,
      executable: r"C:\My Tools\user's\codex.cmd",
      client: AiCliClient.codex,
      model: 'ackwrap-project-test',
      effort: 'high',
    );
    final args = request.windowsArguments();
    expect(args[args.indexOf('--startingDirectory') + 1], dir);
    expect(args.last, isNot(contains(dir)));
    expect(args.last, contains("user''s"));
    expect(request.arguments, [
      '--model',
      'ackwrap-project-test',
      '-c',
      'model_reasoning_effort=high',
    ]);
    for (final invalid in [
      'folder',
      r'\\server\folder',
      r'C:\folder; new-tab',
      'C:\\name\n',
    ]) {
      expect(
        AiProjectLaunch.validDirectory('native', invalid, windows: true),
        isFalse,
      );
    }
    expect(
      () => const AiProjectLaunch(
        environment: 'native',
        directory: dir,
        executable: r'C:\tools\codex.exe',
        client: AiCliClient.codex,
        model: 'ackwrap-project-a;exit',
      ).windowsArguments(),
      throwsFormatException,
    );
  });

  test(
    'WSL command, client arguments, and OpenCode provider overlay are scoped',
    () {
      for (final client in AiCliClient.values) {
        final request = AiProjectLaunch(
          environment: 'wsl:Demo Linux',
          directory: '/work/my project',
          client: client,
          executable: '/usr/bin/${client.id}',
          model: 'ackwrap-project-demo',
          effort: client == AiCliClient.claudeCode ? 'medium' : '',
        );
        final args = request.windowsArguments();
        expect(
          args,
          containsAllInOrder([
            '--distribution',
            'Demo Linux',
            '--cd',
            '/work/my project',
            '--exec',
            '/usr/bin/${client.id}',
            '--model',
          ]),
        );
        if (client == AiCliClient.claudeCode) {
          expect(args, containsAllInOrder(['--effort', 'medium']));
        }
        if (client == AiCliClient.openCode) {
          expect(args.last, 'ackwrap_gateway/ackwrap-project-demo');
          expect(
            jsonDecode(
              request.openCodeConfig!,
            )['provider']['ackwrap_gateway']['models'],
            contains('ackwrap-project-demo'),
          );
        } else {
          expect(request.openCodeConfig, isNull);
        }
      }
      expect(
        () => const AiProjectLaunch(
          environment: 'wsl:--exec',
          directory: '/demo',
          client: AiCliClient.antigravity,
          executable: '/usr/bin/agy',
        ).windowsArguments(),
        throwsFormatException,
      );
    },
  );

  test('All four clients isolate previews, managed checks and backups by environment', () async {
    final root = await Directory.systemTemp.createTemp('project_env_');
    addTearDown(() => root.delete(recursive: true));
    final native = AiClientIntegrator(
      homeDirectoryOverride: await Directory('${root.path}/native').create(),
    );
    final wsl = AiClientIntegrator(
      homeDirectoryOverride: await Directory('${root.path}/wsl').create(),
      inspectBinary: (c) async =>
          (installed: true, version: 'fixture', path: '/usr/bin/${c.id}'),
    );
    final statuses = await wsl.inspectAll();
    for (final s in statuses) {
      expect(s.executablePath, '/usr/bin/${s.client.id}');
      final req = AiClientApplyRequest(
        client: s.client,
        mode: AiClientMode.gateway,
        model: 'demo',
        gatewayRunning: true,
        gatewayPort: 3426,
        gatewayProtocol: 'openai',
        gatewayAccessKey: 'fixture-only',
      );
      final plan = await wsl.preview(req);
      expect(plan.canApply, isTrue);
      await expectLater(
        native.apply(plan),
        throwsA(isA<AiClientConflictException>()),
      );
      expect(File(s.configPath).existsSync(), isFalse);
      await native.apply(await native.preview(req));
      await wsl.apply(plan);
      expect(wsl.matchesManagedFiles(s.client), isTrue);
      expect(await native.restore(s.client), isTrue);
      expect(wsl.matchesManagedFiles(s.client), isTrue);
      expect(native.matchesManagedFiles(s.client), isNull);
      final f = File((await wsl.inspect(s.client)).configPath);
      final original = await f.readAsString();
      await f.writeAsString('$original\n');
      expect(wsl.matchesManagedFiles(s.client), isFalse);
      await expectLater(
        wsl.restore(s.client),
        throwsA(isA<AiClientConflictException>()),
      );
      await f.writeAsString(original);
      expect(await wsl.restore(s.client), isTrue);
      expect(await f.exists(), isFalse);
    }
  });
}
