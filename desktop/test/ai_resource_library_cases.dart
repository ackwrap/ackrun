part of 'ai_workbench_test.dart';

class _SkillFixture extends AiClientIntegrator {
  _SkillFixture(this.found, {required super.homeDirectoryOverride})
    : super(binaryProbe: _fixtureInstalled);
  final List<AiLocalSkill> found;
  @override
  Future<List<AiLocalSkill>> localSkills({
    String? directory,
    String? projectClient,
  }) async => found;
}

void _resourceLibraryTests() {
  for (final width in [380.0, 1100.0]) {
    testWidgets(
      'Resource library previews, edits, retries and withdraws at $width',
      (tester) async {
        final old = desktopLocale;
        initializeDesktopLanguage([Locale(width == 380 ? 'zh' : 'en')]);
        addTearDown(() => initializeDesktopLanguage([old]));
        await tester.binding.setSurfaceSize(Size(width, 880));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final home = Directory.systemTemp.createTempSync(
          'ackwrap_resource_ui_',
        );
        addTearDown(() => home.deleteSync(recursive: true));
        final source = File('${home.path}/.claude/skills/sample/SKILL.md');
        source.parent.createSync(recursive: true);
        const skill = '---\nname: sample\ndescription: Demo\n---\nSkill prompt';
        source.writeAsStringSync(skill);
        final found = await tester.runAsync(
          () => AiClientIntegrator(homeDirectoryOverride: home).localSkills(),
        );
        expect(found, hasLength(1));
        var mcpOpened = false;
        final project = home.createTempSync('project_');
        final file = File('${project.path}/AGENTS.md')
          ..writeAsStringSync('team notes\n');
        Map<String, dynamic>? item;
        var bodyText = '',
            previous = '',
            revision = 0,
            version = 0,
            attempts = 0;
        List<Map<String, dynamic>> assigned = [];
        Future<Object?> call(
          ManagementRoute route, {
          Object? body,
          Map<String, String>? query,
        }) async {
          if (route == ManagementRoute.getAiHistory) {
            return {'days': [], 'recent': []};
          }
          if (route == ManagementRoute.postAiPreview && body is Map) {
            switch (body['action']) {
              case 'resource_skill_import':
                expect(body['sample'], skill);
                return {
                  'resource': {
                    'kind': 'skill',
                    'name': 'sample',
                    'description': 'Demo',
                    'body': 'Skill prompt',
                  },
                };
              case 'resource_list':
                return {
                  'resources': [?item],
                };
              case 'resource_read':
                expect(body['resource']['revision'], revision);
                return {
                  'resource': {...item!, 'body': bodyText},
                  if (previous != '') 'previous': {'body': previous},
                  'outputs': {
                    'codex': bodyText,
                    'claude': bodyText,
                    'opencode': bodyText,
                    'agy': bodyText,
                  },
                };
            }
          }
          if (route == ManagementRoute.postAiWorkspace && body is Map) {
            final r = body['resource'] as Map;
            switch (body['action']) {
              case 'resource_save':
                expect(r['kind'], 'instruction');
                previous = bodyText;
                bodyText = r['body'];
                item = {
                  'name': r['name'],
                  'kind': 'instruction',
                  'id': 'sample',
                  'clients': ['codex', 'claude', 'opencode', 'agy'],
                  'revision': ++revision,
                  'version': ++version,
                  'bindings': assigned,
                };
              case 'resource_assign':
                expect(body['resource_env'], 'native');
                expect(body['project']['id'], 'project');
                expect(body['project']['revision'], 1);
                expect(r['revision'], revision);
                final change = (body['resource_changes'] as List).single as Map;
                expect(change['client'], 'codex');
                if (++attempts == 1) {
                  throw const ApiException(
                    'stale',
                    code: 'AI_RESOURCE_CHANGED',
                  );
                }
                assigned = change['digest'] == ''
                    ? []
                    : [
                        {
                          ...Map<String, dynamic>.from(change),
                          'environment': 'native',
                          'project_id': 'project',
                          'version': version,
                        },
                      ];
                item = {...item!, 'revision': ++revision, 'bindings': assigned};
              case 'resource_remove':
                expect(assigned, isEmpty);
                item = null;
            }
          }
          return {
            'available': true,
            'running': false,
            'requests': 0,
            'metered': 0,
            'failed': 0,
            'input_tokens': 0,
            'output_tokens': 0,
            'workspace': {
              'providers': [],
              'routes': [],
              'settings': {
                'retention_days': 30,
                'projects': [
                  {
                    'name': 'Example',
                    'id': 'project',
                    'revision': 1,
                    'directory': project.path,
                    'environment': 'native',
                    'client': 'codex',
                    'source': '',
                    'model': '',
                  },
                ],
              },
            },
          };
        }

        await tester.pumpWidget(
          MaterialApp(
            theme: ackwrapTheme(Brightness.dark),
            home: Scaffold(
              body: AckwrapToastHost(
                child: AiWorkbenchPage(
                  call: call,
                  onOpenMcpSettings: () => mcpOpened = true,
                  clientIntegrator: _SkillFixture(
                    found!,
                    homeDirectoryOverride: home,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        Finder key(String id) => find.byKey(ValueKey('ai-$id'));
        Future<void> tap(String id) async {
          expect(key(id), findsOneWidget, reason: id);
          await tester.ensureVisible(key(id));
          await tester.pumpAndSettle();
          await tester.tap(key(id));
          await tester.pumpAndSettle();
        }

        Future<void> cancel() async {
          await tester.tap(
            find.widgetWithText(TextButton, strings.cancel).last,
          );
          await tester.pumpAndSettle();
        }

        await _openAiTab(tester, 'resources');
        expect(find.text(strings.aiResourceEmpty), findsOneWidget);
        await tap('resource-mcp-settings');
        expect(mcpOpened, isTrue);
        await tap('resource-discover');
        await tap('resource-local-0');
        expect(find.text(strings.aiResourceImportHint), findsOneWidget);
        expect(
          tester.widget<TextField>(key('resource-field-body')).controller!.text,
          'Skill prompt',
        );
        await cancel();
        expect(item, isNull);
        expect(source.readAsStringSync(), skill);
        await tap('resource-add');
        await tap('resource-kind-agent');
        expect(key('resource-field-tools'), findsOneWidget);
        await tap('resource-kind-rule');
        expect(key('resource-field-paths'), findsOneWidget);
        await tap('resource-kind-instruction');
        await tap('resource-save');
        expect(find.text(strings.aiResourceInvalid), findsOneWidget);
        await tester.enterText(key('resource-field-name'), 'example');
        await tester.enterText(key('resource-field-body'), 'initial');
        await tap('resource-save');
        expect(item?['name'], 'example');
        expect(file.readAsStringSync(), 'team notes\n');
        await tap('resource-filter-skill');
        expect(key('resource-row-sample'), findsNothing);
        await tap('resource-filter-instruction');
        await tester.enterText(key('resource-search-1'), 'unmatched');
        await tester.pumpAndSettle();
        expect(key('resource-row-sample'), findsNothing);
        await tester.enterText(key('resource-search-1'), '');
        await tester.pumpAndSettle();
        await tap('resource-edit-sample');
        await tester.enterText(key('resource-field-body'), 'updated');
        await tap('resource-save');
        await tap('resource-edit-sample');
        await tap('resource-previous');
        expect(
          tester.widget<TextField>(key('resource-field-body')).controller!.text,
          'initial',
        );
        await cancel();
        expect(bodyText, 'updated');
        await _openAiTab(tester, 'clients');
        await tap('project-resources-project');
        await tap('resource-assign-sample');
        expect(key('resource-client-claude'), findsNothing);
        await tap('resource-client-codex');
        await tap('resource-preview');
        expect(find.textContaining('team notes'), findsNothing);
        expect(file.readAsStringSync(), 'team notes\n');
        await cancel();
        expect(attempts, 0);
        await tap('resource-assign-sample');
        await tap('resource-client-codex');
        await tap('resource-preview');
        await tap('resource-confirm');
        expect(find.text(strings.aiResourceChanged), findsOneWidget);
        expect(file.readAsStringSync(), 'team notes\n');
        await tap('resource-preview');
        await tap('resource-confirm');
        expect(file.readAsStringSync(), contains('updated'));
        expect(assigned, hasLength(1));
        await tap('resource-delete-sample');
        expect(find.text(strings.aiResourceInUse), findsOneWidget);
        if (width == 380) {
          file.writeAsStringSync('team notes\nexternal');
          // A missing marker is already withdrawn. Keep the file untouched.
        } else {
          file.writeAsStringSync(
            file.readAsStringSync().replaceAll('updated', 'user edit'),
          );
        }
        await tap('resource-assign-sample');
        await tap('resource-client-codex');
        await tap('resource-preview');
        if (width != 380) {
          expect(find.text(strings.aiResourceKeepFile), findsOneWidget);
        }
        await tap('resource-confirm');
        expect(
          file.readAsStringSync(),
          contains(width == 380 ? 'external' : 'user edit'),
        );
        expect(assigned, isEmpty);
        await tap('resource-delete-sample');
        await tap('resource-delete-confirm');
        expect(item, isNull);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
