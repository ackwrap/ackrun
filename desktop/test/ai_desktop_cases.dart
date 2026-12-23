part of 'ai_workbench_test.dart';

class _BackupFiles extends AiBackupFiles {
  int reads = 0;
  Uint8List? saved;
  @override
  Future<File?> choose() async => File('synthetic.json');
  @override
  Future<Uint8List> read(File file) async {
    reads++;
    return Uint8List.fromList(utf8.encode('{"format":"test"}'));
  }

  @override
  Future<bool> save(Uint8List bytes) async {
    saved = bytes;
    return true;
  }
}

Map<String, dynamic> _state(Map<String, dynamic> prefs) => {
  'available': true,
  'running': true,
  'source': 'p',
  'model': 'one',
  'port': 3426,
  'instance': 'example-instance',
  'switch_revision': 'revision-a',
  'protocol': 'openai',
  'requests': 0,
  'metered': 0,
  'failed': 0,
  'input_tokens': 0,
  'output_tokens': 0,
  'workspace': {
    'providers': [
      {
        'id': 'p',
        'name': 'Fixture',
        'enabled': true,
        'protocol': 'openai',
        'base_url': 'https://example.invalid/v1',
        'models': ['one', 'two'],
      },
      {
        'id': 'q',
        'name': 'Hidden',
        'enabled': false,
        'protocol': 'openai',
        'models': ['unavailable'],
      },
    ],
    'routes': [
      {
        'id': 'group',
        'name': 'Auto',
        'strategy': 'round_robin',
        'members': [
          {'provider': 'p', 'model': 'two'},
        ],
      },
    ],
    'settings': {
      'retention_days': 30,
      'alerts': prefs,
      'favorites': ['p:two'],
      'profiles': [
        {
          'id': 'combo',
          'name': 'Office',
          'updated_at': 1,
          'default_source': 'p',
          'default_model': 'one',
        },
      ],
    },
  },
};
void _desktopOperationsTests() {
  testWidgets('disconnect discards queued favorites and late save errors', (
    tester,
  ) async {
    final home = Directory.systemTemp.createTempSync('ack-ai-picker-');
    addTearDown(() => home.deleteSync(recursive: true));
    await tester.binding.setSurfaceSize(const Size(1240, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final pending = Completer<Object?>();
    final saves = <Map>[];
    Future<Object?> call(
      ManagementRoute route, {
      Object? body,
      Map<String, String>? query,
    }) async {
      if (route == ManagementRoute.postAiWorkspace) {
        saves.add(body as Map);
        return pending.future;
      }
      if (route == ManagementRoute.getAiHistory ||
          route == ManagementRoute.postAiHistory) {
        return {'days': [], 'recent': []};
      }
      return _state({});
    }

    Future<void> connect(bool connected) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ackwrapTheme(Brightness.dark),
          home: Scaffold(
            body: AiWorkbenchPage(
              call: connected ? call : null,
              clientIntegrator: AiClientIntegrator(homeDirectoryOverride: home),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await connect(true);
    await tester.tap(find.byKey(const ValueKey('ai-tab-models')));
    await tester.pumpAndSettle();
    final favorite = find.byKey(const ValueKey('ai-favorite-p:one'));
    await tester.ensureVisible(favorite);
    await tester.pumpAndSettle();
    await tester.tap(favorite);
    await tester.pumpAndSettle();
    await tester.tap(favorite);
    await tester.pumpAndSettle();
    expect(
      saves.single['settings']['favorites'],
      unorderedEquals(['p:one', 'p:two']),
    );
    await connect(false);
    await connect(true);
    pending.completeError(ApiException('obsolete save'));
    await tester.pumpAndSettle();
    expect(saves, hasLength(1));
    expect(find.text('obsolete save'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('tray menu uses opaque commands, remembers real selection and rejects stale generations', () {
    final s = _state({});
    final a = AiTrayMenu(s, 1), b = AiTrayMenu(s, 2);
    final visible = jsonEncode(a.labels);
    expect(visible, contains('✓  Office'));
    expect(visible, contains('✓  one'));
    expect(visible, isNot(contains('unavailable')));
    for (final hidden in [
      'example.invalid',
      'revision-a',
      'example-instance',
      'combo',
    ]) {
      expect(visible, isNot(contains(hidden)));
    }
    expect(a.items.keys.toSet().intersection(b.items.keys.toSet()), isEmpty);
    expect(a.items.values.firstWhere((e) => e.kind == 'switch').model, 'two');
    expect(aiSwitchBody(s, 'group', null), {
      'source': 'group',
      'instance': 'example-instance',
      'switch_revision': 'revision-a',
    });
    s['model'] = 'two';
    expect(AiTrayMenu(s, 3).labels.values, isNot(contains('✓  Office')));
    s['running'] = false;
    expect(AiTrayMenu(s, 4).items.length, 1);
    expect(AiTrayMenu({}, 5).labels, isEmpty);
  });
  test(
    'backup reader rejects oversized files and reads bounded JSON',
    () async {
      final dir = Directory.systemTemp.createTempSync();
      addTearDown(() => dir.deleteSync(recursive: true));
      final f = File('${dir.path}/example.json')..writeAsStringSync('{}');
      expect(utf8.decode(await const AiBackupFiles().read(f)), '{}');
      f.openSync(mode: FileMode.write)
        ..truncateSync((8 << 20) + 1)
        ..closeSync();
      await expectLater(const AiBackupFiles().read(f), throwsFormatException);
    },
  );
  for (final width in [380.0, 1100.0]) {
    testWidgets('local archive and reminder workflows at $width', (
      tester,
    ) async {
      final locale = desktopLocale;
      initializeDesktopLanguage([Locale(width < 500 ? 'zh' : 'en')]);
      addTearDown(() => initializeDesktopLanguage([locale]));
      await tester.binding.setSurfaceSize(Size(width, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final temp = Directory.systemTemp.createTempSync();
      addTearDown(() => temp.deleteSync(recursive: true));
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        ackwrapWindowChannel,
        (call) async => false,
      );
      addTearDown(
        () => messenger.setMockMethodCallHandler(ackwrapWindowChannel, null),
      );
      final files = _BackupFiles();
      Map<String, dynamic> alerts = {};
      var applies = 0, previews = 0, undo = false, fail = true;
      Future<Object?> call(
        ManagementRoute route, {
        Object? body,
        Map<String, String>? query,
      }) async {
        if (route == ManagementRoute.postAiBackup) {
          final q = body as Map;
          switch (q['action']) {
            case 'manifest':
              expect(q.containsKey('password'), false);
              return {
                'counts': {
                  'provider': 2,
                  'route': 1,
                  'profile': 1,
                  'budget': 1,
                },
                'requires': {
                  'route': ['provider'],
                  'profile': ['route'],
                },
                'plan': 'checked',
              };
            case 'export':
              expect(q['plan'], 'checked');
              expect(
                q['parts'],
                unorderedEquals(['provider', 'route', 'profile']),
              );
              expect(q['private'], false);
              expect(q.containsKey('password'), false);
              return {
                'archive': base64Encode([1, 2]),
              };
            case 'preview':
              previews++;
              final copy = q['choices']['provider-0'] == 'copy';
              return {
                'plan': 'plan-$previews',
                'changes': copy ? 1 : 0,
                'items': [
                  {
                    'kind': 'provider',
                    'key': 'provider-0',
                    'state': 'conflict',
                    'choice': copy ? 'copy' : 'skip',
                    'can_copy': true,
                    'name': 'Fixture',
                    'differences': ['models'],
                    if (copy) 'copy_name': 'Fixture-2',
                  },
                ],
              };
            case 'apply':
              expect(q['plan'], 'plan-$previews');
              expect(q['choices']['provider-0'], 'copy');
              if (fail) {
                fail = false;
                throw const ApiException('', code: 'AI_PLAN_CHANGED');
              }
              applies++;
              undo = true;
              return {
                'changes': 1,
                'items': [
                  {
                    'kind': 'provider',
                    'pending': true,
                    'copy_name': 'Fixture-2',
                    'state': 'conflict',
                  },
                ],
              };
            case 'undo':
              undo = false;
              return {};
          }
        }
        if (route == ManagementRoute.postAiWorkspace) {
          final payload = body as Map;
          expect(payload['action'], 'alert_settings');
          alerts = Map.from(payload['settings']['alerts']);
        }
        if (route == ManagementRoute.getAiHistory ||
            route == ManagementRoute.postAiHistory) {
          return {'days': [], 'recent': []};
        }
        return {..._state(alerts), 'can_undo': undo};
      }

      await tester.pumpWidget(
        MaterialApp(
          theme: ackwrapTheme(Brightness.dark),
          home: Scaffold(
            body: AckwrapToastHost(
              child: AiWorkbenchPage(
                call: call,
                backupFiles: files,
                clientIntegrator: AiClientIntegrator(
                  homeDirectoryOverride: temp,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(String key) async {
        final f = find.byKey(ValueKey(key));
        expect(f, findsOneWidget, reason: key);
        await tester.ensureVisible(f);
        await tester.pumpAndSettle();
        await tester.tap(f);
        await tester.pumpAndSettle();
      }

      await tap('ai-tab-settings');
      await tap('ai-alert-budget');
      expect(alerts['budget'], true);
      await tap('ai-alert-system');
      expect(alerts['system'], isNull);
      await tap('ai-backup-export');
      bool selected(String kind) => tester
          .widget<AckwrapChoice>(find.byKey(ValueKey('ai-export-$kind')))
          .selected;
      expect(find.text('${strings.aiBackupProvider} · 2'), findsOneWidget);
      await tap('ai-export-provider');
      expect(selected('route'), false);
      expect(selected('profile'), false);
      await tap('ai-export-budget');
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(const ValueKey('ai-backup-confirm')),
            )
            .onPressed,
        isNull,
      );
      await tap('ai-export-profile');
      expect(selected('provider'), true);
      expect(selected('route'), true);
      await tap('ai-backup-confirm');
      expect(files.saved, [1, 2]);
      await tap('ai-backup-import');
      expect(previews, 1);
      expect(
        find.textContaining(strings.aiBackupChangedFields),
        findsOneWidget,
      );
      await tester.tap(find.text(strings.cancel).last);
      await tester.pumpAndSettle();
      expect(applies, 0);
      await tap('ai-backup-import');
      await tap('ai-choice-provider-0-copy');
      expect(find.textContaining('Fixture-2'), findsOneWidget);
      await tap('ai-backup-confirm');
      expect(find.text(strings.aiBackupChanged), findsOneWidget);
      expect(applies, 0);
      await tap('ai-backup-confirm');
      await tap('ai-choice-provider-0-copy');
      await tap('ai-backup-confirm');
      expect(applies, 1);
      expect(find.text(strings.aiBackupOpenItems), findsOneWidget);
      expect(find.textContaining('Fixture-2'), findsOneWidget);
      await tap('ai-backup-done');
      expect(files.reads, previews + 2);
      await tap('ai-backup-undo');
      await tap('ai-backup-confirm');
      expect(undo, false);
      expect(tester.takeException(), isNull);
    });
  }
}
