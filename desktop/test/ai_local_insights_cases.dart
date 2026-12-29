part of 'ai_workbench_test.dart';

class _FixtureLocalReport extends AiLocalReport {
  _FixtureLocalReport() : super('fixture');
  int scans = 0;
  List<AiLocalSessionEntry>? cached;

  @override
  Future<List<AiLocalSessionEntry>?> restore(String untitled) async => cached;

  @override
  Future<void> clearIndex() async {
    cached = null;
    savedAt = null;
  }

  @override
  Future<List<AiLocalSessionEntry>> scan(String untitled) async {
    if (scans++ == 0) throw const FormatException();
    return AiLocalReport.parse(
      [
        {
          'client': 'codex',
          'session_id': 'fixture-session',
          'title': 'Review local history',
          'updated_at_ms': DateTime.now().millisecondsSinceEpoch,
          'context_window': 100000,
          'last_input': 82000,
          'input_tokens': 1000000,
          'file_path': '/synthetic/data.jsonl',
        },
      ],
      untitled,
      local: true,
    );
  }

  @override
  Future<List<AiLocalSessionMessage>> preview(AiLocalSessionEntry item) async =>
      [const AiLocalSessionMessage(role: 'user', text: 'Isolated preview')];
}

void _localInsightsTests() {
  testWidgets('Reopening shows the saved local report without a scan', (
    tester,
  ) async {
    final home = Directory.systemTemp.createTempSync('ack-index-fixture-');
    addTearDown(() => home.deleteSync(recursive: true));
    final reader = _FixtureLocalReport()
      ..cached = AiLocalReport.parse(
        [
          {'client': 'codex', 'session_id': 'fixture', 'title': 'Cached title'},
        ],
        'Untitled',
        local: true,
      )
      ..savedAt = DateTime.now().millisecondsSinceEpoch;
    Widget page() => MaterialApp(
      theme: ackwrapTheme(Brightness.dark),
      home: Scaffold(
        body: AiWorkbenchPage(
          call: null,
          localReport: reader,
          clientIntegrator: AiClientIntegrator(homeDirectoryOverride: home),
        ),
      ),
    );
    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    expect(reader.scans, 0);
    expect(find.textContaining(strings.aiLocalIndexTime), findsOneWidget);
    final stop = find.byKey(const ValueKey('ai-local-stop'));
    await tester.ensureVisible(stop);
    await tester.tap(stop);
    await tester.pumpAndSettle();
    expect(reader.cached, isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    expect(reader.scans, 0);
    expect(
      find.byKey(const ValueKey('ai-overview-local-scan')),
      findsOneWidget,
    );
  });

  testWidgets(
    'local preference read failure blocks writes until a successful refresh',
    (tester) async {
      final home = Directory.systemTemp.createTempSync('ack-prefs-fixture-');
      addTearDown(() => home.deleteSync(recursive: true));
      final file = File('${home.path}/ai-local-analysis.json')
        ..writeAsStringSync('{');
      tester.view.physicalSize = const Size(1280, 920);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: ackwrapTheme(Brightness.dark),
          home: Scaffold(
            body: AiWorkbenchPage(
              call: null,
              localReport: _FixtureLocalReport()..scans = 1,
              clientIntegrator: AiClientIntegrator(homeDirectoryOverride: home),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Finder key(String name) => find.byKey(ValueKey(name));
      Future<void> tap(Finder f) async {
        await tester.ensureVisible(f);
        await tester.pumpAndSettle();
        await tester.tap(f);
        await tester.pumpAndSettle();
      }

      await tap(key('ai-overview-local-scan'));
      expect(find.text(strings.aiLocalPrefFailed), findsOneWidget);
      final entry = key('ai-local-finding-codex-fixture-session');
      await tap(entry);
      expect(
        tester.widget<TextButton>(key('ai-local-mark-archived')).onPressed,
        isNull,
      );
      Navigator.of(tester.element(key('ai-local-mark-archived'))).pop();
      await tester.pumpAndSettle();
      file.writeAsStringSync(
        jsonEncode({
          'policy': {},
          'marks': {'previous': -1},
        }),
      );
      await tap(find.text(strings.aiLocalSessionsScan));
      expect(find.text(strings.aiLocalPrefFailed), findsNothing);
      await tap(entry);
      await tap(key('ai-local-mark-archived'));
      for (var i = 0; i < 50 && entry.evaluate().isNotEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      final marks = jsonDecode(file.readAsStringSync())['marks'] as Map;
      expect(marks, hasLength(2));
      expect(marks['previous'], -1);
    },
  );

  for (final width in [390.0, 1280.0]) {
    testWidgets('Only supported sessions offer native compaction at $width', (
      tester,
    ) async {
      final home = Directory.systemTemp.createTempSync('ack-compact-ui-');
      addTearDown(() => home.deleteSync(recursive: true));
      tester.view.physicalSize = Size(width, 920);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const codex = '11111111-1111-4111-8111-111111111111';
      const claude = '22222222-2222-4222-8222-222222222222';
      const agy = '33333333-3333-4333-8333-333333333333';
      final now = DateTime.now().millisecondsSinceEpoch;
      final reader = _FixtureLocalReport()
        ..savedAt = now
        ..cached = AiLocalReport.parse(
          [
            for (final (client, id) in [
              ('codex', codex),
              ('opencode', 'ses_active'),
              ('claude-code', claude),
              ('agy', agy),
              ('cursor', '44444444-4444-4444-8444-444444444444'),
              ('grok', '55555555-5555-4555-8555-555555555555'),
              ('codex', 'invalid'),
              ('opencode', 'ses_partial'),
              ('opencode', 'ses_metadata'),
            ])
              {
                'client': client,
                'session_id': id,
                'title': 'Fixture $client',
                'updated_at_ms': now,
                'context_window': 100000,
                'last_input': client == 'opencode' ? 1000 : 89000,
                'partial': id == 'ses_partial',
                'metadata_only': id == 'ses_metadata',
              },
          ],
          'Untitled',
          local: true,
        );
      await tester.pumpWidget(
        MaterialApp(
          theme: ackwrapTheme(Brightness.dark),
          home: Scaffold(
            body: AiWorkbenchPage(
              call: null,
              localReport: reader,
              clientIntegrator: AiClientIntegrator(homeDirectoryOverride: home),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      void checkActions() {
        expect(find.text(strings.aiMonitorCompact), findsNWidgets(4));
        expect(find.text(strings.aiMonitorUseClient), findsNothing);
        expect(find.text(strings.aiLocalCompress), findsNothing);
        for (final id in [codex, 'ses_active', claude, agy]) {
          final button = find.byKey(ValueKey('ai-compact-$id'));
          expect(
            tester.widget<AckwrapActionButton>(button).onPressed,
            isNotNull,
          );
        }
      }

      await _openAiTab(tester, 'sessions');
      checkActions();
      final button = find.byKey(const ValueKey('ai-compact-$codex'));
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('ai-local-session-preview-dialog')),
        findsNothing,
      );
      final unavailable = find.text(strings.aiMonitorCodexUnavailable);
      for (var i = 0; i < 50 && unavailable.evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(unavailable, findsOneWidget);
      await _openAiTab(tester, 'monitor');
      checkActions();
      expect(unavailable, findsOneWidget);
      expect(reader.scans, 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'Installed local report retries and archives only after preview at $width',
      (tester) async {
        final home = Directory.systemTemp.createTempSync('ack-local-reader-');
        addTearDown(() => home.deleteSync(recursive: true));
        final reader = _FixtureLocalReport();
        tester.view.physicalSize = Size(width, 920);
        tester.view.devicePixelRatio = 1;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        await tester.pumpWidget(
          MaterialApp(
            theme: ackwrapTheme(Brightness.dark),
            home: Scaffold(
              body: AiWorkbenchPage(
                call: null,
                localReport: reader,
                clientIntegrator: AiClientIntegrator(
                  homeDirectoryOverride: home,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        Finder key(String s) => find.byKey(ValueKey(s));
        Future<void> tap(Finder f) async {
          await tester.ensureVisible(f);
          await tester.pumpAndSettle();
          await tester.tap(f);
          await tester.pumpAndSettle();
        }

        expect(reader.scans, 0);
        await tap(key('ai-overview-local-scan'));
        expect(find.text(strings.aiLocalScanFailed), findsOneWidget);
        await tap(find.text(strings.aiLocalSessionsScan));
        expect(find.text(strings.aiLocalScanFailed), findsNothing);
        reader.scans = 0;
        await tap(find.text(strings.aiLocalSessionsScan));
        expect(find.text(strings.aiLocalScanFailed), findsOneWidget);
        expect(key('ai-local-finding-codex-fixture-session'), findsNothing);
        expect(key('ai-overview-local-agents'), findsNothing);
        await tap(key('ai-local-sessions-scan'));
        expect(find.text(strings.aiLocalScanFailed), findsNothing);
        await tap(key('ai-local-finding-codex-fixture-session'));
        expect(find.text('Isolated preview'), findsOneWidget);
        expect(find.textContaining('82%'), findsWidgets);
        final pref = File('${home.path}/ai-local-analysis.json');
        expect(pref.existsSync(), isFalse);
        await tap(key('ai-local-mark-archived'));
        for (
          var i = 0;
          i < 50 &&
              key('ai-local-finding-codex-fixture-session')
                  .evaluate()
                  .isNotEmpty;
          i++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        expect(pref.existsSync(), isTrue);
        expect(pref.readAsStringSync(), isNot(contains('fixture-session')));
        expect(key('ai-local-finding-codex-fixture-session'), findsNothing);
        await _openAiTab(tester, 'sessions');
        expect(key('ai-local-session-fixture-session'), findsNothing);
        await tap(key('ai-local-view-archived'));
        expect(key('ai-local-session-fixture-session'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }
  for (final width in [390.0, 1320.0]) {
    testWidgets('Local analysis without service at $width', (tester) async {
      final home = Directory.systemTemp.createTempSync('ack-local-ui-');
      addTearDown(() => home.deleteSync(recursive: true));
      final cursor = Directory(
        '${home.path}/.cursor/projects/demo/agent-transcripts',
      )..createSync(recursive: true);
      File('${cursor.path}/editor.jsonl').writeAsStringSync(
        '{"role":"user","content":"<user_query>Editor question</user_query>"}',
      );
      final dir = Directory('${home.path}/.codex/sessions')
        ..createSync(recursive: true);
      for (var i = 0; i < 23; i++) {
        final file = File('${dir.path}/rollout-$i.jsonl')
          ..writeAsStringSync(
            [
              jsonEncode({
                'type': 'session_meta',
                'payload': {'id': 'fx-$i', 'cwd': '/synthetic/work'},
              }),
              jsonEncode({
                'type': 'event_msg',
                'payload': {
                  'type': 'user_message',
                  'message': 'Task number $i',
                },
              }),
              jsonEncode({
                'type': 'event_msg',
                'payload': {
                  'type': 'token_count',
                  'info': {
                    'model_context_window': 1000,
                    'last_token_usage': {'input_tokens': 500},
                    'total_token_usage': {
                      'input_tokens': 500 + i,
                      'output_tokens': 20,
                    },
                  },
                },
              }),
            ].join('\n'),
          );
        file.setLastModifiedSync(
          DateTime.now().subtract(Duration(days: 45 + i)),
        );
      }
      tester.view.physicalSize = Size(width, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: ackwrapTheme(Brightness.dark),
          home: Scaffold(
            body: AiWorkbenchPage(
              call: null,
              clientIntegrator: AiClientIntegrator(homeDirectoryOverride: home),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Finder key(String s) => find.byKey(ValueKey(s));
      Future<void> tap(String s) async {
        final f = key(s);
        await tester.ensureVisible(f);
        await tester.pumpAndSettle();
        await tester.tap(f);
        await tester.pumpAndSettle();
      }

      await tap('ai-overview-local-scan');
      expect(key('ai-local-finding-codex-fx-0'), findsOneWidget);
      await tap('ai-overview-monitor');
      expect(key('ai-monitor-codex-fx-0'), findsOneWidget);
      expect(find.text('50%'), findsWidgets);
      await tap('ai-monitor-order-recent');
      await tap('ai-monitor-settings');
      expect(key('ai-monitor-codexPort'), findsNothing);
      expect(key('ai-monitor-openCodePort'), findsNothing);
      expect(find.text(strings.aiMonitorDiscovery), findsOneWidget);
      await tap('ai-monitor-toggle');
      await tap('ai-monitor-auto-codex');
      await tap('ai-monitor-auto-opencode');
      expect(find.text(strings.aiMonitorThreshold), findsOneWidget);
      await tap('ai-monitor-toggle');
      await tap('ai-monitor-advanced');
      expect(key('ai-monitor-openCodePort'), findsOneWidget);
      await tester.enterText(key('ai-monitor-codexPort'), '70000');
      await tester.pumpAndSettle();
      expect(find.text(strings.aiMonitorInvalidPort), findsOneWidget);
      expect(
        tester.widget<FilledButton>(key('ai-monitor-save')).onPressed,
        isNull,
      );
      await tester.enterText(key('ai-monitor-codexPort'), '');
      await tester.pumpAndSettle();
      expect(find.text(strings.aiMonitorDiscovery), findsOneWidget);
      await tester.tap(find.byType(TextButton).last);
      await tester.pumpAndSettle();
      await _openAiTab(tester, 'overview');
      await tap('ai-overview-insights');
      await tap('ai-local-rules');
      await tap('ai-local-rule-days-60');
      await tester.tap(find.byType(TextButton).last);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      await tap('ai-local-finding-codex-fx-0');
      expect(key('ai-local-session-preview-dialog'), findsOneWidget);
      expect(find.text(strings.aiLocalPreviewFailed), findsNothing);
      expect(key('ai-local-mark-archived'), findsOneWidget);
      await tester.tap(find.byType(FilledButton).last);
      await tester.pumpAndSettle();
      await _openAiTab(tester, 'usage');
      await tap('ai-local-days-0');
      await tap('ai-local-dim-date');
      expect(
        key(
          'ai-local-bucket-date-${DateTime.now().subtract(const Duration(days: 45)).toIso8601String().substring(0, 10)}',
        ),
        findsOneWidget,
      );
      await _openAiTab(tester, 'sessions');
      final editor = key('ai-local-session-editor');
      expect(
        find.descendant(of: editor, matching: find.text('Cursor')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: editor,
          matching: find.text(strings.aiUsageMissing),
        ),
        findsOneWidget,
      );
      await tap('ai-local-session-preview-editor');
      expect(key('ai-local-session-preview-dialog'), findsOneWidget);
      expect(find.text('Editor question'), findsWidgets);
      await tester.tap(find.byType(FilledButton).last);
      await tester.pumpAndSettle();
      expect(key('ai-local-session-fx-22'), findsNothing);
      await tap('ai-local-more');
      expect(key('ai-local-session-fx-22'), findsOneWidget);
      await tap('ai-local-sort-tokens');
      await tap('ai-local-sessions-enable');
      expect(key('ai-local-session-fx-0'), findsNothing);
      expect(dir.listSync().length, 23);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'A delayed server scan cannot repopulate or replace this computer',
    (tester) async {
      final home = Directory.systemTemp.createTempSync('ack-local-late-');
      addTearDown(() => home.deleteSync(recursive: true));
      final pending = Completer<Object?>();
      var scans = 0;
      Future<Object?> call(
        ManagementRoute route, {
        Object? body,
        Map<String, String>? query,
      }) async {
        if (route == ManagementRoute.postAiPreview &&
            body is Map &&
            body['action'] == 'local_agents_scan') {
          scans++;
          return pending.future;
        }
        if (route == ManagementRoute.getAiStatus) {
          return {
            'available': true,
            'workspace': {'providers': [], 'routes': [], 'settings': {}},
          };
        }
        return {'days': [], 'recent': []};
      }

      await tester.pumpWidget(
        MaterialApp(
          theme: ackwrapTheme(Brightness.dark),
          home: Scaffold(
            body: AiWorkbenchPage(
              call: call,
              clientIntegrator: AiClientIntegrator(homeDirectoryOverride: home),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ai-local-service-source')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('ai-local-stop')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('ai-overview-local-scan')));
      await tester.pumpAndSettle();
      pending.complete({
        'local_agents': {
          'sessions': [
            {
              'client': 'codex',
              'session_id': 'foreign',
              'git_branch': 'unexpected',
              'updated_at_ms': DateTime.now().millisecondsSinceEpoch,
            },
          ],
        },
      });
      await tester.pumpAndSettle();
      expect(scans, 1);
      expect(
        find.byKey(const ValueKey('ai-overview-branch-unexpected')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
