import 'dart:io';

import 'package:ackwrap_desktop/ai_workbench/ai_local_insights.dart';
import 'package:ackwrap_desktop/ai_workbench/ai_local_report.dart';
import 'package:ackwrap_desktop/ai_workbench/ai_local_sessions.dart';
import 'package:flutter_test/flutter_test.dart';

final clock = DateTime(2026, 11, 10, 14);
int ago(int days) =>
    clock.subtract(Duration(days: days)).millisecondsSinceEpoch;
AiLocalSessionEntry entry(
  String id, [
  Map<String, dynamic> extras = const {},
]) => AiLocalSessionEntry.fromJson({
  'client': 'codex',
  'session_id': id,
  'title': 'A synthetic task',
  'project_name': 'sample',
  'project_path': '/test/sample',
  'git_branch': 'work',
  'updated_at_ms': ago(0),
  'file_bytes': 128,
  'file_path': '/tmp/$id.jsonl',
  ...extras,
}, localReport: true);

void main() {
  test('reviewed prices revalue slices without changing the cached report', () {
    final original = entry('price', {
      'usage': [
        {'model': 'a', 'input_tokens': 1000000, 'cache_read_tokens': 250000},
        {'model': 'b', 'output_tokens': 500000},
      ],
    });
    final next = original.priced({
      'a': (input: 2.0, output: null, read: 0.4, write: null),
      'b': (input: null, output: 4.0, read: null, write: null),
    });
    expect(original.costKnown, isFalse);
    expect(next.estimatedCostUsd, closeTo(4.1, 0.000001));
    final summary = summarizeLocalSessions([next], days: 0);
    expect(summary.estimatedCostUsd, closeTo(4.1, 0.000001));
    expect(summary.byModel, hasLength(2));
    expect(original.priced({'a': null}), same(original));
    expect(
      original.priced({
        'a': (input: 0.0, output: 0.0, read: null, write: null),
      }),
      same(original),
    );
  });

  test(
    'A measured zero cache rate is different from missing cache metrics',
    () {
      const stats = {
        'input_tokens': 90000,
        'recent_inputs': [30000, 30000, 30000],
      };
      final unknown = entry('unknown', stats);
      final zero = entry('zero', {...stats, 'cache_reported': true});
      final results = LocalInsights.analyze(
        [unknown, zero],
        const LocalPreferences(),
        now: clock,
      );
      expect(results.pending.single.item, same(zero));
      expect(results.pending.single.signals, [LocalSignal.cache]);
    },
  );

  test(
    'Same project names and branch labels drill into only their own records',
    () {
      final first = entry('first', {
        'input_tokens': 15,
        'project_path': '/one/sample',
      });
      final second = entry('second', {
        'input_tokens': 10,
        'project_path': '/two/sample',
      });
      final summary = summarizeLocalSessions([first, second], now: clock);
      expect(summary.activeBranches, 2);
      expect(summary.activeProjects, 2);
      expect(summary.byBranch.first.members.single, same(first));
      expect(summary.byProject.last.members.single, same(second));
    },
  );

  test('future and invalid usage times do not inflate recent daily totals', () {
    final records = [
      entry('today', {'input_tokens': 6}),
      entry('tomorrow', {'input_tokens': 7, 'updated_at_ms': ago(-1)}),
      entry('invalid', {'input_tokens': 8, 'updated_at_ms': 9000000000000000}),
    ];
    expect(records.last.updatedAtMs, 0);
    final recent = summarizeLocalSessions(records, days: 1, now: clock);
    expect(recent.totalTokens, 6);
    expect(recent.undatedTokens, 8);
    expect(recent.days.single.totalTokens, 6);
    expect(
      summarizeLocalSessions(records, days: 0, now: clock).totalTokens,
      21,
    );
  });

  test('untitled and future sessions cannot label older work as duplicate', () {
    final records = [
      entry('older', {'turns': 1, 'title': '', 'updated_at_ms': ago(50)}),
      entry('newer', {'turns': 1, 'title': ''}),
      entry('old', {'turns': 1, 'updated_at_ms': ago(50)}),
      entry('future', {'turns': 1, 'updated_at_ms': ago(-1)}),
    ];
    final report = LocalInsights.analyze(
      records,
      const LocalPreferences(),
      now: clock,
    );
    for (final record in records) {
      expect(
        report.findings[record.identity]!.signals,
        isNot(contains(LocalSignal.duplicate)),
      );
    }
  });

  test('Day and model slices count a session once, exclude undated multi-day totals', () {
    final items = [
      entry('a', {
        'started_at_ms': ago(9),
        'input_tokens': 310,
        'usage': [
          {'at_ms': ago(8), 'model': 'older', 'input_tokens': 100},
          {'at_ms': ago(1), 'model': 'alpha', 'input_tokens': 50},
          {
            'at_ms': ago(0),
            'model': 'alpha',
            'input_tokens': 100,
            'estimated_cost_usd': .2,
            'cost_known': true,
          },
          {
            'at_ms': ago(0),
            'model': 'beta',
            'input_tokens': 60,
            'estimated_cost_usd': .1,
            'cost_known': true,
          },
        ],
      }),
      entry('b', {
        'started_at_ms': ago(9),
        'model': 'unknown',
        'input_tokens': 1000,
      }),
    ];
    final summary = summarizeLocalSessions(items, days: 7, now: clock);
    expect(summary.sessions, 1);
    expect(summary.pricedSessions, 1);
    expect(summary.estimatedCostUsd, closeTo(.3, .0001));
    expect(summary.byProject.single.sessions, 1);
    expect(summary.byClient.single.sessions, 1);
    expect(summary.byBranch.single.sessions, 1);
    expect(summary.byModel.first.totalTokens, 150);
    expect(summary.byModel.first.sessions, 1);
    expect(summary.byDate.first.sessions, 1);
    expect(summary.byDate.first.totalTokens, 160);
    expect(summary.totalTokens, 210);
    expect(summary.undatedTokens, 1000);
    expect(
      summarizeLocalSessions(items, days: 0, now: clock).totalTokens,
      1310,
    );
    expect(summarizeLocalSessions(items, days: 1, now: clock).totalTokens, 160);
    expect(filterLocalSessions(items, 'older').single.sessionId, 'a');
    expect(filterLocalSessions(items, '2026-11-09').single.sessionId, 'a');
  });

  test('OpenCode keeps unmatched totals out of daily and model usage', () {
    final item = entry('oc', {
      'client': 'opencode',
      'model': 'last',
      'shared_store': true,
      'started_at_ms': ago(0),
      'usage': [
        {'at_ms': 0, 'input_tokens': 9},
        {'at_ms': ago(0), 'model': 'first', 'input_tokens': 2},
        {
          'at_ms': ago(0),
          'model': 'last',
          'output_tokens': 8,
          'reasoning_tokens': 5,
        },
      ],
    });
    final all = summarizeLocalSessions([item], days: 0, now: clock);
    expect(all.totalTokens, 19);
    expect(all.undatedTokens, 9);
    expect(all.byModel.first.totalTokens, 8);
    expect(all.byDate.single.totalTokens, 10);
    final today = summarizeLocalSessions([item], days: 1, now: clock);
    expect(today.totalTokens, 10);
    expect(today.reasoningTokens, 5);
  });

  test('Advice uses a measured context, not a cumulative count, and excludes ambiguous cleanup', () {
    final records = [
      entry('huge', {'input_tokens': 3000000, 'context_window': 128000}),
      entry('now', {
        'context_window': 100000,
        'last_input': 83000,
        'recent_inputs': [21000, 30000, 83000],
        'input_tokens': 150000,
        'cache_read_tokens': 200,
        'repeated_tools': 4,
        'turns': 1,
      }),
      entry('idle', {
        'updated_at_ms': ago(40),
        'turns': 1,
        'file_bytes': 12 << 20,
      }),
      entry('empty', {'updated_at_ms': ago(30), 'metadata_only': true}),
      entry('incomplete', {
        'updated_at_ms': ago(60),
        'metadata_only': true,
        'partial': true,
      }),
      entry('db1', {
        'updated_at_ms': ago(60),
        'file_path': 'db',
        'shared_store': true,
        'file_bytes': 50 << 20,
      }),
      entry('db2', {
        'updated_at_ms': ago(60),
        'file_path': 'db',
        'shared_store': true,
        'file_bytes': 50 << 20,
      }),
    ];
    final a = LocalInsights.analyze(
      records,
      const LocalPreferences(),
      now: clock,
    );
    List<LocalSignal> signals(int i) =>
        a.findings[records[i].identity]!.signals;
    expect(signals(0), isEmpty);
    expect(signals(1), [
      LocalSignal.context,
      LocalSignal.growth,
      LocalSignal.largeInput,
      LocalSignal.tools,
      LocalSignal.cache,
    ]);
    expect(signals(2), [
      LocalSignal.duplicate,
      LocalSignal.largeFile,
      LocalSignal.idle,
    ]);
    expect(signals(3), [LocalSignal.empty, LocalSignal.idle]);
    expect(signals(4), isEmpty);
    expect(signals(5), [LocalSignal.idle]);
    expect(a.bytes, (62 << 20) + 4 * 128);
    expect(a.partial, 1);
    expect(a.pending.first.item.sessionId, 'now');
    final changed = LocalInsights.analyze(
      records,
      const LocalPreferences(
        policy: LocalPolicy(contextPercent: 90, idleDays: 90),
      ),
      now: clock,
    );
    expect(
      changed.pending.single.signals,
      isNot(contains(LocalSignal.context)),
    );
  });

  test('Archive, snooze, restore and reactivation preserve raw files and do not persist titles', () async {
    final home = Directory.systemTemp.createTempSync('ack-local-prefs-');
    addTearDown(() => home.deleteSync(recursive: true));
    final pref = File('${home.path}/prefs.json');
    final item = entry('private-id', {'updated_at_ms': ago(45)});
    const start = LocalPreferences(policy: LocalPolicy(idleDays: 14));
    final archived = start.mark(item, LocalView.archived, clock);
    await archived.write(pref);
    final saved = LocalPreferences.read(pref);
    expect(saved.policy.idleDays, 14);
    final text = pref.readAsStringSync();
    expect(text, isNot(contains(item.title)));
    expect(text, isNot(contains(item.sessionId)));
    expect(text, isNot(contains(item.filePath)));
    LocalView view(AiLocalSessionEntry e, LocalPreferences p, [int days = 0]) =>
        LocalInsights.analyze(
          [e],
          p,
          now: clock.add(Duration(days: days)),
        ).findings.values.single.view;
    expect(view(item, saved), LocalView.archived);
    expect(view(entry('private-id'), saved), LocalView.all);
    expect(
      view(item, saved.mark(item, LocalView.all, clock)),
      LocalView.attention,
    );
    final snoozed = saved.mark(item, LocalView.snoozed, clock);
    expect(view(item, snoozed), LocalView.snoozed);
    expect(view(item, snoozed, 8), LocalView.attention);
  });

  test('Each packaged panel resolves its paired executable only', () {
    expect(
      localAgentProgram(
        r'C:\Fixture\Panel\1.2.3\ackwrap_desktop.exe',
        'windows',
      ),
      r'C:\Fixture\ackwrap.exe',
    );
    expect(localAgentProgram(r'C:\dev\test.exe', 'windows'), isNull);
    expect(
      localAgentProgram('/usr/lib/ackwrap/panel/ackwrap_desktop', 'linux'),
      '/usr/bin/ackwrap',
    );
    expect(
      localAgentProgram(
        '/Applications/Ackwrap.app/Contents/MacOS/Ackwrap',
        'macos',
      ),
      '/Library/Ackwrap/ackwrap',
    );
    expect(localAgentProgram('/tmp/ackwrap_desktop', 'linux'), isNull);
  });
}
