import 'dart:convert';
import 'dart:io';

import 'package:ackwrap_desktop/ai_workbench/ai_client_integrator.dart';
import 'package:ackwrap_desktop/codex_toml.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory home;
  late AiClientIntegrator files;
  setUp(() {
    home = Directory.systemTemp.createTempSync('ackwrap_resources_');
    addTearDown(() => home.deleteSync(recursive: true));
    files = AiClientIntegrator(homeDirectoryOverride: home);
  });
  Future<void> apply(List<AiResourcePlan> plans) =>
      files.applyResources(plans, commitWorkspace: () async {});
  AiResourcePlan preview(
    String kind,
    String? output, {
    AiCliClient client = AiCliClient.codex,
    AiResourcePlan? last,
    String? directory,
    String name = 'demo',
  }) => files.previewResource(
    client: client,
    kind: kind,
    name: name,
    output: output,
    binding: last?.change,
    directory: directory,
  );

  test(
    'Only explicit skill folders are discovered in the selected environment',
    () async {
      final env = home.createTempSync('other_');
      final project = env.createTempSync('project_');
      final wsl = AiClientIntegrator(
        homeDirectoryOverride: env,
        projectDirectory: (s) => project,
      );
      final plan = wsl.previewResource(
        client: AiCliClient.codex,
        kind: 'skill',
        name: 'demo',
        directory: '/home/user/p',
        output: 'from project',
      );
      await wsl.applyResources([plan], commitWorkspace: () async {});
      final hidden = File('${project.path}/.agents/skills/.private/SKILL.md');
      hidden.parent.createSync(recursive: true);
      hidden.writeAsStringSync('hidden');
      expect(await files.localSkills(), isEmpty);
      expect(await wsl.localSkills(), isEmpty);
      expect(
        await wsl.localSkills(
          directory: '/home/user/p',
          projectClient: 'claude',
        ),
        isEmpty,
      );
      final found = await wsl.localSkills(
        directory: '/home/user/p',
        projectClient: 'codex',
      );
      expect(found.single.name, 'demo');
      expect(found.single.read(), 'from project');
      final keep = wsl.keepEditedResource(
        client: AiCliClient.codex,
        kind: 'skill',
        name: 'demo',
        directory: '/home/user/p',
      );
      await wsl.applyResources([keep], commitWorkspace: () async {});
      expect(keep.keepLocalFile, isTrue);
      expect(found.single.read(), 'from project');
    },
  );

  test('Multi-client application rolls back on a stale revision and guards intervening edits', () async {
    final plans = [
      for (final client in AiCliClient.values)
        preview('skill', 'test\n', client: client),
    ];
    for (final plan in plans) {
      expect(File(plan.path).existsSync(), isFalse);
    }
    await expectLater(
      files.applyResources(
        plans,
        commitWorkspace: () async {
          expect(plans.every((p) => File(p.path).existsSync()), isTrue);
          throw StateError('stale');
        },
      ),
      throwsStateError,
    );
    expect(plans.every((p) => !File(p.path).existsSync()), isTrue);
    File(plans.last.path).writeAsStringSync('external');
    await expectLater(apply(plans), throwsA(isA<AiClientConflictException>()));
    expect(File(plans.first.path).existsSync(), isFalse);
    expect(File(plans.last.path).readAsStringSync(), 'external');
    expect(
      () => preview('skill', 'test\n', client: plans.last.client),
      throwsA(isA<AiClientConflictException>()),
    );
    expect(
      () => preview('agent', 'demo', name: '../other'),
      throwsFormatException,
    );
    expect(() => preview('rule', 'demo'), throwsFormatException);
  });

  test('Only the managed instructions block changes across apply, update and remove', () async {
    final dir = home.createTempSync('project');
    final file = File('${dir.path}/AGENTS.md')
      ..writeAsStringSync('local\r\nkeep');
    final plan = preview('instruction', 'one', directory: dir.path);
    expect(plan.before, isNull);
    expect(plan.after, isNot(contains('local')));
    await apply([plan]);
    file.writeAsStringSync('${file.readAsStringSync()}\r\nextra');
    final next = preview('instruction', 'two', directory: dir.path, last: plan);
    await apply([next]);
    expect(file.readAsStringSync(), contains('two'));
    final remove = preview(
      'instruction',
      null,
      directory: dir.path,
      last: next,
    );
    await apply([remove]);
    expect(file.readAsStringSync(), 'local\r\nkeep\r\nextra');
    await apply([preview('instruction', 'one', directory: dir.path)]);
    file.writeAsStringSync(
      file.readAsStringSync().replaceAll('one', 'external'),
    );
    expect(
      () => preview('instruction', null, directory: dir.path, last: plan),
      throwsA(isA<AiClientConflictException>()),
    );
    expect(file.readAsStringSync(), contains('external'));
  });

  test(
    'MCP preserves other TOML values and the gateway restore baseline',
    () async {
      final path = File('${home.path}/.codex/config.toml');
      path.parent.createSync();
      path.writeAsStringSync(
        '# local\n[mcp_servers.other]\ncommand = "other"\n',
      );
      final connect = await files.preview(
        const AiClientApplyRequest(
          client: AiCliClient.codex,
          mode: AiClientMode.gateway,
          model: 'demo',
          gatewayRunning: true,
          gatewayPort: 3426,
          gatewayProtocol: 'openai',
          gatewayAccessKey: 'fixture-only',
        ),
      );
      await files.applyTogether([connect], gatewayInstance: 'demo');
      final p = preview(
        'mcp',
        '{"command":"fixture","args":["one two","three"]}',
      );
      expect(p.after, isNot(contains('other')));
      await apply([p]);
      expect(files.matchesGateway(AiCliClient.codex, 'demo'), isTrue);
      await files.restore(AiCliClient.codex);
      final doc = CodexToml.parse(path.readAsStringSync());
      expect(doc.contains('mcp_servers', 'demo'), isTrue);
      expect(doc.contains('mcp_servers', 'other'), isTrue);
      await apply([preview('mcp', null, last: p)]);
      expect(path.readAsStringSync(), contains('# local'));
      expect(
        CodexToml.parse(path.readAsStringSync())
            .contains('mcp_servers', 'demo'),
        isFalse,
      );
    },
  );

  test(
    'MCP JSON removal leaves settings and unrelated entries untouched',
    () async {
      for (final client in [
        AiCliClient.openCode,
        AiCliClient.antigravity,
        AiCliClient.claudeCode,
      ]) {
        final group = client == AiCliClient.openCode ? 'mcp' : 'mcpServers';
        final target = File(preview('mcp', '{}', client: client).path);
        target.parent.createSync(recursive: true);
        final previous = {
          'keep': 42,
          group: {
            'other': {'url': 'https://fixture.invalid'},
          },
        };
        target.writeAsStringSync(jsonEncode(previous));
        final plan = preview(
          'mcp',
          '{"url":"https://sample.invalid"}',
          client: client,
        );
        await apply([plan]);
        expect(
          () => preview('mcp', '{}', client: client),
          throwsA(isA<AiClientConflictException>()),
        );
        await apply([preview('mcp', null, client: client, last: plan)]);
        expect(jsonDecode(target.readAsStringSync()), previous);
        target.writeAsStringSync(jsonEncode({group: []}));
        expect(
          () => preview('mcp', '{}', client: client),
          throwsA(isA<AiClientConflictException>()),
        );
      }
    },
  );

  test(
    'Project assignments and removal are isolated from global copies',
    () async {
      final dir = home.createTempSync('other_');
      final user = preview('agent', 'demo');
      final project = preview('agent', 'demo', directory: dir.path);
      await apply([user, project]);
      final edit = preview(
        'agent',
        'updated',
        directory: dir.path,
        last: project,
      );
      await apply([edit]);
      expect(File(user.path).readAsStringSync(), 'demo');
      File(edit.path).writeAsStringSync('manual');
      expect(
        () => preview('agent', null, directory: dir.path, last: edit),
        throwsA(isA<AiClientConflictException>()),
      );
      expect(
        () => preview('skill', 'test', directory: 'relative'),
        throwsA(isA<AiClientConflictException>()),
      );
    },
  );
}
