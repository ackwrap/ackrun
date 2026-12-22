import 'dart:convert';
import 'dart:io';

import 'package:ackwrap_desktop/ai_workbench/ai_local_sessions.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
}
