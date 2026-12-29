import 'dart:io';

import 'package:ackwrap_desktop/ai_workbench/ai_client_environment.dart';
import 'package:ackwrap_desktop/ai_workbench/ai_client_integrator.dart';
import 'package:ackwrap_desktop/ai_workbench/ai_windows_cli.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Windows CLI discovery', () {
    late Directory root;
    late String home;
    setUp(() {
      root = Directory.systemTemp.createTempSync('ackwrap-cli-');
      home = root.path;
    });
    tearDown(() => root.deleteSync(recursive: true));
    String place(String relative) {
      final file = File('$home\\$relative');
      file.createSync(recursive: true);
      return file.path;
    }

    test(
      'Scoop npm shims work without a Node PATH entry or .CMD in PATHEXT',
      () async {
        const bin = r'Scoop\apps\nodejs\current\bin';
        final env = {
          'Path': '$home\\agy\\bin',
          'PATHEXT': '.EXE',
          'SCOOP': '$home\\Scoop',
        };
        final agy = place(r'agy\bin\agy.exe');
        final search = WindowsCliSearch(env, '');
        expect(await search.find('agy'), agy);
        for (final client in [AiCliClient.codex, AiCliClient.openCode]) {
          final name = '$bin\\${client.id}';
          place(name);
          place('$name.ps1');
          expect(await search.find(client.id), isNull);
          final cmd = place('$name.cmd');
          final path = await search.find(client.id);
          expect(path, cmd);
          AiProjectLaunch(
            environment: 'native',
            directory: home,
            client: client,
            executable: path!,
          ).validate(windows: true);
          File(cmd).deleteSync();
          expect(await search.find(client.id), isNull);
        }
      },
    );

    test(
      'rescan reads the new login PATH and keeps executable precedence',
      () async {
        final env = {'PATH': '$home\\old'};
        final fresh = place(r'工具 New\codex.cmd');
        expect(await WindowsCliSearch(env, '').find('codex'), isNull);
        final search = WindowsCliSearch(
          env,
          ' ; "$home\\工具 New\\";$home\\工具 New;',
        );
        expect(await search.find('codex'), fresh);
        final exe = place(r'工具 New\codex.exe');
        expect(await search.find('codex'), exe);
        final first = place(r'old\codex.bat');
        expect(await search.find('codex'), first);
      },
    );

    test('Scoop finds persisted npm commands without the current link', () async {
      final codex = place(r'Scoop\persist\nodejs\bin\codex.cmd');
      final opencode = place(r'Scoop\persist\nodejs-lts\bin\opencode.cmd');
      for (final saved in [
        '$home\\Scoop\\shims',
        '$home\\Scoop\\apps\\nodejs\\current\\bin;'
            '$home\\Scoop\\apps\\nodejs-lts\\current',
      ]) {
        final search = WindowsCliSearch({'PATH': '$home\\old'}, saved);
        expect(await search.find('codex'), codex);
        expect(await search.find('opencode'), opencode);
      }
    });

    test('npm native executables back up missing command shims', () async {
      const prefix = r'Scoop\persist\nodejs\bin';
      const modules = '$prefix\\node_modules';
      final codex = place(
        '$modules\\@openai\\codex\\node_modules\\@openai\\codex-win32-x64'
        r'\vendor\x86_64-pc-windows-msvc\bin\codex.exe',
      );
      final opencode = place('$modules\\@opencode\\cli\\bin\\opencode.exe');
      final search = WindowsCliSearch({'SCOOP': '$home\\Scoop'}, '');
      expect(await search.find('codex'), codex);
      expect(await search.find('opencode'), opencode);
      expect(
        await search.npmExecutable('codex', shim: '$home\\$prefix\\codex.cmd'),
        codex,
      );
      expect(
        await search.npmExecutable('codex', shim: '$home\\other\\codex.cmd'),
        isNull,
      );
      final cmd = place('$prefix\\opencode.cmd');
      expect(await search.find('opencode'), cmd);
      File(cmd).deleteSync();
      File(opencode).deleteSync();
      expect(await search.find('opencode'), isNull);
      // A project on PATH is not a trusted npm installation prefix.
      expect(
        await WindowsCliSearch({'PATH': '$home\\$prefix'}, '').find('codex'),
        isNull,
      );
    });

    test(
      'configuration files and directories do not count as programs',
      () async {
        place(r'.codex\config.toml');
        place(r'.config\opencode\opencode.json');
        Directory('$home\\bin\\codex.exe').createSync(recursive: true);
        final search = WindowsCliSearch({
          'USERPROFILE': home,
          'PATH': '.;$home\\bin',
        }, '');
        expect(await search.find('codex'), isNull);
        expect(await search.find('opencode'), isNull);
      },
    );

    test('standard user package manager directories are fallbacks', () async {
      final search = WindowsCliSearch({
        'APPDATA': '$home\\Roaming',
        'LOCALAPPDATA': '$home\\Local',
        'PNPM_HOME': '$home\\pnpm',
        'BUN_INSTALL': '$home\\bun',
      }, '');
      for (final entry in {
        'opencode': r'Roaming\npm\opencode.cmd',
        'claude': r'pnpm\bin\claude.exe',
        'copilot': r'bun\bin\copilot.exe',
        'agy': r'Local\agy\bin\agy.exe',
        'codex': r'Local\Volta\bin\codex.exe',
      }.entries) {
        final path = place(entry.value);
        expect(await search.find(entry.key), path);
      }
    });
  }, skip: !Platform.isWindows);
}
